import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { once } from "node:events";
import { access, mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const SITES = ["a", "b"];
const CLIENT_SCRIPT = fileURLToPath(import.meta.url);
const INTENT_SCHEMA = "taukei.tk005.retry-intent.v1";
const ORIGINALS_SCHEMA = "taukei.tk005.original-receipts.v1";
const apiUrl = site => `http://127.0.0.1:${site === "a" ? 3101 : 3102}/api/v1`;
const sqlString = value => `'${String(value).replaceAll("'", "''")}'`;
const sha256 = value => createHash("sha256").update(value).digest("hex");
const EMPTY = {
  checkouts: 0,
  orders: 0,
  orderItems: 0,
  payments: 0,
  allocations: 0,
  receipts: 0,
  requests: 0,
  outbox: 0
};
const ONE = Object.fromEntries(Object.keys(EMPTY).map(name => [name, 1]));

function saleBody(checkoutId, tenderedSen = 2000) {
  return {
    checkoutId,
    shiftId: "shift-synthetic-001",
    items: [{ productId: "nasi-lemak-ayam", quantity: 1, modifierIds: ["extra-ayam"] }],
    payment: { method: "cash", tenderedSen }
  };
}

async function droppedSale(url, options) {
  let committed;
  let failure;
  const proxy = createServer(async (request, response) => {
    try {
      const chunks = [];
      for await (const chunk of request) chunks.push(chunk);
      const upstream = await fetch(url, { ...options, body: Buffer.concat(chunks) });
      assert.equal(upstream.status, 201);
      committed = await upstream.json();
    } catch (error) {
      failure = error;
    } finally {
      response.destroy();
    }
  });
  proxy.listen(0, "127.0.0.1");
  await once(proxy, "listening");
  try {
    await assert.rejects(fetch(`http://127.0.0.1:${proxy.address().port}`, options), TypeError);
    if (failure) throw failure;
    assert.ok(committed);
    return committed;
  } finally {
    proxy.close();
  }
}

async function persistJson(path, value) {
  const temporary = `${path}.${process.pid}.tmp`;
  await writeFile(temporary, `${JSON.stringify(value)}\n`, { encoding: "utf8", mode: 0o600 });
  await rename(temporary, path);
}

function clientRequestOptions(task, site, payload, key) {
  if (!SITES.includes(site) || typeof task.apiUrls?.[site] !== "string"
      || typeof task.tokens?.[site] !== "string") {
    throw Error(`TK-005 retry client has no endpoint or credential for site ${site}`);
  }
  return {
    method: "POST",
    headers: {
      authorization: `Bearer ${task.tokens[site]}`,
      "Content-Type": "application/json",
      "Idempotency-Key": key
    },
    body: JSON.stringify(payload)
  };
}

async function originate(task) {
  const intent = {
    schema: INTENT_SCHEMA,
    checkoutId: task.checkoutId,
    key: task.key,
    body: task.body
  };
  assert.equal(intent.body?.checkoutId, intent.checkoutId, "originated intent matches checkout");
  await persistJson(task.intentFile, intent);
  const persisted = JSON.parse(await readFile(task.intentFile, "utf8"));
  assert.deepEqual(persisted, intent);
  const originals = {};
  for (const site of SITES) {
    originals[site] = await droppedSale(
      `${task.apiUrls[site]}/sales`,
      clientRequestOptions(task, site, persisted.body, persisted.key)
    );
  }
  await persistJson(task.originalsFile, {
    schema: ORIGINALS_SCHEMA,
    checkoutId: persisted.checkoutId,
    key: persisted.key,
    originals
  });
  return { mode: "originate", sites: SITES.slice(), originalReceiptsWritten: true };
}

async function replayFromDisk(task) {
  const saved = JSON.parse(await readFile(task.intentFile, "utf8"));
  assert.equal(saved.schema, INTENT_SCHEMA, "saved intent schema");
  assert.deepEqual(Object.keys(saved).sort(), ["body", "checkoutId", "key", "schema"]);
  assert.ok(Array.isArray(task.races) && task.races.length > 0, "replay races");
  const results = await Promise.all(task.races.map(async site => {
    const response = await fetch(
      `${task.apiUrls[site]}/sales`,
      clientRequestOptions(task, site, saved.body, saved.key)
    );
    return { status: response.status, body: await response.json() };
  }));
  return { mode: "replay", races: task.races.slice(), results, intentLoadedFromDisk: true };
}

async function retryClientMain() {
  const task = JSON.parse(process.env.TK005_CLIENT_TASK ?? "null");
  assert.ok(task, "retry client task");
  let result;
  if (task.mode === "originate") result = await originate(task);
  else if (task.mode === "replay") result = await replayFromDisk(task);
  else throw Error("Unknown TK-005 retry client mode");
  Object.assign(result, { pid: process.pid, ppid: process.ppid, nodeVersion: process.version });
  await new Promise((resolve, reject) => {
    process.stdout.write(`${JSON.stringify(result)}\n`, error => error ? reject(error) : resolve());
  });
  process.exit(0);
}

function runRetryClient(task, timeoutMs = 45_000, shutdownMs = 5_000, { spawnImpl, onSpawn } = {}) {
  return new Promise((resolve, reject) => {
    const startedAt = new Date().toISOString();
    let settled = false;
    let stdout = "";
    let stderr = "";
    let primaryError = null;
    let timer;
    let forceTimer;
    let exitTimer;
    const child = spawnImpl ? spawnImpl(task) : spawn(process.execPath, [CLIENT_SCRIPT], {
      env: { ...process.env, TK005_CLIENT_TASK: JSON.stringify(task) },
      stdio: ["ignore", "pipe", "pipe"],
      windowsHide: true
    });
    const confirmedExit = () => child.exitCode !== null || child.signalCode !== null;
    const markConfirmed = error => {
      error.tkClientExitConfirmed = true;
      error.clientExitCode = child.exitCode;
      error.clientSignal = child.signalCode;
      return error;
    };
    const finish = (error, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      clearTimeout(forceTimer);
      clearTimeout(exitTimer);
      if (error) reject(error);
      else resolve(value);
    };
    const finishPendingIfConfirmed = () => {
      if (!primaryError || settled || !confirmedExit()) return;
      const error = markConfirmed(primaryError);
      child.stdout?.destroy();
      child.stderr?.destroy();
      finish(error);
    };
    const initiateShutdown = error => {
      if (settled || primaryError) return;
      primaryError = error;
      if (!child.pid) {
        child.stdout?.destroy();
        child.stderr?.destroy();
        finish(markConfirmed(primaryError));
        return;
      }
      if (confirmedExit()) {
        finishPendingIfConfirmed();
        return;
      }
      try {
        child.kill();
      } catch (killError) {
        primaryError.killError = killError.message;
      }
      const forceMs = Math.max(1, Math.min(2_000, Math.floor(shutdownMs / 2)));
      forceTimer = setTimeout(() => {
        if (settled || confirmedExit()) return;
        try {
          child.kill("SIGKILL");
        } catch (killError) {
          primaryError.forceKillError = killError.message;
        }
      }, forceMs);
      exitTimer = setTimeout(() => {
        if (settled) return;
        if (confirmedExit()) {
          finishPendingIfConfirmed();
          return;
        }
        const unconfirmed = new Error(
          `${primaryError.message}; retry client pid ${child.pid} exit unconfirmed after ${shutdownMs}ms`
        );
        unconfirmed.tkClientExitConfirmed = false;
        unconfirmed.tkClientWorkspaceRetained = true;
        unconfirmed.clientPid = child.pid;
        unconfirmed.cause = primaryError;
        child.stdout?.destroy();
        child.stderr?.destroy();
        child.unref();
        finish(unconfirmed);
      }, shutdownMs);
    };
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("error", error => {
      initiateShutdown(new Error(`TK-005 retry client ${task.mode} stdout pipe error: ${error.message}`));
    });
    child.stderr.on("error", error => {
      initiateShutdown(new Error(`TK-005 retry client ${task.mode} stderr pipe error: ${error.message}`));
    });
    child.stdout.on("data", chunk => {
      stdout += chunk;
      if (stdout.length > 1_000_000) {
        initiateShutdown(new Error("TK-005 retry client output exceeded limit"));
      }
    });
    child.stderr.on("data", chunk => {
      stderr = (stderr + chunk).slice(-16_384);
    });
    child.once("error", error => {
      initiateShutdown(new Error(`TK-005 retry client spawn failed: ${error.message}`));
    });
    child.once("exit", () => {
      finishPendingIfConfirmed();
    });
    child.once("close", (exitCode, signal) => {
      const finishedAt = new Date().toISOString();
      if (primaryError) {
        if (!child.pid || confirmedExit()) {
          finish(markConfirmed(primaryError));
          return;
        }
        const unconfirmed = new Error(
          `${primaryError.message}; retry client closed without confirmed exit status`
        );
        unconfirmed.tkClientExitConfirmed = false;
        unconfirmed.tkClientWorkspaceRetained = true;
        unconfirmed.clientPid = child.pid;
        finish(unconfirmed);
        return;
      }
      if (exitCode !== 0) {
        finish(markConfirmed(
          new Error(`TK-005 retry client ${task.mode} exited ${exitCode ?? signal}: ${stderr.trim()}`)
        ));
        return;
      }
      let result;
      try {
        result = JSON.parse(stdout.trim());
      } catch (error) {
        finish(markConfirmed(
          new Error(`TK-005 retry client ${task.mode} returned invalid JSON: ${error.message}`)
        ));
        return;
      }
      if (!result || typeof result !== "object" || Array.isArray(result)) {
        finish(markConfirmed(
          new Error(`TK-005 retry client ${task.mode} returned invalid reply shape`)
        ));
        return;
      }
      if (result.pid !== child.pid || result.ppid !== process.pid || result.mode !== task.mode) {
        finish(markConfirmed(new Error(`TK-005 retry client ${task.mode} identity mismatch`)));
        return;
      }
      finish(null, {
        pid: child.pid, ppid: process.pid, exitCode, signal,
        startedAt, finishedAt, result
      });
    });
    timer = setTimeout(() => {
      initiateShutdown(new Error(`TK-005 retry client ${task.mode} did not exit within ${timeoutMs}ms`));
    }, timeoutMs);
    if (onSpawn) onSpawn(child);
  });
}

export async function retryClientFailureChecks() {
  const spawnNode = source => () => spawn(process.execPath, ["-e", source], {
    stdio: ["ignore", "pipe", "pipe"],
    windowsHide: true
  });
  const rejection = async promise => {
    try {
      await promise;
    } catch (error) {
      return error;
    }
    throw Error("Expected retry client to fail");
  };
  const pathExists = async path => {
    try {
      await access(path);
      return true;
    } catch (error) {
      if (error?.code === "ENOENT") return false;
      throw error;
    }
  };
  const makeWorkspace = async () => {
    const workspace = await mkdtemp(join(tmpdir(), "taukei-tk005-failure-check-"));
    await writeFile(join(workspace, "intent.json"), "selftest\n", { encoding: "utf8", mode: 0o600 });
    return workspace;
  };

  const invalidWorkspace = await makeWorkspace();
  const invalidShape = await rejection(runRetryClient({ mode: "replay" }, 2_000, 500, {
    spawnImpl: spawnNode('process.stdout.write("null\\n")')
  }));
  assert.match(invalidShape.message, /invalid reply shape/);
  assert.equal(invalidShape.tkClientExitConfirmed, true);
  assert.equal(invalidShape.tkClientWorkspaceRetained, undefined);
  const invalidCleanup = await finalizeRetryClientWorkspace(invalidWorkspace, invalidShape);
  assert.equal(invalidCleanup.removed, true);
  assert.equal(invalidCleanup.retained, undefined);
  assert.equal(await pathExists(invalidWorkspace), false);

  const pipeErrors = [];
  for (const pipe of ["stdout", "stderr"]) {
    const pipeWorkspace = await makeWorkspace();
    let childRef;
    const pipeError = await rejection(runRetryClient({ mode: "replay" }, 4_000, 300, {
      spawnImpl: spawnNode("setInterval(()=>{},1000)"),
      onSpawn: child => {
        childRef = child;
        setImmediate(() => child[pipe].destroy(new Error(`simulated ${pipe} pipe error`)));
      }
    }));
    assert.match(pipeError.message, new RegExp(`${pipe} pipe error`));
    assert.equal(pipeError.tkClientExitConfirmed, true);
    assert.equal(pipeError.tkClientWorkspaceRetained, undefined);
    assert.ok(childRef && (childRef.exitCode !== null || childRef.signalCode !== null));
    const pipeCleanup = await finalizeRetryClientWorkspace(pipeWorkspace, pipeError);
    assert.equal(pipeCleanup.removed, true);
    assert.equal(pipeCleanup.retained, undefined);
    assert.equal(await pathExists(pipeWorkspace), false);
    pipeErrors.push({
      pipe,
      confirmedExit: pipeError.tkClientExitConfirmed,
      workspaceRetained: pipeError.tkClientWorkspaceRetained === true,
      workspaceRemovedOnDisk: pipeCleanup.removed === true && !(await pathExists(pipeWorkspace))
    });
  }

  const stuckWorkspace = await makeWorkspace();
  let stuckChild;
  let realKill;
  let unrefCalls = 0;
  let unconfirmedExit;
  let stuckCleanup;
  let stuckWorkspaceExists;
  try {
    const stuckError = await rejection(runRetryClient({ mode: "replay" }, 250, 120, {
      spawnImpl: () => {
        stuckChild = spawn(process.execPath, ["-e", "setInterval(()=>{},1000)"], {
          stdio: ["ignore", "pipe", "pipe"],
          windowsHide: true
        });
        const originalKill = stuckChild.kill.bind(stuckChild);
        const originalUnref = stuckChild.unref.bind(stuckChild);
        realKill = () => originalKill("SIGKILL");
        stuckChild.kill = () => true;
        stuckChild.unref = () => {
          unrefCalls++;
          originalUnref();
        };
        return stuckChild;
      }
    }));
    assert.equal(stuckError.tkClientExitConfirmed, false);
    assert.equal(stuckError.tkClientWorkspaceRetained, true);
    assert.equal(stuckError.clientPid, stuckChild.pid);
    assert.equal(unrefCalls, 1);
    assert.equal(stuckChild.stdout.destroyed, true);
    assert.equal(stuckChild.stderr.destroyed, true);
    stuckCleanup = await finalizeRetryClientWorkspace(stuckWorkspace, stuckError);
    assert.equal(stuckCleanup.removed, false);
    assert.equal(stuckCleanup.retained, true);
    stuckWorkspaceExists = await pathExists(stuckWorkspace);
    assert.equal(stuckWorkspaceExists, true);
    assert.equal(await readFile(join(stuckWorkspace, "intent.json"), "utf8"), "selftest\n");
    unconfirmedExit = {
      rejected: true,
      confirmedExit: stuckError.tkClientExitConfirmed,
      workspaceRetained: stuckError.tkClientWorkspaceRetained,
      workspaceRetainedOnDisk: stuckCleanup.retained === true && stuckWorkspaceExists,
      pipesDestroyed: stuckChild.stdout.destroyed && stuckChild.stderr.destroyed,
      unrefCalls
    };
  } finally {
    let cleanupError;
    if (stuckChild && !retryChildExited(stuckChild)) {
      try {
        realKill?.();
      } catch (error) {
        cleanupError = new Error(
          `TK-005 selftest stuck child pid ${stuckChild.pid} kill failed: ${error.message}`
        );
      }
      if (!cleanupError) {
        const exited = await waitForRetryChildExit(stuckChild, 3_000);
        if (!exited) {
          cleanupError = new Error(
            `TK-005 selftest stuck child pid ${stuckChild.pid} did not exit within 3000ms`
          );
        }
      }
    }
    if (cleanupError) {
      console.error("Retained TK-005 selftest stuck child workspace", stuckWorkspace,
        `pid=${stuckChild?.pid ?? "unknown"}`, cleanupError.message);
      throw cleanupError;
    }
    if (stuckWorkspace && await pathExists(stuckWorkspace)) {
      try {
        await rm(stuckWorkspace, { recursive: true, force: true });
      } catch (error) {
        throw new Error(
          `TK-005 selftest could not remove ${stuckWorkspace}: ${error.message}`
        );
      }
      if (await pathExists(stuckWorkspace)) {
        throw new Error(`TK-005 selftest workspace still exists after cleanup: ${stuckWorkspace}`);
      }
    }
  }

  return {
    invalidReplyShape: {
      rejected: true,
      confirmedExit: invalidShape.tkClientExitConfirmed,
      workspaceRemovedOnDisk: invalidCleanup.removed === true && !(await pathExists(invalidWorkspace))
    },
    pipeErrors,
    unconfirmedExit
  };
}

function waitForRetryChildExit(child, timeoutMs) {
  return new Promise(resolve => {
    if (child.exitCode !== null || child.signalCode !== null) return resolve(true);
    const done = () => {
      clearTimeout(timer);
      child.off("exit", done);
      resolve(child.exitCode !== null || child.signalCode !== null);
    };
    const timer = setTimeout(done, timeoutMs);
    child.once("exit", done);
  });
}

function retryChildExited(child) {
  return child.exitCode !== null || child.signalCode !== null;
}

async function finalizeRetryClientWorkspace(stateDirectory, error) {
  if (error?.tkClientExitConfirmed === false) {
    return {
      stateDirectory,
      removed: false,
      retained: true,
      reason: "retry client exit was not confirmed"
    };
  }
  try {
    await rm(stateDirectory, { recursive: true, force: true });
    return {
      stateDirectory, removed: true, removedAt: new Date().toISOString()
    };
  } catch (cleanupError) {
    cleanupError.tkClientWorkspaceCleanup = {
      stateDirectory,
      removed: false,
      retained: true,
      reason: cleanupError.message
    };
    throw cleanupError;
  }
}

const clientEvidence = (exchange, extra = {}) => ({
  pid: exchange.pid,
  ppid: exchange.ppid,
  mode: exchange.result.mode,
  exitCode: exchange.exitCode,
  startedAt: exchange.startedAt,
  finishedAt: exchange.finishedAt,
  nodeVersion: exchange.result.nodeVersion,
  ...extra
});

export async function retryChecks(sql, tokens, { restartSite, readWorkerLogs }) {
  assert.equal(typeof restartSite, "function", "retryChecks requires restartSite");
  assert.equal(typeof readWorkerLogs, "function", "retryChecks requires readWorkerLogs");

  const options = (site, payload, key) => ({
    method: "POST",
    headers: {
      authorization: `Bearer ${tokens[site]}`,
      "Content-Type": "application/json",
      "Idempotency-Key": key
    },
    body: JSON.stringify(payload)
  });
  const post = (site, payload, key) => fetch(`${apiUrl(site)}/sales`, options(site, payload, key));
  const problem = async (site, payload, key, expectedStatus, expectedCode, label) => {
    const response = await post(site, payload, key);
    const body = await response.json();
    assert.equal(response.status, expectedStatus, `${label}: ${JSON.stringify(body)}`);
    if (expectedCode) assert.equal(body.code, expectedCode, label);
    return body;
  };
  const ledgerCounts = (site, checkoutId) => JSON.parse(sql(site, `SELECT jsonb_build_object(
    'checkouts', (SELECT count(*) FROM checkouts WHERE id=${sqlString(checkoutId)}),
    'orders', (SELECT count(*) FROM orders WHERE checkout_id=${sqlString(checkoutId)}),
    'orderItems', (
      SELECT count(*) FROM order_items oi JOIN orders o ON o.id=oi.order_id
      WHERE o.checkout_id=${sqlString(checkoutId)}
    ),
    'payments', (SELECT count(*) FROM payments WHERE checkout_id=${sqlString(checkoutId)}),
    'allocations', (
      SELECT count(*) FROM payment_allocations pa JOIN payments p ON p.id=pa.payment_id
      WHERE p.checkout_id=${sqlString(checkoutId)}
    ),
    'receipts', (
      SELECT count(*) FROM receipts r JOIN orders o ON o.id=r.order_id
      WHERE o.checkout_id=${sqlString(checkoutId)}
    ),
    'requests', (SELECT count(*) FROM checkout_requests WHERE checkout_id=${sqlString(checkoutId)}),
    'outbox', (
      SELECT count(*) FROM outbox_events e JOIN orders o ON o.id=e.order_id
      WHERE o.checkout_id=${sqlString(checkoutId)}
    )
  )::text`));
  const totalCounts = site => JSON.parse(sql(site, `SELECT jsonb_build_object(
    'checkouts', (SELECT count(*) FROM checkouts),
    'orders', (SELECT count(*) FROM orders),
    'orderItems', (SELECT count(*) FROM order_items),
    'payments', (SELECT count(*) FROM payments),
    'allocations', (SELECT count(*) FROM payment_allocations),
    'receipts', (SELECT count(*) FROM receipts),
    'requests', (SELECT count(*) FROM checkout_requests),
    'outbox', (SELECT count(*) FROM outbox_events),
    'retirements', (SELECT count(*) FROM idempotency_key_retirements)
  )::text`));
  const sequenceSnapshot = site => JSON.parse(sql(site, `SELECT jsonb_build_object(
    'orderNumberLast', (SELECT last_value FROM order_number_seq),
    'orderNumberCalled', (SELECT is_called FROM order_number_seq),
    'receiptNumberLast', (SELECT last_value FROM receipt_number_seq),
    'receiptNumberCalled', (SELECT is_called FROM receipt_number_seq)
  )::text`));
  const keyCount = (site, key) =>
    sql(site, `SELECT count(*) FROM checkout_requests WHERE idempotency_key=${sqlString(key)}`);
  const requestSnapshot = (site, key) => sql(site, `SELECT payload_fingerprint || '|' ||
    checkout_id || '|' || COALESCE(response::text, 'NULL')
    FROM checkout_requests WHERE idempotency_key=${sqlString(key)}`);
  const waitForApi = async site => {
    for (let attempt = 0; attempt < 120; attempt++) {
      const response = await fetch(`${apiUrl(site)}/health/ready`, { signal: AbortSignal.timeout(1000) }).catch(() => null);
      if (response?.ok && (await response.json()).installationId === site) return;
      await delay(250);
    }
    throw Error(`TK-005 API readiness timeout for ${site}`);
  };
  const waitPublished = async (site, orderId) => {
    let status = "";
    for (let attempt = 0; attempt < 60; attempt++) {
      status = sql(site, `SELECT status FROM outbox_events WHERE order_id=${sqlString(orderId)}`);
      if (status === "published") return;
      await delay(250);
    }
    throw Error(`TK-005 outbox publication timeout for ${site} order ${orderId}: ${status}`);
  };
  const settledFacts = (site, checkoutId) => JSON.parse(sql(site, `SELECT jsonb_build_object(
    'orderTotalSen', o.total_sen,
    'paymentTotalSen', p.total_sen,
    'tenderedSen', p.tendered_sen,
    'changeSen', p.change_sen,
    'receiptTotalSen', r.total_sen,
    'orderCount', (SELECT count(*) FROM orders WHERE checkout_id=${sqlString(checkoutId)}),
    'itemCount', (SELECT count(*) FROM order_items WHERE order_id=o.id),
    'paymentCount', (SELECT count(*) FROM payments WHERE checkout_id=${sqlString(checkoutId)}),
    'allocationCount', (SELECT count(*) FROM payment_allocations WHERE payment_id=p.id AND order_id=o.id),
    'receiptCount', (SELECT count(*) FROM receipts WHERE order_id=o.id),
    'requestCount', (SELECT count(*) FROM checkout_requests WHERE checkout_id=${sqlString(checkoutId)}),
    'outboxCount', (SELECT count(*) FROM outbox_events WHERE order_id=o.id),
    'outboxPublishedCount', (SELECT count(*) FROM outbox_events WHERE order_id=o.id AND status='published')
  )::text
  FROM orders o
  JOIN payments p ON p.checkout_id=o.checkout_id AND p.sale_id=o.sale_id
  JOIN receipts r ON r.order_id=o.id AND r.payment_id=p.id
  WHERE o.checkout_id=${sqlString(checkoutId)}`));

  const ownOrders = { a: [], b: [] };
  const report = {
    clientFailureChecks: await retryClientFailureChecks(),
    fingerprintConflicts: [],
    twoKeyRaces: [],
    precommitFailures: [],
    postCommitRestarts: { restarts: [], races: [], sales: {}, settled: {} },
    retiredUnusedKey: {},
    retiredCommittedReplay: {},
    worker: {}
  };
  const recordSale = (site, checkoutId, key, label, sale) => {
    ownOrders[site].push(sale.orderId);
    assert.equal(sale.totalSen, 1500, `${label} total`);
    assert.equal(sale.changeSen, 500, `${label} change`);
  };

  for (const site of SITES) {
    const checkoutId = randomUUID();
    const key = randomUUID();
    const payload = saleBody(checkoutId);
    const accepted = await post(site, payload, key);
    assert.equal(accepted.status, 201);
    const sale = await accepted.json();
    recordSale(site, checkoutId, key, `${site} fingerprint`, sale);
    await waitPublished(site, sale.orderId);

    const beforeLedger = ledgerCounts(site, checkoutId);
    const beforeTotal = totalCounts(site);
    const beforeRequest = requestSnapshot(site, key);
    const conflict = await problem(
      site,
      saleBody(checkoutId, 3000),
      key,
      409,
      "IDEMPOTENCY_CONFLICT",
      `${site} changed fingerprint`
    );
    assert.deepEqual(ledgerCounts(site, checkoutId), beforeLedger);
    assert.deepEqual(totalCounts(site), beforeTotal);
    assert.equal(requestSnapshot(site, key), beforeRequest);
    report.fingerprintConflicts.push({
      site, checkoutId, key, orderId: sale.orderId, receiptId: sale.receiptId,
      response: conflict.code, ledgerBefore: beforeLedger, ledgerAfter: ledgerCounts(site, checkoutId)
    });
  }

  for (const site of SITES) {
    const checkoutId = randomUUID();
    const keys = [randomUUID(), randomUUID()];
    const payload = saleBody(checkoutId);
    const replies = await Promise.all(keys.map(key => post(site, payload, key)));
    const parsed = await Promise.all(replies.map(async response => ({
      status: response.status, body: await response.json()
    })));
    assert.deepEqual(parsed.map(item => item.status).sort((a, b) => a - b), [201, 409],
      `${site} two-key race statuses`);
    const winnerIndex = parsed.findIndex(item => item.status === 201);
    const loserIndex = winnerIndex === 0 ? 1 : 0;
    assert.equal(parsed[loserIndex].body.code, "CHECKOUT_ALREADY_PAID");
    const sale = parsed[winnerIndex].body;
    recordSale(site, checkoutId, keys[winnerIndex], `${site} two-key race`, sale);
    assert.deepEqual(ledgerCounts(site, checkoutId), ONE);
    assert.equal(keyCount(site, keys[winnerIndex]), "1");
    assert.equal(keyCount(site, keys[loserIndex]), "0");
    await waitPublished(site, sale.orderId);

    const beforeLedger = ledgerCounts(site, checkoutId);
    const beforeTotal = totalCounts(site);
    const thirdKey = randomUUID();
    const third = await problem(site, saleBody(checkoutId), thirdKey, 409, "CHECKOUT_ALREADY_PAID",
      `${site} second key on paid checkout`);
    assert.deepEqual(ledgerCounts(site, checkoutId), beforeLedger);
    assert.deepEqual(totalCounts(site), beforeTotal);
    assert.equal(keyCount(site, thirdKey), "0");
    report.twoKeyRaces.push({
      site, checkoutId, keys, winnerKey: keys[winnerIndex], loserKey: keys[loserIndex],
      statuses: parsed.map(item => item.status), conflict: third.code,
      orderId: sale.orderId, receiptId: sale.receiptId, ledger: beforeLedger,
      thirdKeyRows: keyCount(site, thirdKey)
    });
  }

  for (const site of SITES) {
    const checkoutId = randomUUID();
    const key = randomUUID();
    const payload = saleBody(checkoutId);
    const beforeTotal = totalCounts(site);
    let failureBody;
    try {
      sql(site, `DROP TRIGGER IF EXISTS tk005_inject_outbox_failure ON outbox_events;
        DROP FUNCTION IF EXISTS tk005_inject_outbox_failure();
        CREATE FUNCTION tk005_inject_outbox_failure() RETURNS trigger LANGUAGE plpgsql AS $tk$
        BEGIN
          IF NEW.payload->>'checkoutId' = ${sqlString(checkoutId)} THEN
            RAISE EXCEPTION 'TK005_INJECTED_PRECOMMIT_FAILURE' USING ERRCODE = 'P0001';
          END IF;
          RETURN NEW;
        END
        $tk$;
        CREATE TRIGGER tk005_inject_outbox_failure BEFORE INSERT ON outbox_events
        FOR EACH ROW EXECUTE FUNCTION tk005_inject_outbox_failure();`);
      const failed = await post(site, payload, key);
      failureBody = await failed.json();
      assert.equal(failed.status, 500, `${site} injected precommit failure status`);
      assert.equal(failureBody.code, "INTERNAL_ERROR");
      assert.deepEqual(ledgerCounts(site, checkoutId), EMPTY);
      assert.deepEqual(totalCounts(site), beforeTotal);
      assert.equal(keyCount(site, key), "0");
    } finally {
      sql(site, `DROP TRIGGER IF EXISTS tk005_inject_outbox_failure ON outbox_events;
        DROP FUNCTION IF EXISTS tk005_inject_outbox_failure();`);
    }
    const retried = await post(site, payload, key);
    const retryBody = await retried.json();
    assert.equal(retried.status, 201, `${site} retry after injected rollback: ${JSON.stringify(retryBody)}`);
    recordSale(site, checkoutId, key, `${site} retry after rollback`, retryBody);
    assert.deepEqual(ledgerCounts(site, checkoutId), ONE);
    assert.equal(keyCount(site, key), "1");
    await waitPublished(site, retryBody.orderId);
    report.precommitFailures.push({
      site, checkoutId, key, injectedError: failureBody.code,
      afterFailure: EMPTY, afterRetry: ledgerCounts(site, checkoutId),
      orderId: retryBody.orderId, receiptId: retryBody.receiptId,
      totalSen: retryBody.totalSen, changeSen: retryBody.changeSen, retryStatus: retried.status
    });
  }

  const committedCheckoutId = randomUUID();
  const committedKey = randomUUID();
  const committedBody = saleBody(committedCheckoutId);
  const clientWorkspace = await mkdtemp(join(tmpdir(), "taukei-tk005-client-"));
  const intentFile = join(clientWorkspace, "intent.json");
  const originalsFile = join(clientWorkspace, "originals.json");
  const apiUrls = { a: apiUrl("a"), b: apiUrl("b") };
  let committed;
  let beforeReplayTotal;
  let beforeReplaySequences;
  let beforeReplayRequest;
  let unusedRetiredKey;
  let clientStateCleanup;
  let clientStateError;
  const retiredRows = site => JSON.parse(sql(site, `SELECT jsonb_build_object(
    'committed', (SELECT count(*) FROM idempotency_key_retirements WHERE idempotency_key=${sqlString(committedKey)}),
    'unused', (SELECT count(*) FROM idempotency_key_retirements WHERE idempotency_key=${sqlString(unusedRetiredKey)}),
    'total', (SELECT count(*) FROM idempotency_key_retirements)
  )::text`));
  try {
    const origination = await runRetryClient({
      mode: "originate", intentFile, originalsFile, apiUrls, tokens,
      checkoutId: committedCheckoutId, key: committedKey, body: committedBody
    });
    assert.equal(origination.result.mode, "originate");
    assert.equal(origination.result.pid, origination.pid);
    assert.equal(origination.result.ppid, process.pid);
    assert.notEqual(origination.pid, process.pid);
    assert.deepEqual(origination.result.sites, SITES);
    const intentBytes = await readFile(intentFile);
    const originalBytes = await readFile(originalsFile);
    const persistedIntent = JSON.parse(intentBytes.toString("utf8"));
    assert.deepEqual(persistedIntent, {
      schema: INTENT_SCHEMA, checkoutId: committedCheckoutId, key: committedKey, body: committedBody
    });
    const originalsEnvelope = JSON.parse(originalBytes.toString("utf8"));
    assert.equal(originalsEnvelope.schema, ORIGINALS_SCHEMA);
    assert.equal(originalsEnvelope.checkoutId, committedCheckoutId);
    assert.equal(originalsEnvelope.key, committedKey);
    committed = originalsEnvelope.originals;
    for (const site of SITES) {
      recordSale(site, committedCheckoutId, committedKey, `${site} post-commit lost response`, committed[site]);
      assert.deepEqual(ledgerCounts(site, committedCheckoutId), ONE);
      await waitPublished(site, committed[site].orderId);
    }
    assert.notEqual(committed.a.orderId, committed.b.orderId);
    assert.notEqual(committed.a.receiptId, committed.b.receiptId);
    assert.notEqual(committed.a.saleId, committed.b.saleId);
    const originationEvidence = clientEvidence(origination, {
      savedIntentFile: intentFile,
      savedIntentSha256: sha256(intentBytes),
      originalReceiptsFile: originalsFile,
      originalReceiptsSha256: sha256(originalBytes),
      intentsPersistedBeforeRequest: true,
      exitedBeforeServerRestart: true
    });

    unusedRetiredKey = randomUUID();
    const retire = (site, key) => sql(site,
      `SELECT admin_retire_idempotency_key(${sqlString(key)})::text`);
    assert.equal(retire("a", committedKey), "true");
    assert.equal(retire("a", unusedRetiredKey), "true");
    assert.deepEqual(retiredRows("a"), { committed: 1, unused: 1, total: 2 });
    assert.deepEqual(retiredRows("b"), { committed: 0, unused: 0, total: 0 });

    beforeReplayTotal = totalCounts("a");
    beforeReplaySequences = sequenceSnapshot("a");
    beforeReplayRequest = requestSnapshot("a", committedKey);
    const infoA = await restartSite("a");
    report.postCommitRestarts.restarts.push({site:"a", keptSiteRunning:"b", ...infoA});
    assert.ok(Date.parse(origination.finishedAt) <= Date.parse(infoA.restartedAt),
      "originating client exited before A restart");
    await waitForApi("a");
    assert.equal(keyCount("a", committedKey), "1");
    assert.equal(keyCount("b", committedKey), "1");
    assert.deepEqual(retiredRows("a"), { committed: 1, unused: 1, total: 2 });

    const replayAExchange = await runRetryClient({
      mode: "replay", intentFile, apiUrls, tokens, races: ["a", "a", "b", "b"]
    });
    assert.equal(replayAExchange.result.mode, "replay");
    assert.equal(replayAExchange.result.intentLoadedFromDisk, true);
    assert.deepEqual(replayAExchange.result.races, ["a", "a", "b", "b"]);
    assert.notEqual(replayAExchange.pid, origination.pid);
    assert.notEqual(replayAExchange.pid, process.pid);
    assert.equal(replayAExchange.result.pid, replayAExchange.pid);
    assert.equal(replayAExchange.result.ppid, process.pid);
    assert.ok(Date.parse(replayAExchange.startedAt) >= Date.parse(infoA.restartedAt),
      "first replay client started after A restart");
    const racedBodies = replayAExchange.result.results;
    assert.deepEqual(racedBodies.map(item => item.status), [201, 201, 201, 201]);
    assert.deepEqual(racedBodies[0].body, committed.a);
    assert.deepEqual(racedBodies[1].body, committed.a);
    assert.deepEqual(racedBodies[2].body, committed.b);
    assert.deepEqual(racedBodies[3].body, committed.b);
    assert.deepEqual(ledgerCounts("a", committedCheckoutId), ONE);
    assert.deepEqual(ledgerCounts("b", committedCheckoutId), ONE);
    assert.equal(keyCount("a", committedKey), "1");
    assert.equal(keyCount("b", committedKey), "1");
    assert.equal(requestSnapshot("a", committedKey), beforeReplayRequest);
    assert.deepEqual(totalCounts("a"), beforeReplayTotal);
    assert.deepEqual(sequenceSnapshot("a"), beforeReplaySequences);
    const replayAClient = clientEvidence(replayAExchange, {
      afterRestart: "a", keptRunning: ["b"], intentReadFromDisk: true,
      requestedSites: replayAExchange.result.races
    });
    report.postCommitRestarts.races.push({
      afterRestart:["a"], keptRunning:["b"], clientPid:replayAExchange.pid,
      statuses:racedBodies.map(item => item.status),
      originalReceiptA:racedBodies[0].body.receiptId,
      originalReceiptB:racedBodies[2].body.receiptId,
      unmatchedReplies:false
    });

    const infoB = await restartSite("b");
    report.postCommitRestarts.restarts.push({site:"b", ...infoB});
    await waitForApi("b");
    assert.equal(keyCount("b", committedKey), "1");
    const replayBExchange = await runRetryClient({
      mode: "replay", intentFile, apiUrls, tokens, races: ["a", "b", "b"]
    });
    assert.equal(replayBExchange.result.mode, "replay");
    assert.equal(replayBExchange.result.intentLoadedFromDisk, true);
    assert.deepEqual(replayBExchange.result.races, ["a", "b", "b"]);
    assert.notEqual(replayBExchange.pid, replayAExchange.pid);
    assert.notEqual(replayBExchange.pid, origination.pid);
    assert.notEqual(replayBExchange.pid, process.pid);
    assert.equal(replayBExchange.result.pid, replayBExchange.pid);
    assert.equal(replayBExchange.result.ppid, process.pid);
    assert.ok(Date.parse(replayBExchange.startedAt) >= Date.parse(infoB.restartedAt),
      "second replay client started after B restart");
    const racedBodiesAfterB = replayBExchange.result.results;
    assert.deepEqual(racedBodiesAfterB.map(item => item.status), [201, 201, 201]);
    assert.deepEqual(racedBodiesAfterB[0].body, committed.a);
    assert.deepEqual(racedBodiesAfterB[1].body, committed.b);
    assert.deepEqual(racedBodiesAfterB[2].body, committed.b);
    assert.deepEqual(ledgerCounts("a", committedCheckoutId), ONE);
    assert.deepEqual(ledgerCounts("b", committedCheckoutId), ONE);
    assert.equal(keyCount("a", committedKey), "1");
    assert.equal(keyCount("b", committedKey), "1");
    assert.equal(requestSnapshot("a", committedKey), beforeReplayRequest);
    assert.deepEqual(totalCounts("a"), beforeReplayTotal);
    assert.deepEqual(sequenceSnapshot("a"), beforeReplaySequences);
    const replayBClient = clientEvidence(replayBExchange, {
      afterRestart: "b", keptRunning: ["a"], intentReadFromDisk: true,
      requestedSites: replayBExchange.result.races
    });
    report.postCommitRestarts.races.push({
      afterRestart:["b"], keptRunning:["a"], clientPid:replayBExchange.pid,
      statuses:racedBodiesAfterB.map(item => item.status),
      originalReceiptA:racedBodiesAfterB[0].body.receiptId,
      originalReceiptB:racedBodiesAfterB[1].body.receiptId,
      unmatchedReplies:false
    });
    await Promise.all([
      waitPublished("a", committed.a.orderId),
      waitPublished("b", committed.b.orderId)
    ]);
    const afterReplayTotal = totalCounts("a");
    const afterReplaySequences = sequenceSnapshot("a");
    assert.deepEqual(afterReplayTotal, beforeReplayTotal);
    assert.deepEqual(afterReplaySequences, beforeReplaySequences);
    report.retiredCommittedReplay = {
      site: "a", checkoutId: committedCheckoutId, key: committedKey,
      body: committedBody, retired: retiredRows("a").committed,
      raceStatuses: [
        ...racedBodies.map(item => item.status),
        ...racedBodiesAfterB.map(item => item.status)
      ],
      originalA: committed.a, originalB: committed.b,
      ledgerA: ledgerCounts("a", committedCheckoutId), ledgerB: ledgerCounts("b", committedCheckoutId),
      requestUnchanged: requestSnapshot("a", committedKey) === beforeReplayRequest,
      totalCountsBeforeA: beforeReplayTotal,
      totalCountsAfterA: afterReplayTotal,
      totalCountsUnchangedOnA: Object.keys(beforeReplayTotal).every(key => afterReplayTotal[key] === beforeReplayTotal[key]),
      sequenceSnapshotBeforeA: beforeReplaySequences,
      sequenceSnapshotAfterA: afterReplaySequences,
      sequencesUnchangedOnA: JSON.stringify(beforeReplaySequences) === JSON.stringify(afterReplaySequences),
      replayOrigins: [
        "retired-a", "retired-a", "unretired-b", "unretired-b",
        "retired-a", "unretired-b", "unretired-b"
      ],
      retiredKeyReplyCount: 3,
      unretiredKeyReplyCount: 4,
      originationClient: originationEvidence,
      replayClients: [replayAClient, replayBClient],
      allClientPidsDistinct: new Set([origination.pid, replayAExchange.pid, replayBExchange.pid]).size === 3,
      freshClientAfterEachServerRestart: true
    };
    assert.equal(report.retiredCommittedReplay.allClientPidsDistinct, true);
    report.postCommitRestarts.sales = committed;
    for (const site of SITES) {
      const settled = settledFacts(site, committedCheckoutId);
      assert.equal(settled.orderCount, 1);
      assert.equal(settled.itemCount, 1);
      assert.equal(settled.paymentCount, 1);
      assert.equal(settled.allocationCount, 1);
      assert.equal(settled.receiptCount, 1);
      assert.equal(settled.requestCount, 1);
      assert.equal(settled.outboxCount, 1);
      assert.equal(settled.outboxPublishedCount, 1);
      assert.equal(settled.orderTotalSen, 1500);
      assert.equal(settled.paymentTotalSen, 1500);
      assert.equal(settled.tenderedSen, 2000);
      assert.equal(settled.changeSen, 500);
      assert.equal(settled.receiptTotalSen, 1500);
      report.postCommitRestarts.settled[site] = settled;
    }
  } catch (error) {
    clientStateError = error;
    if (error?.tkClientExitConfirmed === false) {
      console.error("Retained TK-005 retry client workspace", clientWorkspace, error.message);
    }
    throw error;
  } finally {
    try {
      clientStateCleanup = await finalizeRetryClientWorkspace(clientWorkspace, clientStateError);
    } catch (error) {
      clientStateCleanup = error.tkClientWorkspaceCleanup;
      console.error("Retained TK-005 retry client workspace after cleanup failure",
        clientWorkspace, error.message);
      throw error;
    }
    if (clientStateCleanup.retained) {
      console.error("Retained TK-005 retry client workspace", clientWorkspace,
        clientStateCleanup.reason);
    }
  }
  report.retiredCommittedReplay.clientStateCleanup = clientStateCleanup;

  const beforeRetiredMismatch = totalCounts("a");
  const beforeMismatchSequences = sequenceSnapshot("a");
  const mismatch = await problem(
    "a", saleBody(committedCheckoutId, 3000), committedKey, 409, "IDEMPOTENCY_CONFLICT",
    "retired committed key with changed fingerprint"
  );
  assert.deepEqual(totalCounts("a"), beforeRetiredMismatch);
  assert.deepEqual(sequenceSnapshot("a"), beforeMismatchSequences);
  assert.equal(requestSnapshot("a", committedKey), beforeReplayRequest);
  assert.deepEqual(ledgerCounts("a", committedCheckoutId), ONE);

  const retiredCheckoutId = randomUUID();
  const retiredBody = saleBody(retiredCheckoutId);
  const beforeRejectTotal = totalCounts("a");
  const beforeRejectSequences = sequenceSnapshot("a");
  const rejected = await problem("a", retiredBody, unusedRetiredKey, 409, "IDEMPOTENCY_KEY_RETIRED",
    "unused key retired on A");
  const afterRejectionSequences = sequenceSnapshot("a");
  assert.deepEqual(ledgerCounts("a", retiredCheckoutId), EMPTY);
  assert.equal(keyCount("a", unusedRetiredKey), "0");
  assert.deepEqual(totalCounts("a"), beforeRejectTotal);
  assert.deepEqual(afterRejectionSequences, beforeRejectSequences);
  const acceptedOnB = await post("b", retiredBody, unusedRetiredKey);
  const acceptedOnBbody = await acceptedOnB.json();
  assert.equal(acceptedOnB.status, 201);
  recordSale("b", retiredCheckoutId, unusedRetiredKey, "B reuse of A-retired key", acceptedOnBbody);
  assert.deepEqual(ledgerCounts("b", retiredCheckoutId), ONE);
  assert.equal(keyCount("b", unusedRetiredKey), "1");
  await waitPublished("b", acceptedOnBbody.orderId);
  assert.equal(sql("a", `SELECT count(*) FROM outbox_events WHERE order_id=${sqlString(acceptedOnBbody.orderId)}`), "0");
  const rejectedRowsAfterB = ledgerCounts("a", retiredCheckoutId);
  const rejectedKeyAfterB = keyCount("a", unusedRetiredKey);
  assert.deepEqual(rejectedRowsAfterB, EMPTY);
  assert.equal(rejectedKeyAfterB, "0");
  assert.deepEqual(totalCounts("a"), beforeRejectTotal);
  const afterBReuseSequences = sequenceSnapshot("a");
  assert.deepEqual(afterBReuseSequences, beforeRejectSequences);
  assert.deepEqual(ledgerCounts("b", committedCheckoutId), ONE);
  assert.deepEqual(ledgerCounts("a", committedCheckoutId), ONE);
  assert.deepEqual(retiredRows("a"), { committed: 1, unused: 1, total: 2 });
  assert.deepEqual(retiredRows("b"), { committed: 0, unused: 0, total: 0 });
  report.retiredUnusedKey = {
    key: unusedRetiredKey, checkoutId: retiredCheckoutId,
    rejection: rejected.code, rejectedRows: ledgerCounts("a", retiredCheckoutId),
    acceptedSite: "b", accepted: acceptedOnBbody, acceptedRows: ledgerCounts("b", retiredCheckoutId),
    retiredRowsA: retiredRows("a"), retiredRowsB: retiredRows("b"),
    retiredCommittedMismatch: mismatch.code,
    rejectedRowsAfterB, rejectedKeyAfterB,
    rejectedSequenceSnapshotBeforeA: beforeRejectSequences,
    rejectedSequenceSnapshotAfterRejectionA: afterRejectionSequences,
    rejectedSequenceSnapshotAfterBReuseA: afterBReuseSequences,
    rejectedSequencesUnchangedOnA:
      JSON.stringify(beforeRejectSequences) === JSON.stringify(afterRejectionSequences)
      && JSON.stringify(beforeRejectSequences) === JSON.stringify(afterBReuseSequences)
  };

  const verifyWorkerLogs = () => {
    const result = {};
    for (const site of SITES) {
      const other = site === "a" ? "b" : "a";
      const log = readWorkerLogs(site);
      const own = new Set(ownOrders[site]);
      const foreign = new Set(ownOrders[other]);
      const seen = new Map();
      let starts = 0;
      for (const line of log.split(/\r?\n/)) {
        const start = line.indexOf("{");
        if (start < 0) continue;
        let event;
        try {
          event = JSON.parse(line.slice(start));
        } catch {
          assert.ok(![...own, ...foreign].some(id => line.includes(id)),
            `worker ${site} logged a malformed fixture event`);
          continue;
        }
        if (event.event === "worker_started") {
          assert.equal(event.installationId, site);
          starts++;
        }
        if (event.event !== "order.updated") continue;
        assert.equal(event.installationId, site);
        const orderId = event.payload?.orderId;
        if (foreign.has(orderId)) assert.fail(`worker ${site} logged opposite-site order ${orderId}`);
        if (own.has(orderId)) {
          assert.equal(event.jobId, `order.updated:${orderId}:1`);
          assert.equal(event.payload.revision, 1);
          assert.equal(event.payload.status, "paid");
          seen.set(orderId, (seen.get(orderId) ?? 0) + 1);
        }
      }
      assert.ok(starts >= 1, `worker ${site} emitted worker_started`);
      for (const orderId of ownOrders[site]) {
        assert.equal(seen.get(orderId), 1, `worker ${site} logged new order ${orderId} exactly once`);
        assert.equal(sql(site, `SELECT count(*) FROM outbox_events WHERE order_id=${sqlString(orderId)} AND status='published'`),
          "1", `${site} published outbox for ${orderId}`);
      }
      for (const orderId of ownOrders[other]) {
        assert.equal(log.includes(orderId), false, `worker ${site} log contains foreign order ${orderId}`);
      }
      result[site] = {
        starts,
        ownOrders: ownOrders[site],
        ownOrdersSeenOnce: ownOrders[site].every(id => seen.get(id) === 1),
        foreignOrderIdsAbsent: ownOrders[other].every(id => !log.includes(id))
      };
    }
    return result;
  };
  let workerLogReports;
  for (let attempt = 0; attempt < 80; attempt++) {
    try {
      workerLogReports = verifyWorkerLogs();
      break;
    } catch (error) {
      if (attempt === 79) throw error;
      await delay(250);
    }
  }
  Object.assign(report.worker, workerLogReports);
  for (const site of SITES) {
    console.log(site, "TK-005 worker", report.worker[site].starts,
      "starts;", report.worker[site].ownOrders.length, "new orders each logged once and published");
  }
  console.log("TK-005 evidence", JSON.stringify(report));
  return report;
}

if (process.argv[1] === CLIENT_SCRIPT) {
  await retryClientMain();
}
