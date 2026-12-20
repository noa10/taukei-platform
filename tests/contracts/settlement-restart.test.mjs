import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { smoke } from '../../scripts/smoke.mjs';
import { attempt, blocked, counts, eventually, freePorts, http, id, makeSuite, migration,
  oneSettlement, preflight, problem, published, readIntent, retire, shift, snapshot, staff } from './support/tk005-fixture.mjs';

// Static, no-daemon Phase 1: node tests/contracts/settlement-restart.test.mjs --preflight
// Phase 2 only after exact MAC bundle verification and explicit permission:
//   pnpm install --frozen-lockfile && pnpm build && pnpm --filter @taukei/api-client-ts build
//   TAUKEI_TK005_MAC_SHA=<full> TAUKEI_TK005_MAC_TREE=<full> TAUKEI_TK005_RUN=1 \
//     node --test tests/contracts/settlement-restart.test.mjs
const root = fileURLToPath(new URL('../../', import.meta.url));
const client = fileURLToPath(new URL('./support/tk005-client.mjs', import.meta.url));
const require = createRequire(import.meta.url);
const assertNoSale = data => assert.ok(Object.values(counts(data)).every(count => count === 0), JSON.stringify(counts(data)));
const changed = tx => ({ ...tx, body: { ...tx.body, payment: { ...tx.body.payment, tenderedSen: 3000 } } });
const lookup = (f, tx) => http(f, { checkoutId: tx.body.checkoutId });
const paid = result => {
  assert.equal(result.status, 201);
  const sale = result.body;
  assert.equal(sale.status, 'paid');
  assert.deepEqual([sale.totalSen, sale.tenderedSen, sale.changeSen], [1500, 2000, 500]);
  assert.match(sale.businessDate, /^\d{4}-\d{2}-\d{2}$/);
  for (const field of ['receiptId', 'saleId', 'orderId']) id(sale[field]);
  return sale;
};

function runClient(suite, f, mode, intent, base = f.url, input) {
  const child = spawn(process.execPath, [client, mode, intent, base], {
    stdio: ['pipe', 'pipe', 'pipe'], env: { TAUKEI_TK005_CLIENT_TOKEN: f.token },
    signal: AbortSignal.timeout(35000),
  });
  child.stdin.on('error', () => {});
  child.stdin.end(input ? JSON.stringify(input) : undefined);
  let stdout = '';
  let stderr = '';
  child.stdout.setEncoding('utf8').on('data', chunk => { stdout += chunk; if (stdout.length > 16384) child.kill(); });
  child.stderr.setEncoding('utf8').on('data', chunk => { stderr = (stderr + chunk).slice(-4000); });
  return once(child, 'close').then(([code]) => {
    assert.equal(code, 0, suite.scrub(stderr));
    return { pid: child.pid, result: JSON.parse(stdout) };
  });
}

async function dropCommittedReply(suite, f, tx, intent) {
  let original;
  let handlerError;
  let requests = 0;
  const proxy = createServer(async (req, res) => {
    try {
      assert.equal(++requests, 1);
      assert.equal(req.method, 'POST');
      assert.equal(req.url, '/api/v1/sales');
      assert.equal(req.headers['idempotency-key'], tx.key);
      assert.deepEqual(readIntent(intent), tx, 'intent must be persisted before request arrived');
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      assert.deepEqual(JSON.parse(Buffer.concat(chunks).toString()), tx.body);
      original = paid(await http(f, tx));
    } catch (error) { handlerError = error; }
    finally { res.destroy(); }
  });
  const listening = once(proxy, 'listening');
  proxy.listen(0, '127.0.0.1');
  await listening;
  try {
    const dropped = await runClient(suite, f, 'record-drop', intent, `http://127.0.0.1:${proxy.address().port}/api/v1`, tx);
    if (handlerError) throw handlerError;
    assert.equal(requests, 1);
    assert.ok(original, 'the upstream 201 must be parsed before dropping the downstream response');
    assert.deepEqual(dropped.result, { lost: true });
    return { original, pid: dropped.pid };
  } finally {
    proxy.closeAllConnections();
    await new Promise((resolve, reject) => proxy.close(error => error ? reject(error) : resolve()));
  }
}

function deniedRetirement(f, tx) {
  assert.equal(f.sql(`SELECT has_table_privilege('taukei_app','retired_idempotency_keys','SELECT,INSERT,UPDATE,DELETE')
    OR has_function_privilege('taukei_app','api_retire_idempotency_key(text)','EXECUTE')`), 'f');
  assert.equal(f.sql(`SELECT count(*) FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) acl
    WHERE p.oid='api_retire_idempotency_key(text)'::regprocedure AND acl.grantee=0 AND acl.privilege_type='EXECUTE'`), '0');
  f.denied('SET ROLE taukei_app; SELECT * FROM retired_idempotency_keys');
  f.denied(`SET ROLE taukei_app; SELECT api_retire_idempotency_key(${id(tx.key)})`);
  assert.equal(f.sql(`SELECT count(*) FROM retired_idempotency_keys WHERE idempotency_key=${id(tx.key)}`), '0');
}

async function assertRetired(f, tx, original) {
  const baseline = snapshot(f, tx);
  problem(await http(f, tx), 409, 'IDEMPOTENCY_KEY_RETIRED');
  problem(await http(f, changed(tx)), 409, 'IDEMPOTENCY_KEY_RETIRED');
  const found = await lookup(f, tx);
  if (original) assert.deepEqual(found, { status: 200, body: original });
  else { problem(found, 404, 'CHECKOUT_NOT_FOUND'); assertNoSale(baseline); }
  assert.deepEqual(snapshot(f, tx), baseline, 'retired POST must not touch sale state');
  assert.equal(f.sql(`SELECT count(*) FROM retired_idempotency_keys WHERE idempotency_key=${id(tx.key)}`), '1');
}

async function upgradeCase(f) {
  await f.up();
  assert.equal(f.sql(`SELECT to_regclass('public.retired_idempotency_keys') IS NULL AND
    to_regprocedure('public.api_retire_idempotency_key(text)') IS NULL`), 't', 'upgrade must start from 0001 only');
  const old = attempt();
  console.log('TK-005 (a) 0001-only confirmed; POST K0');
  const original = paid(await http(f, old));
  console.log(`TK-005 (a) K0 HTTP 201 prior to migration; receipt=${original.receiptId}`);
  await published(f, original);
  f.command(['stop', '-t', '10', 'worker']);
  const before = oneSettlement(f, 'pre-upgrade K0', old, original);
  const sequences = () => f.sql(`SELECT (SELECT ROW(last_value,is_called)::text FROM order_number_seq)
    || ':' || (SELECT ROW(last_value,is_called)::text FROM receipt_number_seq)`);
  const seqBefore = sequences();
  f.command(['exec', '-T', 'db', 'psql', '-XqAt', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'taukei',
    '--single-transaction', '-f', `/fixtures/${migration.replace(/^db\//, '')}`]);
  console.log('TK-005 (a) atomic upgrade applied; checking 0001 receipt, replay and SQL ACLs');
  assert.deepEqual(snapshot(f, old), before, 'all K0 rows and reply must survive additive upgrade');
  assert.deepEqual(await lookup(f, old), { status: 200, body: original });
  assert.deepEqual(await http(f, old), { status: 201, body: original });
  assert.deepEqual(snapshot(f, old), before);
  deniedRetirement(f, old);
  console.log('TK-005 (a) upgraded GET 200 and matching POST 201; app retirement access denied (SQLSTATE 42501)');
  retire(f, old);
  await assertRetired(f, old, original);
  assert.deepEqual(snapshot(f, old), before);
  assert.equal(sequences(), seqBefore, 'upgrade/replay/retirement must not advance original sequences');
  f.down();
  console.log('TK-005 (a) upgrade: 0001 K0 rows, receipt and outbox unchanged; old POST/GET and ACLs checked');
}

async function rollbackCase(f) {
  const tx = attempt();
  const { saleFingerprint } = require(join(root, 'apps/api/dist/sales.service.js'));
  const fingerprint = saleFingerprint(staff, tx.body);
  assert.match(fingerprint, /^[a-f0-9]{64}$/);
  assertNoSale(snapshot(f, tx));
  // All inputs in this literal SQL are constrained generated UUIDs, a verified hex digest or constant seeded fixture data.
  const basket = JSON.stringify(tx.body.items);
  const staged = f.sql(`BEGIN; SET LOCAL ROLE taukei_app;
    SELECT api_create_sale(${id(tx.body.checkoutId)},'${shift}','${staff}',${id(tx.key)},'${fingerprint}',
      '${basket}'::jsonb,'cash',2000,now())->>'totalSen'; ROLLBACK;`);
  assert.equal(staged, '1500', 'must reach the real authority before forced rollback');
  assertNoSale(snapshot(f, tx));
  problem(await lookup(f, tx), 404, 'CHECKOUT_NOT_FOUND');
  const original = paid(await http(f, tx));
  await published(f, original);
  oneSettlement(f, 'retry after rollback', tx, original);
  console.log('TK-005 (b) uncommitted real authority call rolled back all eight rows; exact HTTP retry settled once');
}

async function restartCase(suite, f) {
  const tx = attempt();
  const intent = join(suite.dir, 'client-intent.json');
  const { original, pid } = await dropCommittedReply(suite, f, tx, intent);
  await published(f, original);
  const before = oneSettlement(f, 'before restart', tx, original);
  assert.deepEqual(await lookup(f, tx), { status: 200, body: original });
  const apiBefore = f.service('api');
  const dbBefore = f.sql(`SELECT pg_postmaster_start_time() || '|' || current_setting('data_directory')`);
  f.command(['restart', '-t', '10', 'api'], { timeout: 45000 });
  await f.ready();
  const apiAfter = f.service('api');
  assert.equal(apiAfter.id, apiBefore.id, 'do not replace the API container');
  assert.notEqual(apiAfter.started, apiBefore.started, 'API process must have restarted');
  assert.equal(f.sql(`SELECT pg_postmaster_start_time() || '|' || current_setting('data_directory')`), dbBefore, 'API restart cannot count as PG restart');
  assert.deepEqual(await lookup(f, tx), { status: 200, body: original });
  const dbContainer = f.service('db');
  assert.equal(dbContainer.volume, `${f.project}_data`);
  f.command(['restart', '-t', '10', 'db'], { timeout: 45000 });
  await f.ready();
  const dbRestarted = f.service('db');
  assert.equal(dbRestarted.id, dbContainer.id, 'PG restart must use the same owned container');
  assert.equal(dbRestarted.volume, dbContainer.volume, 'PG restart must use the same named volume');
  assert.notEqual(dbRestarted.started, dbContainer.started);
  const dbAfter = f.sql(`SELECT pg_postmaster_start_time() || '|' || current_setting('data_directory')`);
  assert.notEqual(dbAfter, dbBefore, 'the PostgreSQL postmaster must have restarted');
  assert.equal(dbAfter.split('|')[1], dbBefore.split('|')[1]);
  assert.deepEqual(await lookup(f, tx), { status: 200, body: original });
  const gate = f.txn();
  gate.send(`BEGIN; SELECT pg_backend_pid(); SELECT 'armed' FROM pg_advisory_xact_lock(hashtextextended(${id(tx.key)},0));`);
  const gatePid = Number(await gate.next('replay gate backend PID'));
  assert.ok(Number.isSafeInteger(gatePid) && gatePid > 0);
  assert.equal(await gate.next('replay advisory gate armed'), 'armed');
  const waiting = Promise.all([runClient(suite, f, 'replay', intent), runClient(suite, f, 'replay', intent)]);
  waiting.catch(() => {});
  await eventually('two distinct API transactions waiting on the same replay-key lock', () => Number(f.sql(`
    SELECT count(DISTINCT waiter.pid) FROM pg_locks owned JOIN pg_locks waiter
      USING(locktype,database,classid,objid,objsubid) JOIN pg_stat_activity app ON app.pid=waiter.pid
    WHERE owned.pid=${gatePid} AND owned.locktype='advisory' AND owned.granted AND NOT waiter.granted
      AND app.application_name='taukei-api-${f.site}'`)) >= 2);
  gate.send('COMMIT;');
  await gate.finish();
  const replays = await waiting;
  assert.equal(new Set([pid, ...replays.map(x => x.pid)]).size, 3, 'cold clients must be distinct processes');
  for (const reply of replays) assert.deepEqual(reply.result, { status: 201, body: original });
  assert.deepEqual(snapshot(f, tx), before, 'restart and concurrent replays must add no sale or worker rows');
  console.log(`TK-005 (c) lost upstream 201, API/PG recovery and two cold client replays; checkout=${tx.body.checkoutId} receipt=${original.receiptId}`);
  return { tx, original };
}

async function conflictCases(a, b, tx, original) {
  const secondKey = attempt(tx.body.checkoutId).key;
  const otherCheckout = attempt(undefined, tx.key);
  const before = snapshot(a, tx, [secondKey]);
  const otherBefore = snapshot(a, otherCheckout);
  assertNoSale(Object.fromEntries(Object.entries(otherBefore).filter(([name]) => name !== 'checkout_requests')));
  problem(await http(a, changed(tx)), 409, 'IDEMPOTENCY_CONFLICT');
  problem(await http(a, otherCheckout), 409, 'IDEMPOTENCY_CONFLICT');
  problem(await http(a, { ...tx, key: secondKey }), 409, 'CHECKOUT_ALREADY_PAID');
  assert.deepEqual(snapshot(a, tx, [secondKey]), before);
  assert.deepEqual(snapshot(a, otherCheckout), otherBefore);
  console.log('TK-005 (d/f) same-key fingerprint/checkout mismatch and second-key paid checkout: typed 409, no writes');
  // Retiring the literal key on A must not retire it on B.
  retire(a, tx);
  await assertRetired(a, tx, original);
  problem(await lookup(b, tx), 404, 'CHECKOUT_NOT_FOUND');
  assertNoSale(snapshot(b, tx));
  assert.equal(b.sql(`SELECT count(*) FROM retired_idempotency_keys WHERE idempotency_key=${id(tx.key)}`), '0');
  problem(await http({ ...b, token: a.token }, tx), 401, 'INVALID_SESSION');
  const bSale = paid(await http(b, tx));
  await published(b, bSale);
  const bRows = oneSettlement(b, 'B reused literal A key', tx, bSale);
  const aRows = oneSettlement(a, 'A unchanged by B', tx, original);
  assert.deepEqual(aRows, before);
  for (const table of ['orders', 'payments', 'receipts', 'outbox_events']) assert.notEqual(aRows[table][0].id, bRows[table][0].id);
  for (const [here, foreign] of [[a, bRows], [b, aRows]]) {
    assert.equal(here.sql(`SELECT count(*) FROM outbox_events WHERE id=${id(foreign.outbox_events[0].id)} OR order_id=${id(foreign.orders[0].id)}`), '0');
    assert.equal(here.sql(`SELECT count(*) FROM receipts WHERE id=${id(foreign.receipts[0].id)}`), '0');
  }
  assert.deepEqual(await lookup(b, tx), { status: 200, body: bSale });
  console.log(`TK-005 (f) same checkout/key independent on B; A receipt=${original.receiptId} B receipt=${bSale.receiptId}`);
}

async function lockRace(f) {
  const unused = attempt();
  deniedRetirement(f, unused);
  retire(f, unused);
  await assertRetired(f, unused);
  const prior = attempt();
  const retirement = f.txn();
  retirement.send(`BEGIN; SELECT pg_backend_pid(); SELECT 'held' FROM api_retire_idempotency_key(${id(prior.key)});`);
  const ownerPid = Number(await retirement.next('retirement holder PID'));
  assert.equal(await retirement.next('retirement lock held'), 'held');
  // Register a rejection handler before waiting for the lock to avoid unhandled replay loss on timeout.
  const pending = http(f, prior); pending.catch(() => {});
  await blocked(f, ownerPid, `taukei-api-${f.site}`, 'advisory');
  retirement.send('COMMIT;');
  await retirement.finish();
  problem(await pending, 409, 'IDEMPOTENCY_KEY_RETIRED');
  await assertRetired(f, prior);

  const later = attempt();
  const checkout = id(later.body.checkoutId);
  f.sql(`INSERT INTO checkouts(id,staff_id,shift_id,status,business_date,created_at)
    VALUES (${checkout},'${staff}','${shift}','pending',taukei_business_date(now()),now())`);
  const row = f.txn();
  row.send(`BEGIN; SELECT pg_backend_pid(); SELECT 'held' FROM checkouts WHERE id=${checkout} FOR UPDATE;`);
  const holder = Number(await row.next('checkout row holder PID'));
  assert.equal(await row.next('checkout row held'), 'held');
  const pendingSale = http(f, later); pendingSale.catch(() => {});
  const apiPid = await blocked(f, holder, `taukei-api-${f.site}`);
  const retireAfter = f.txn();
  const role = 'tk005-retire-contender';
  retireAfter.send(`SET application_name='${role}'; BEGIN; SELECT 'retired' FROM api_retire_idempotency_key(${id(later.key)});`);
  await blocked(f, apiPid, role, 'advisory');
  row.send('COMMIT;');
  await row.finish();
  const sale = paid(await pendingSale);
  assert.equal(await retireAfter.next('retirement follows committed sale'), 'retired');
  retireAfter.send('COMMIT;');
  await retireAfter.finish();
  await published(f, sale);
  oneSettlement(f, 'sale wins then retirement', later, sale);
  await assertRetired(f, later, sale);
  console.log('TK-005 (e) unused/settled retired rejection and GET; both SQL lock order histories observed');
}

async function workerCase(f) {
  // Use the real claim function with the real worker stopped; only the owned row gets a test-aged lease.
  f.command(['stop', '-t', '10', 'worker']);
  assert.equal(f.sql(`SELECT count(*) FROM outbox_events WHERE status<>'published'`), '0');
  const tx = attempt();
  const original = paid(await http(f, tx));
  const row = oneSettlement(f, 'worker interrupted', tx, original).outbox_events[0];
  assert.equal(row.status, 'pending');
  assert.equal(f.sql(`SET ROLE taukei_app; SELECT id FROM worker_claim_events('tk005-abandoned',20)`), row.id);
  const claimed = snapshot(f, tx).outbox_events[0];
  assert.equal(claimed.status, 'publishing');
  assert.equal(claimed.attempts, 1);
  assert.equal(claimed.claimed_by, 'tk005-abandoned');
  assert.equal(f.sql(`WITH aged AS (UPDATE outbox_events SET claimed_at=now()-interval '6 minutes'
    WHERE id=${id(row.id)} AND claimed_by='tk005-abandoned' AND status='publishing' RETURNING id) SELECT count(*) FROM aged`), '1');
  f.command(['start', 'worker']);
  assert.equal(await published(f, original), row.id);
  const delivered = oneSettlement(f, 'worker recovered lease', tx, original).outbox_events[0];
  assert.ok(delivered.attempts >= 2);
  assert.notEqual(delivered.claimed_by, 'tk005-abandoned');
  assert.deepEqual(delivered.payload, row.payload);
  assert.equal(f.sql(`SET ROLE taukei_app; SELECT worker_complete_event(${id(row.id)},'tk005-abandoned')`), 'f');
  const beforeRestart = f.service('worker');
  f.command(['restart', '-t', '10', 'worker']);
  await eventually('restarted worker healthy', () => {
    const raw = f.command(['ps', '--format', 'json', 'worker']);
    let entries;
    try { entries = [JSON.parse(raw)].flat(); }
    catch { entries = raw.split('\n').filter(Boolean).map(line => JSON.parse(line)); }
    return entries.some(entry => entry.Service === 'worker' && entry.Health === 'healthy');
  });
  const afterRestart = f.service('worker');
  assert.equal(afterRestart.id, beforeRestart.id);
  assert.notEqual(afterRestart.started, beforeRestart.started);
  assert.deepEqual(snapshot(f, tx).outbox_events, [delivered]);
  const job = delivered.job_id;
  const events = f.command(['logs', '--no-color', '--tail', '500', 'worker']).split(/\r?\n/).flatMap(line => {
    const start = line.indexOf('{');
    try { return start < 0 ? [] : [JSON.parse(line.slice(start))]; } catch { return []; }
  });
  assert.ok(events.some(event => event.jobId === job && event.installationId === f.site));
  for (const event of events.filter(event => event.jobId === job)) {
    assert.equal(event.installationId, f.site);
    assert.equal(event.payload?.eventId, delivered.id);
    assert.equal(event.payload?.revision, 1);
  }
  console.log(`TK-005 (g) pre-completion abandoned claim and post-completion restart; one logical ticket ${job}, attempts=${delivered.attempts}`);
}

if (process.argv.includes('--preflight')) {
  console.log(JSON.stringify(preflight(root)));
} else {
  test('TK-005 settlement restart/race matrix (owned disposable Linux Compose)', {
    skip: process.env.TAUKEI_TK005_RUN !== '1' ? 'Explicit Phase 2 opt-in and verified MAC pin required' : false,
    timeout: 45 * 60 * 1000,
  }, async () => {
    console.log(`TK-005 pinned integration: ${JSON.stringify(preflight(root, true))}`);
    await freePorts(3101, 3102);
    const suite = makeSuite(root);
    try {
      // Do the deliberately 0001-only upgrade in its own short-lived project and volume before fresh A/B.
      const upgrading = suite.fixture('a', 3101, 'upgrade', true);
      await upgradeCase(upgrading);
      await freePorts(3101, 3102);
      const a = suite.fixture('a', 3101, 'fresh-a');
      const b = suite.fixture('b', 3102, 'fresh-b');
      await a.up();
      await b.up();
      for (const f of [a, b]) assert.equal(f.sql(`SELECT to_regclass('public.retired_idempotency_keys') IS NOT NULL`), 't');
      const fixtures = { a, b };
      await smoke((site, query) => fixtures[site].sql(query), { a: a.token, b: b.token }, {
        jwtKeys: { a: a.jwt, b: b.jwt }, readWorkerLogs: site => fixtures[site].command(['logs', '--no-color', '--tail', '1000', 'worker']),
      });
      suite.stockSales(a, b);
      console.log('TK-005 (a) fresh initialized A/B: baseline paired smoke and stock HTTP contract passed');
      await rollbackCase(a);
      const { tx, original } = await restartCase(suite, a);
      await conflictCases(a, b, tx, original);
      await lockRace(a);
      // Let any sales outside this case settle before taking a worker lease intentionally.
      await eventually('prior A jobs published', () => a.sql(`SELECT count(*) FROM outbox_events WHERE status<>'published'`) === '0');
      await workerCase(a);
    } catch (error) {
      suite.diagnostic();
      throw error;
    } finally {
      await suite.close();
      await freePorts(3101, 3102);
      console.log('TK-005 cleanup verified: only owned Compose resources removed, both loopback ports released');
    }
  });
}
