import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { randomBytes, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { hostname, tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { token } from '../../../scripts/token.mjs';

export const base = 'c76ab05baef948e9b0591c47690734905d67288a';
export const tree = '19f8841e351ee4e9e5849c73fb9ff38aad27d043';
export const migration = 'db/migrations/0002_idempotency_retirement.sql';
const authorityFiles = [
  'db/migrations/0001_sales_authority.sql', migration, 'infrastructure/docker/init.sql',
  'scripts/native.mjs', 'apps/api',
];
const harnessFiles = new Set([
  'tests/contracts/settlement-restart.test.mjs',
  'tests/contracts/support/tk005-client.mjs',
  'tests/contracts/support/tk005-fixture.mjs',
]);
const fixtureVars = new Set(['SITE', 'API_PORT', 'OWNER_PASSWORD', 'APP_PASSWORD', 'JWT_KEY',
  'POSTGRES_PASSWORD', 'POSTGRES_DB', 'DATABASE_URL', 'AUTH_JWT_SECRET', 'INSTALLATION_ID']);
// Compose prioritizes inherited shell values over --env-file. Only owned fixture values may enter the services.
const dockerEnv = Object.fromEntries(Object.entries(process.env).filter(([key]) =>
  !/^(DOCKER_|COMPOSE_|PG)/.test(key) && !fixtureVars.has(key)));
const gitEnv = { ...process.env, GIT_OPTIONAL_LOCKS: '0' };
const psql = ['psql', '-XqAt', '-v', 'ON_ERROR_STOP=1', '-v', 'VERBOSITY=verbose', '-U', 'postgres', '-d', 'taukei'];
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
export const id = value => (assert.match(value, uuid), `'${value}'`);
const fixtureText = value => (assert.match(value, /^[a-z0-9_-]+$/), `'${value}'`);
export const staff = 'staff-cashier-a';
export const shift = 'shift-synthetic-001';

export function git(root, ...args) {
  return execFileSync('git', args, { cwd: root, env: gitEnv, encoding: 'utf8', timeout: 15000 }).trim();
}

export function preflight(root, run = false) {
  assert.ok(Number(process.versions.node.split('.')[0]) >= 24, 'Node 24+ required');
  assert.equal(git(root, 'rev-parse', `${base}^{tree}`), tree);
  git(root, 'merge-base', '--is-ancestor', base, 'HEAD');
  git(root, 'diff', '--exit-code', base, '--', authorityFiles[0]);
  const mac = process.env.TAUKEI_TK005_MAC_SHA;
  const expectedTree = process.env.TAUKEI_TK005_MAC_TREE;
  const hasMigration = existsSync(join(root, migration));
  if (!run) return { host: hostname(), node: process.version, head: git(root, 'rev-parse', 'HEAD'), base, tree, hasMigration,
    dockerdStarted: false, status: hasMigration ? 'STATIC_ONLY' : 'AWAIT_MAC_BUNDLE' };
  assert.equal(process.platform, 'linux', 'Linux Compose fixture only');
  assert.equal(hostname(), 'bakaris', 'Phase 2 must run on the authorized bakaris host');
  assert.ok(hasMigration, 'Phase 2 requires the verified MAC retirement migration');
  assert.match(mac ?? '', /^[a-f0-9]{40}$/, 'Set verified MAC commit SHA');
  assert.match(expectedTree ?? '', /^[a-f0-9]{40}$/, 'Set verified MAC tree SHA');
  assert.equal(git(root, 'rev-parse', `${mac}^{tree}`), expectedTree);
  git(root, 'merge-base', '--is-ancestor', mac, 'HEAD');
  git(root, 'diff', '--exit-code', mac, '--', ...authorityFiles);
  const tracked = git(root, 'diff', '--name-only', mac);
  const untracked = git(root, 'ls-files', '--others', '--exclude-standard');
  for (const path of [...tracked.split('\n'), ...untracked.split('\n')].filter(Boolean)) {
    assert.ok(harnessFiles.has(path), `Unexpected change from exact MAC under test: ${path}`);
  }
  assert.ok(existsSync(join(root, 'packages/api-client-ts/dist/index.js')), 'Build the TS client before the Compose run');
  assert.ok(existsSync(join(root, 'apps/api/dist/sales.service.js')), 'Build the backend before the Compose run');
  for (const directory of ['db', 'db/bootstrap', 'db/migrations', 'db/seeds', 'apps', 'apps/api', 'apps/api/src', 'packages', 'packages/contracts', 'packages/contracts/src']) {
    assert.equal(statSync(join(root, directory)).mode & 0o005, 0o005,
      `${directory} needs normal checkout permissions for the non-root Docker user`);
  }
  for (const file of [authorityFiles[0], migration, 'db/bootstrap/00-runtime-role.sql', 'db/seeds/0001_synthetic.sql', 'infrastructure/docker/init.sql']) {
    assert.equal(statSync(join(root, file)).mode & 0o004, 0o004, `${file} must be readable inside the disposable container`);
  }
  return { mac, expectedTree, node: process.version, head: git(root, 'rev-parse', 'HEAD') };
}

export function attempt(checkoutId = randomUUID(), key = randomUUID()) {
  return { key, body: { checkoutId, shiftId: shift,
    items: [{ productId: 'nasi-lemak-ayam', quantity: 1, modifierIds: ['extra-ayam'] }],
    payment: { method: 'cash', tenderedSen: 2000 } } };
}

export async function eventually(label, observation, ms = 20000) {
  const end = Date.now() + ms;
  for (;;) {
    const value = await observation();
    if (value) return value;
    if (Date.now() >= end) throw Error(`Timed out: ${label}`);
    await delay(100);
  }
}

export async function freePorts(...ports) {
  for (const port of ports) {
    const check = createServer();
    const listening = once(check, 'listening');
    check.listen({ host: '127.0.0.1', port, exclusive: true });
    await listening;
    await new Promise((resolve, reject) => check.close(error => error ? reject(error) : resolve()));
  }
}

function shellDocker(args, { input, timeout = 30000 } = {}) {
  return execFileSync('docker', ['--host', 'unix:///var/run/docker.sock', ...args], {
    env: dockerEnv, encoding: 'utf8', input, timeout, maxBuffer: 10 * 1024 * 1024,
    stdio: [input === undefined ? 'ignore' : 'pipe', 'pipe', 'pipe'],
  }).trim();
}

function list(project) {
  const label = `label=com.docker.compose.project=${project}`;
  return [ shellDocker(['ps', '-aq', '--filter', label]), shellDocker(['volume', 'ls', '-q', '--filter', label]),
    shellDocker(['network', 'ls', '-q', '--filter', label]) ];
}

function exactNames(project, ownedOnly = false) {
  const filters = ownedOnly ? ['--filter', `label=com.docker.compose.project=${project}`] : [];
  const wanted = new Set([`${project}-db-1`, `${project}-api-1`, `${project}-worker-1`,
    `${project}_default`, `${project}_data`]);
  const names = [
    shellDocker(['ps', '-a', ...filters, '--format', '{{.Names}}']),
    shellDocker(['network', 'ls', ...filters, '--format', '{{.Name}}']),
    shellDocker(['volume', 'ls', ...filters, '--format', '{{.Name}}']),
  ];
  return names.flatMap(group => group.split('\n')).filter(name => wanted.has(name));
}

function checkImageTags(project) {
  const names = shellDocker(['image', 'ls', '--format', '{{.Repository}}:{{.Tag}}']).split('\n');
  return ['api', 'worker'].some(service => names.includes(`${project}-${service}:latest`));
}

export function makeSuite(root) {
  const dir = mkdtempSync(join(tmpdir(), 'taukei-tk005-'));
  const unique = randomBytes(6).toString('hex');
  const fixtures = [];
  const sessions = new Set();
  const secrets = new Set();
  const scrub = value => {
    let text = String(value ?? '');
    for (const secret of secrets) text = text.replaceAll(secret, '[redacted synthetic credential]');
    return text;
  };
  const commandError = (label, error) => Error(`${label}: exit=${error.status ?? 'n/a'} ${scrub(error.stderr || error.message).slice(-1800)}`);

  function fixture(site, port, suffix, upgrade = false) {
    const project = `taukei-tk005-${unique}-${suffix}`;
    const jwt = randomBytes(32).toString('hex');
    const owner = randomBytes(32).toString('hex');
    const app = randomBytes(32).toString('hex');
    const bearer = token(jwt);
    for (const secret of [jwt, owner, app, bearer]) secrets.add(secret);
    const envText = `SITE=${site}\nAPI_PORT=${port}\nOWNER_PASSWORD=${owner}\nAPP_PASSWORD=${app}\nJWT_KEY=${jwt}\n`;
    const envFile = join(dir, `${suffix}.env`);
    writeFileSync(envFile, envText, { mode: 0o600, flag: 'wx' });
    const args = ['compose', '-p', project, '-f', join(root, 'infrastructure/docker/compose.yaml'), '--env-file', envFile];
    if (upgrade) {
      const init = join(dir, 'init0001.sql');
      // The parent scratch directory is private; its bind-mounted file must be readable by postgres in the container.
      writeFileSync(init, git(root, 'show', `${base}:infrastructure/docker/init.sql`) + '\n', { mode: 0o644, flag: 'wx' });
      chmodSync(init, 0o644);
      const override = join(dir, 'upgrade.json');
      writeFileSync(override, JSON.stringify({ services: { db: { volumes: [
        { type: 'bind', source: init, target: '/docker-entrypoint-initdb.d/init.sql', read_only: true },
      ] } } }), { mode: 0o600, flag: 'wx' });
      args.push('-f', override);
    }
    const exec = (commands, opts) => {
      try { return shellDocker([...args, ...commands], opts); }
      catch (error) { throw commandError(`Compose ${project} ${commands[0]}`, error); }
    };
    const sql = query => exec(['exec', '-T', 'db', ...psql, '-c', query]);
    const url = `http://127.0.0.1:${port}/api/v1`;
    const ready = () => eventually(`${project} API ready`, async () => {
      try {
        const response = await fetch(`${url}/health/ready`, { headers: { connection: 'close' }, signal: AbortSignal.timeout(2000) });
        return response.ok && (await response.json()).installationId === site;
      } catch { return false; }
    }, 45000);
    const hasBind = (config, target, source) => config.services.db.volumes.some(v =>
      v.target === target && (!source || v.source === source) && v.read_only === true);
    let owned = false;
    const verifyConfig = () => {
      const config = JSON.parse(exec(['config', '--format', 'json']));
      assert.equal(config.name, project);
      assert.deepEqual(Object.keys(config.services).sort(), ['api', 'db', 'worker']);
      assert.ok(Object.values(config.services).every(service => !service.container_name));
      assert.ok(!config.services.api.image && !config.services.worker.image);
      assert.deepEqual(Object.keys(config.volumes), ['data']);
      assert.equal(config.networks.default.name, `${project}_default`);
      assert.ok(!config.networks.default.external && !config.volumes.data.external);
      assert.ok(config.services.db.environment.POSTGRES_DB === 'taukei' &&
        config.services.db.environment.POSTGRES_PASSWORD === owner && config.services.db.environment.APP_PASSWORD === app &&
        config.services.api.environment.AUTH_JWT_SECRET === jwt && ['api', 'worker'].every(name =>
          config.services[name].environment.INSTALLATION_ID === site &&
          config.services[name].environment.DATABASE_URL === `postgres://taukei_app:${app}@db/taukei`),
      'Compose interpolated settings other than the owned synthetic values');
      assert.equal(config.services.api.ports.length, 1);
      assert.deepEqual(config.services.api.ports.map(v => [v.host_ip, String(v.published), v.target]), [['127.0.0.1', String(port), 3001]]);
      assert.ok(!config.services.db.ports?.length && !config.services.worker.ports?.length);
      assert.equal(config.services.db.image, 'postgres:17-alpine@sha256:f9cf3e1f0066f0eb0c48707d864f0ac5941e9ff454a072077d97a4d278d07d73');
      assert.equal(config.volumes.data.name, `${project}_data`);
      assert.ok(hasBind(config, '/fixtures', join(root, 'db')));
      if (upgrade) assert.ok(hasBind(config, '/docker-entrypoint-initdb.d/init.sql', join(dir, 'init0001.sql')));
    };
    const up = async () => {
      assert.ok(list(project).every(x => !x) && !exactNames(project).length && !checkImageTags(project),
        `A label or exact name already exists for ${project}; refusing to start`);
      verifyConfig();
      owned = true;
      exec(['up', '--build', '--wait', '--wait-timeout', '120'], { timeout: 8 * 60 * 1000 });
      await ready();
      assert.equal(sql(`SELECT current_database() || ':' || current_user`), 'taukei:postgres');
    };
    const down = () => {
      if (!owned) return;
      const labelled = new Set(exactNames(project, true));
      assert.ok(exactNames(project).every(name => labelled.has(name)), `Unowned exact name at cleanup for ${project}; refusing to remove`);
      exec(['down', '--volumes', '--remove-orphans', '--rmi', 'local'], { timeout: 120000 });
      assert.ok(list(project).every(x => !x) && !exactNames(project).length && !checkImageTags(project), `Leak in ${project}`);
      owned = false;
    };
    const command = (commands, opts) => exec(commands, opts);
    const service = name => {
      assert.ok(['api','db','worker'].includes(name));
      const cid = exec(['ps','-q',name]);
      assert.match(cid, /^[0-9a-f]{12,64}$/);
      const [info] = JSON.parse(shellDocker(['inspect', '--type', 'container', cid]));
      assert.equal(info.Config.Labels['com.docker.compose.project'], project);
      assert.equal(info.Config.Labels['com.docker.compose.service'], name);
      return { id: info.Id, started: info.State.StartedAt, volume: info.Mounts.find(m =>
        m.Destination === '/var/lib/postgresql/data')?.Name ?? null };
    };
    const denied = query => {
      try { shellDocker([...args, 'exec', '-T', 'db', ...psql, '-c', query]); }
      catch (error) {
        assert.match(scrub(error.stderr), /42501/, 'expected permission denied from PostgreSQL');
        return;
      }
      assert.fail('taukei_app unexpectedly acquired retirement privilege');
    };
    const txn = () => {
      const child = spawn('docker', ['--host', 'unix:///var/run/docker.sock', ...args, 'exec', '-T', 'db', ...psql], {
        stdio: ['pipe', 'pipe', 'pipe'], env: dockerEnv,
      });
      const rows = [];
      let errors = '';
      createInterface({ input: child.stdout }).on('line', line => rows.push(line));
      child.stderr.setEncoding('utf8').on('data', chunk => { errors = (errors + chunk).slice(-4000); });
      child.stdin.on('error', () => {});
      let end;
      const closed = new Promise(resolve => {
        child.once('error', error => { end = String(error.message); resolve(); });
        child.once('close', (code, signal) => { end = String(code ?? signal); resolve(); });
      });
      const send = text => child.stdin.write(`${text}\n`);
      const next = label => eventually(`${project} ${label}`, () => {
        if (rows.length) return { row: rows.shift() };
        if (end !== undefined) throw Error(`psql closed before ${label}: ${end} ${scrub(errors)}`);
      }).then(result => result.row);
      const stop = async () => {
        if (end === undefined) { child.stdin.end(); child.kill('SIGTERM'); }
        await Promise.race([closed, delay(2000)]);
        if (end === undefined) child.kill('SIGKILL');
      };
      const finish = async () => {
        child.stdin.end('\\q\n');
        await eventually(`${project} psql close`, () => end !== undefined);
        assert.equal(end, '0', scrub(errors));
        sessions.delete(stop);
      };
      sessions.add(stop);
      return { send, next, finish };
    };
    const f = { site, port, project, dir, args, envText, jwt, token: bearer, url, sql, up, down, command, service, ready, denied, txn, verifyConfig, owns: () => owned };
    fixtures.push(f);
    return f;
  }

  async function close() {
    const failures = [];
    for (const stop of sessions) { try { await stop(); } catch (error) { failures.push(scrub(error.message)); } }
    for (const f of fixtures.toReversed()) { try { f.down(); } catch (error) { failures.push(scrub(error.message)); } }
    if (!failures.length) rmSync(dir, { recursive: true, force: true });
    assert.deepEqual(failures, [], `Disposable cleanup incomplete; inspect only this scratch directory: ${dir}`);
  }

  function stockSales(a, b) {
    // The stock token helper expects a .runtime; never create one in the source or review worktree.
    const cwd = join(dir, 'stock-sales');
    assert.ok(a.site === 'a' && b.site === 'b' && a.owns() && b.owns());
    mkdirSync(join(cwd, 'scripts'), { recursive: true });
    mkdirSync(join(cwd, '.runtime'));
    const shims = join(cwd, 'bin');
    mkdirSync(shims);
    for (const path of ['scripts/site.mjs', 'scripts/token.mjs']) copyFileSync(join(root, path), join(cwd, path));
    for (const f of [a, b]) writeFileSync(join(cwd, `.runtime/${f.site}.env`), f.envText, { mode: 0o600, flag: 'wx' });
    // Keep the exact stock contract test and token CLI; narrowly remap its retirement-only Docker call.
    const adapter = join(shims, 'docker');
    const retirementSQL = "^SELECT api_retire_idempotency_key\\('" + uuid.source.slice(1, -1) + "'\\)$";
    writeFileSync(adapter, `#!${process.execPath}\n` + `
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const [compose, projectFlag, name, fileFlag, file, envFlag, envFile, ...command] = process.argv.slice(2);
assert.equal(compose, 'compose');
assert.equal(projectFlag, '-p');
assert.match(name, /^taukei-smoke-[ab]$/);
assert.equal(fileFlag, '-f');
assert.equal(file, 'infrastructure/docker/compose.yaml');
assert.equal(envFlag, '--env-file');
assert.equal(envFile, '.runtime/' + name.at(-1) + '.env');
assert.deepEqual(command.slice(0, -1), ['exec','-T','db','psql','-XqAt','-v','ON_ERROR_STOP=1','-U','postgres','-d','taukei','-c']);
assert.match(command.at(-1), new RegExp(${JSON.stringify(retirementSQL)}));
const owned = ${JSON.stringify({ a: a.args, b: b.args })}[name.at(-1)];
execFileSync('/usr/bin/docker', ['--host','unix:///var/run/docker.sock', ...owned, ...command], {stdio:'inherit',timeout:25000});
`, { mode: 0o700, flag: 'wx' });
    chmodSync(adapter, 0o700);
    const stockEnv = { ...dockerEnv, PATH: `${shims}:${process.env.PATH}`, TAUKEI_PORT_A: String(a.port), TAUKEI_PORT_B: String(b.port) };
    // Inheriting this sentinel makes nested node --test exit 0 without actually running any tests.
    delete stockEnv.NODE_TEST_CONTEXT;
    let output;
    try {
      output = execFileSync(process.execPath, ['--test', '--test-reporter=tap', join(root, 'tests/contracts/sales.test.mjs')], {
        cwd, encoding: 'utf8', timeout: 60000, env: stockEnv,
      });
    } catch (error) {
      console.error(scrub(error.stdout).slice(-5000));
      throw commandError('stock sales contract', error);
    }
    assert.match(output, /^ok 1 - recover one RM15 receipt per installation after retry\s*$/m);
    assert.match(output, /^# tests 1\s*$/m);
    assert.match(output, /^# pass 1\s*$/m);
    assert.match(output, /^# fail 0\s*$/m);
    assert.match(output, /^# skipped 0\s*$/m);
    console.log(scrub(output.trim()));
  }

  function diagnostic() {
    for (const f of fixtures.filter(site => site.owns())) {
      for (const args of [['ps'], ['logs', '--no-color', '--tail', '25', 'db', 'api', 'worker']]) {
        try { console.error(`${f.project} ${args[0]}:\n${scrub(f.command(args))}`); }
        catch (error) { console.error(scrub(error.message)); }
      }
    }
  }
  return { fixture, close, stockSales, diagnostic, dir, scrub };
}

export async function http(f, options) {
  const response = options.body
    ? await fetch(`${f.url}/sales`, { method: 'POST', headers: { authorization: `Bearer ${f.token}`,
      connection: 'close', 'content-type': 'application/json', 'idempotency-key': options.key }, body: JSON.stringify(options.body), redirect: 'error',
      signal: AbortSignal.timeout(30000) })
    : await fetch(`${f.url}/checkouts/${options.checkoutId}`, { headers: { authorization: `Bearer ${f.token}`, connection: 'close' }, redirect: 'error', signal: AbortSignal.timeout(30000) });
  return { status: response.status, body: await response.json() };
}

export function problem(response, status, code) {
  assert.equal(response.status, status);
  assert.equal(response.body.statusCode, status);
  assert.equal(response.body.code, code);
}

export function snapshot(f, input, otherKeys = []) {
  const checkout = id(input.body.checkoutId);
  const keys = [input.key, ...otherKeys].map(id).join(',');
  const selections = {
    checkouts: [`id=${checkout}`, 'id'], orders: [`checkout_id=${checkout}`, 'id'],
    order_items: [`order_id IN (SELECT id FROM orders WHERE checkout_id=${checkout})`, 'order_id,line_number'],
    payments: [`checkout_id=${checkout}`, 'id'],
    payment_allocations: [`payment_id IN (SELECT id FROM payments WHERE checkout_id=${checkout})`, 'payment_id,order_id'],
    receipts: [`order_id IN (SELECT id FROM orders WHERE checkout_id=${checkout})`, 'id'],
    checkout_requests: [`checkout_id=${checkout} OR idempotency_key IN (${keys})`, 'idempotency_key'],
    outbox_events: [`order_id IN (SELECT id FROM orders WHERE checkout_id=${checkout})`, 'id'],
  };
  const columns = Object.entries(selections).map(([table, [where, order]]) =>
    `'${table}', (SELECT coalesce(jsonb_agg(to_jsonb(x)), '[]'::jsonb) FROM (SELECT * FROM ${table} WHERE ${where} ORDER BY ${order}) x)`);
  return JSON.parse(f.sql(`SELECT jsonb_build_object(${columns.join(',')})`));
}

export function counts(data) {
  return Object.fromEntries(Object.entries(data).map(([name, items]) => [name, items.length]));
}

export function oneSettlement(f, label, input, sale, extraKeys = []) {
  const data = snapshot(f, input, extraKeys);
  assert.ok(Object.values(counts(data)).every(count => count === 1), `${label}: ${JSON.stringify(counts(data))}`);
  assert.equal(data.checkouts[0].status, 'paid');
  assert.equal(data.checkouts[0].order_id, sale.orderId);
  assert.equal(data.orders[0].id, sale.orderId);
  assert.equal(data.orders[0].sale_id, sale.saleId);
  assert.equal(data.orders[0].business_date, sale.businessDate);
  assert.equal(data.orders[0].total_sen, 1500);
  assert.equal(data.order_items[0].line_total_sen, 1500);
  assert.equal(data.payments[0].status, 'settled');
  assert.deepEqual([data.payments[0].total_sen, data.payments[0].tendered_sen, data.payments[0].change_sen], [1500, 2000, 500]);
  assert.equal(data.payment_allocations[0].amount_sen, 1500);
  assert.equal(data.payment_allocations[0].payment_id, data.payments[0].id);
  assert.equal(data.payment_allocations[0].order_id, sale.orderId);
  assert.equal(data.receipts[0].id, sale.receiptId);
  assert.equal(data.receipts[0].payment_id, data.payments[0].id);
  assert.equal(data.receipts[0].order_id, sale.orderId);
  assert.equal(data.receipts[0].total_sen, 1500);
  assert.deepEqual(data.checkout_requests[0].response, sale);
  assert.equal(data.checkout_requests[0].idempotency_key, input.key);
  assert.equal(data.outbox_events[0].job_id, `order.updated:${sale.orderId}:1`);
  assert.equal(data.outbox_events[0].payload.eventId, data.outbox_events[0].id);
  assert.equal(data.outbox_events[0].payload.orderId, sale.orderId);
  assert.equal(data.outbox_events[0].payload.saleId, sale.saleId);
  assert.equal(data.outbox_events[0].payload.type, 'order.updated');
  assert.equal(data.outbox_events[0].payload.revision, 1);
  return data;
}

export async function published(f, sale) {
  return eventually(`${f.site} publishes job for ${sale.orderId}`, () => f.sql(`
    SELECT id FROM outbox_events WHERE order_id=${id(sale.orderId)} AND status='published'`) || null);
}

export function retire(f, input) {
  f.sql(`SELECT api_retire_idempotency_key(${id(input.key)})`);
}

export function blocked(f, holder, role, relation) {
  assert.ok(Number.isSafeInteger(holder) && holder > 0);
  return eventually(`observed ${role} blocked by ${holder}`, () => {
    const wait = relation ? `AND wait_event = ${fixtureText(relation.toLowerCase())}` : '';
    const pid = Number(f.sql(`SELECT pid FROM pg_stat_activity WHERE datname=current_database()
      AND application_name=${fixtureText(role)} AND wait_event_type='Lock'
      AND ${holder}=ANY(pg_blocking_pids(pid)) ${wait} ORDER BY pid LIMIT 1`));
    return pid || null;
  });
}

export function readIntent(file) {
  return JSON.parse(readFileSync(file, 'utf8'));
}
