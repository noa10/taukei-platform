import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { realpathSync } from "node:fs";
import { createInterface } from "node:readline";

function verifyTarget(site, expected, database = "taukei") {
  const [port, api] = expected === "a" ? [55431, 3101] : [55432, 3102];
  assert.equal(site.site, expected);
  assert.equal(site.apiPort, api);
  assert.equal(site.query("SELECT current_database(), inet_server_port()", "postgres", database),
    database + "|" + port);
  assert.equal(realpathSync(site.query("SHOW data_directory", "postgres", database)), realpathSync(site.data));
  assert.equal(site.query("SELECT installation_id,allowed_host FROM installations WHERE active", "postgres", database),
    expected + "|127.0.0.1:" + api);
}

function ledger(site, database = "taukei", excludeReceipt) {
  const filter = excludeReceipt
    ? `WHERE p.id <> (SELECT payment_id FROM receipts WHERE id='${excludeReceipt}')`
    : "";
  return JSON.parse(site.query(`SELECT json_build_object(
    'orders', (SELECT count(*) FROM orders),
    'receipts', (SELECT count(*) FROM receipts),
    'payments', count(*), 'totalSen', coalesce(sum(total_sen),0),
    'paymentDigest', md5(string_agg(p::text, ',' ORDER BY id))
  ) FROM payments p ${filter}`, "postgres", database));
}

async function sell(site) {
  const response = await fetch(`http://127.0.0.1:${site.apiPort}/api/v1/sales`, {
    method: "POST", signal: AbortSignal.timeout(10000),
    headers: { authorization: "Bearer " + site.token, "Content-Type": "application/json",
      "Idempotency-Key": randomUUID() },
    body: JSON.stringify({
      checkoutId: randomUUID(), shiftId: "shift-synthetic-001",
      items: [{ productId: "nasi-lemak-ayam", quantity: 1, modifierIds: ["extra-ayam"] }],
      payment: { method: "cash", tenderedSen: 2000 }
    })
  });
  assert.equal(response.status, 201);
  const sale = await response.json();
  assert.equal(sale.totalSen, 1500);
  assert.match(sale.receiptId, /^[0-9a-f-]{36}$/);
  return sale.receiptId;
}

export async function restoreDrill(a, b) {
  verifyTarget(a, "a");
  verifyTarget(b, "b");
  assert.throws(() => verifyTarget(b, "a"), assert.AssertionError);
  assert.throws(() => verifyTarget({ ...a, query: b.query }, "a"), assert.AssertionError);
  const snapshot = ledger(a);
  assert.ok(snapshot.payments > 0);
  const originalB = ledger(b);
  const backupStarted = performance.now();
  const dump = a.dump();
  const backupFinished = performance.now();
  const missing = await sell(a);
  const incident = performance.now();
  verifyTarget(a, "a");
  a.query("CREATE DATABASE restore_a TEMPLATE template0", "postgres", "postgres");
  a.query("REVOKE ALL ON DATABASE restore_a FROM PUBLIC; GRANT CONNECT ON DATABASE restore_a TO taukei_app",
    "postgres", "restore_a");
  const child = a.restore();
  const closed = once(child, "close");
  const lines = createInterface({ input: child.stdout });
  let writeError;
  child.stdin.on("error", error => { writeError = error; });
  try {
    child.stdin.write("BEGIN;\n");
    child.stdin.write(dump);
    child.stdin.write("\n\\echo loaded_a\n");
    let receiptB;
    for await (const line of lines) {
      if (line !== "loaded_a") continue;
      // Hold the loaded restore uncommitted until B acknowledges a real sale.
      receiptB = await sell(b);
      child.stdin.end("COMMIT;\n");
      break;
    }
    const [code] = await closed;
    if (writeError) throw writeError;
    assert.equal(code, 0);
    assert.ok(receiptB);
    verifyTarget(a, "a", "restore_a");
    assert.deepEqual(ledger(a, "restore_a"), snapshot);
    const exportTotal = a.query(`SELECT sum(total_sen) FROM api_export_sales(
      'a','127.0.0.1:3101','staff-manager-a',1,NULL,now())`, "taukei_app", "restore_a");
    assert.equal(Number(exportTotal), snapshot.totalSen);
    const hasReceipt = (site, id, db) =>
      site.query(`SELECT count(*) FROM receipts WHERE id='${id}'`, "postgres", db);
    assert.equal(hasReceipt(a, missing, "taukei"), "1");
    assert.equal(hasReceipt(a, missing, "restore_a"), "0");
    assert.equal(hasReceipt(a, receiptB, "restore_a"), "0");
    verifyTarget(b, "b");
    assert.equal(hasReceipt(b, receiptB, "taukei"), "1");
    const currentB = ledger(b);
    assert.equal(ledger(b, "taukei", receiptB).paymentDigest, originalB.paymentDigest);
    assert.equal(currentB.totalSen, originalB.totalSen + 1500);
    assert.equal(currentB.payments, originalB.payments + 1);
    console.log("TK-008 verified", JSON.stringify({
      snapshot, receiptB, excludedReceiptA: missing, currentB,
      recoveryMs: Math.ceil(performance.now() - incident),
      backupMs: Math.ceil(backupFinished - backupStarted),
      lossWindowUpperBoundMs: Math.ceil(incident - backupStarted)
    }));
  } finally {
    child.stdin.destroy();
    if (child.exitCode === null) child.kill();
    await closed;
  }
}
