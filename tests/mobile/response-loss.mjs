// Test fixture only. The mobile app talks to a loopback port that withholds
// the POST response after the real API has committed. No production hooks.
import assert from "node:assert/strict";
import { once } from "node:events";
import { createServer } from "node:http";

const host = "127.0.0.1";
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/;

function ledger(query, checkout, sale) {
  // No unchecked input is inserted into the test owner's psql session.
  for (const id of [checkout, sale.orderId, sale.receiptId]) assert.match(id, uuid);
  const counts = query(`SELECT
    (SELECT count(*) FROM orders WHERE checkout_id='${checkout}'),
    (SELECT count(*) FROM payments WHERE checkout_id='${checkout}'),
    (SELECT count(*) FROM payment_allocations WHERE order_id='${sale.orderId}'),
    (SELECT count(*) FROM receipts WHERE order_id='${sale.orderId}'),
    (SELECT count(*) FROM outbox_events WHERE order_id='${sale.orderId}'),
    (SELECT count(*) FROM checkout_requests WHERE checkout_id='${checkout}'),
    (SELECT count(*) FROM orders o JOIN payments p USING (checkout_id, sale_id)
      JOIN receipts r ON r.payment_id=p.id AND r.order_id=o.id
      WHERE o.checkout_id='${checkout}' AND o.id='${sale.orderId}' AND r.id='${sale.receiptId}'
        AND o.total_sen=1500 AND r.total_sen=1500 AND p.status='settled'
        AND p.total_sen=1500 AND p.tendered_sen=2000 AND p.change_sen=500)`);
  assert.equal(counts, "1|1|1|1|1|1|1");
  return counts;
}

function handler(site, { apiPort, query }) {
  const committed = new Map();
  const submitted = new Set();
  return async (request, response) => {
    const { method, url, headers } = request;
    const submit = method === "POST" && url === "/api/v1/sales";
    const identity = method === "GET" && ["/api/v1/auth/identity", "/api/v1/cash/shift/shift-synthetic-001"].includes(url);
    const lookup = method === "GET" && url.startsWith("/api/v1/checkouts/")
      && uuid.test(url.slice("/api/v1/checkouts/".length));
    const intent = (method === "POST" && url === "/api/v1/cash/intents") ||
      (method === "GET" && url.startsWith("/api/v1/cash/intents/") && uuid.test(url.split("/").at(-1)));
    if (!(submit || intent || identity || lookup)) return response.writeHead(404).end();
    let body = "";
    for await (const chunk of request) {
      body += chunk;
      if (body.length > 4096) return response.writeHead(413).end();
    }
    if (submit) {
      const { checkoutId } = JSON.parse(body);
      assert.match(checkoutId, uuid);
      // Count every attempted sale POST, not only successful 201 responses.
      assert.ok(!submitted.has(checkoutId), "Duplicate POST attempt");
      submitted.add(checkoutId);
    }
    const upstream = await fetch(`http://${host}:${apiPort}${url}`, {
      method, redirect: "error", signal: AbortSignal.timeout(10_000),
      headers: {
        authorization: headers.authorization ?? "",
        ...((submit || intent) && { "content-type": "application/json", "idempotency-key": headers["idempotency-key"] ?? "" }),
      },
      body: method === "POST" ? body : undefined,
    });
    const result = await upstream.text();
    if (submit && upstream.status === 201) {
      const { checkoutId } = JSON.parse(body);
      const sale = JSON.parse(result);
      const counts = ledger(query, checkoutId, sale);
      assert.ok(!committed.has(checkoutId), "Duplicate settlement response");
      committed.set(checkoutId, sale);
      console.log("TK-004 committed, dropping response", site, checkoutId, sale.receiptId, counts);
      return response.destroy();
    }
    if (lookup && upstream.status === 200) {
      const checkoutId = url.split("/").at(-1);
      const sale = JSON.parse(result);
      assert.deepEqual(sale, committed.get(checkoutId), "Expected original response");
      console.log("TK-004 recovered by GET", site, checkoutId, sale.receiptId, ledger(query, checkoutId, sale));
    }
    if (!upstream.ok) console.log("TK-004", site, method, upstream.status);
    response.writeHead(upstream.status, { "content-type": "application/json", "cache-control": "no-store" }).end(result);
  };
}

export async function serveResponseLoss(sites) {
  const servers = [];
  let failed = false;
  async function close() {
    for (const server of servers) {
      const closed = new Promise(resolve => server.close(resolve));
      server.closeAllConnections();
      await closed;
    }
    assert.ok(!failed, "Check TK-004 fixture failures");
  }
  try {
    for (const [site, port] of [["a", 3181], ["b", 3182]]) {
      const proxy = handler(site, sites[site]);
      const server = createServer((request, response) => proxy(request, response).catch(error => {
        failed = true;
        console.error("TK-004 fixture failed", site, error.name, error.code);
        response.destroy();
      }));
      servers.push(server);
      server.listen(port, host);
      await once(server, "listening");
      console.log("TK-004 response loss enabled", site, host, port);
    }
    return close;
  } catch (error) {
    await close();
    throw error;
  }
}
