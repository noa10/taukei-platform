import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { check } from './rc-health.mjs';

test('a symlink invocation executes the health check and returns its failed result', t => {
  const dir = mkdtempSync(join(tmpdir(), 'rc-health-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const alias = join(dir, 'health.mjs');
  symlinkSync(fileURLToPath(new URL('./rc-health.mjs', import.meta.url)), alias);

  const result = spawnSync(process.execPath, [
    '--import', 'data:text/javascript,globalThis.fetch=()=>{throw Error("offline")}', alias,
  ], { cwd: dir, env: { PATH: dir }, encoding: 'utf8', timeout: 5000 });
  assert.ifError(result.error);
  assert.equal(result.status, 1);
  assert.equal(result.stdout, '');
  assert.equal(result.stderr, 'FAIL a unit\nFAIL a docker\nFAIL a readiness\nFAIL a shift.html\nFAIL a foreign origin\n' +
    'FAIL b unit\nFAIL b docker\nFAIL b readiness\nFAIL b shift.html\nFAIL b foreign origin\n');
});

async function probe({ a = {}, foreign = 403, page = '<main id="shift-guide">', services = 'api\ndb\nworker\n', inactive = false } = {}) {
  const calls = [];
  function run(cmd, args) {
    calls.push([cmd, ...args]);
    if (cmd === 'systemctl' && inactive) throw Error('secret');
    return cmd === 'docker' ? services : 'active\n';
  }
  async function get(url, options) {
    calls.push([url, options]);
    if (options.headers?.Origin) return new Response('secret', { status: foreign });
    if (url.endsWith('/shift.html')) return new Response(page);
    return Response.json(url.includes(':45173/')
      ? { installationId: 'a', brandName: 'Synthetic a', status: 'ready', ...a }
      : { installationId: 'b', brandName: 'Synthetic b', status: 'ready' });
  }
  const failures = await check(run, get);
  assert.doesNotMatch(failures.join('\n'), /secret/);
  return { failures, calls };
}

test('both slots use their own unit, healthy Compose services and loopback GETs only', async () => {
  const { failures, calls } = await probe();
  assert.deepEqual(failures, []);
  assert.equal(calls.length, 10);
  for (const [slot, port, other] of [['a', 45173, 45174], ['b', 45174, 45173]]) {
    assert.ok(calls.some(c => c.join(' ') === `systemctl --user is-active taukei-rc1@${slot}`));
    assert.ok(calls.some(c => c[0] === 'docker' && c[1] === 'ps' && c.includes('health=healthy') && c.includes('status=running') && c.includes(`label=com.docker.compose.project=taukei-rc1-${slot}`)));
    const base = `http://127.0.0.1:${port}`;
    const requests = calls.filter(([url]) => url.startsWith(base));
    for (const [, opts] of requests) {
      assert.equal(opts.method, 'GET');
      assert.equal(opts.redirect, 'error');
      assert.ok(opts.signal instanceof AbortSignal);
    }
    assert.ok(requests.some(([url]) => url === `${base}/shift.html`));
    assert.ok(requests.some(([url, opts]) => url === `${base}/api/v1/health/ready` && opts.headers?.Origin === `http://127.0.0.1:${other}`));
    assert.ok(requests.some(([url, opts]) => url === `${base}/api/v1/health/ready` && !opts.headers?.Origin));
  }
});

for (const a of [{ installationId: 'b' }, { brandName: 'secret' }, { status: 'starting' }]) {
  test(`wrong ${Object.keys(a)[0]} fails only A`, async () => {
    assert.deepEqual((await probe({ a })).failures, ['a readiness']);
  });
}

test('reports all failures without exposing command or response content', async () => {
  const { failures } = await probe({ inactive: true, services: 'db\napi\n', page: 'secret', foreign: 200 });
  for (const site of ['a', 'b']) {
    for (const name of ['unit', 'worker', 'shift.html', 'foreign origin']) assert.ok(failures.includes(`${site} ${name}`));
  }
});

test('command and HTTP errors fail closed without leaking details', async () => {
  const fail = () => { throw Error('secret'); };
  const failures = await check(fail, fail);
  assert.equal(failures.length, 10);
  assert.doesNotMatch(failures.join('\n'), /secret/);
});
