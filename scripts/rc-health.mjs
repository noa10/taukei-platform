import { execFileSync } from 'node:child_process';
import { realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

function command(name, args) {
  return execFileSync(name, args, {
    encoding: 'utf8', timeout: 5000, killSignal: 'SIGKILL', stdio: ['ignore', 'pipe', 'ignore'],
  });
}

export async function check(run = command, get = fetch) {
  const failures = [];
  for (const [site, port, other] of [['a', 45173, 45174], ['b', 45174, 45173]]) {
    try {
      const state = run('systemctl', ['--user', 'is-active', `taukei-rc1@${site}`]);
      if (state.trim() !== 'active') failures.push(`${site} unit`);
    } catch {
      failures.push(`${site} unit`);
    }
    try {
      const services = run('docker', ['ps', '--filter', `label=com.docker.compose.project=taukei-rc1-${site}`,
        '--filter', 'status=running', '--filter', 'health=healthy',
        '--format', '{{.Label "com.docker.compose.service"}}']).split('\n');
      for (const service of ['db', 'api', 'worker']) {
        if (services.filter(s => s === service).length !== 1) failures.push(`${site} ${service}`);
      }
    } catch {
      failures.push(`${site} docker`);
    }

    const ready = '/api/v1/health/ready';
    async function probe(name, path, valid, headers = {}) {
      try {
        const reply = await get(`http://127.0.0.1:${port}${path}`, {
          method: 'GET', redirect: 'error', signal: AbortSignal.timeout(5000), headers,
        });
        if (await valid(reply)) return;
      } catch {
        // Never print upstream data or exception messages.
      }
      failures.push(`${site} ${name}`);
    }
    await probe('readiness', ready, async reply => {
      if (reply.status !== 200) return false;
      const body = await reply.json();
      return body.status === 'ready' && body.installationId === site && body.brandName === `Synthetic ${site}`;
    });
    await probe('shift.html', '/shift.html', async reply =>
      reply.status === 200 && (await reply.text()).includes('id="shift-guide"'));
    await probe('foreign origin', ready, reply => reply.status === 403, { Origin: `http://127.0.0.1:${other}` });
  }
  return failures;
}

let entryUrl;
if (process.argv[1]) {
  try {
    entryUrl = pathToFileURL(realpathSync(process.argv[1])).href;
  } catch {
    // Imported by a caller without a resolvable entry path.
  }
}
if (import.meta.url === entryUrl) {
  const failures = await check();
  if (failures.length) {
    for (const failure of failures) console.error(`FAIL ${failure}`);
    process.exitCode = 1;
  } else {
    console.log('PASS RC1 a and b');
  }
}
