// Called only by the disposable native harness. Never run this owner-level
// rollback and crash simulation against an existing installation.
import { execFileSync } from "node:child_process"
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import assert from "node:assert/strict"
import { randomUUID } from "node:crypto"
import { setTimeout as delay } from "node:timers/promises"
import { token } from "../../scripts/token.mjs"
import { makeSaleBody } from "../../scripts/auth-checks.mjs"
import { KitchenBoard } from "../../apps/web/src/kitchen-board.ts"

const bearer = value => ({ authorization: "Bearer " + value })
const cook = site => bearer(token(site.jwt, site.site, "staff-kitchen-a",site.sessionVersion))
const call = (site, path, headers = cook(site), options = {}) =>
  fetch(`http://127.0.0.1:${site.apiPort}/api/v1${path}`, {
    headers, signal: AbortSignal.timeout(8000), ...options,
  })

async function snapshot(site) {
  const result = await call(site, "/kitchen/tickets")
  assert.equal(result.status, 200)
  const data = await result.json()
  assert.equal(data.installationId, site.site)
  assert.equal(data.outletId, "outlet-synthetic")
  return data.tickets
}

async function subscribe(site, headers = cook(site)) {
  const controller = new AbortController()
  const res = await call(site, "/kitchen/stream", headers, {
    signal: AbortSignal.any([controller.signal, AbortSignal.timeout(30000)]),
  })
  assert.equal(res.status, 200)
  assert.match(res.headers.get("content-type"), /text\/event-stream/)
  const reader = res.body.pipeThrough(new TextDecoderStream()).getReader()
  let buffer = ""
  async function next() {
    for (;;) {
      const boundary = buffer.indexOf("\n\n")
      if (boundary >= 0) {
        const frame = buffer.slice(0, boundary)
        buffer = buffer.slice(boundary + 2)
        if (frame.startsWith(":")) continue
        const data = JSON.parse(/^data: (.*)$/m.exec(frame)[1])
        const event = /^event: (.*)$/m.exec(frame)[1]
        if (event === "heartbeat") {
          assert.deepEqual(data, { installationId: site.site, outletId: "outlet-synthetic" })
          continue
        }
        if (event === "order.updated") assert.equal(/^id: (.*)$/m.exec(frame)[1], data.eventId)
        return { event, data }
      }
      const chunk = await reader.read()
      if (chunk.done) return null
      buffer += chunk.value
    }
  }
  assert.deepEqual(await next(), { event:"ready", data:{ installationId:site.site, outletId:"outlet-synthetic" } })
  return { next, close: () => controller.abort() }
}

async function update(stream, orderId, revision) {
  const frame = await stream.next()
  assert.equal(frame.event, "order.updated")
  assert.equal(frame.data.orderId, orderId)
  assert.equal(frame.data.revision, revision)
  return frame.data
}

async function eventually(check) {
  for (let tries = 0; tries < 80; tries++) {
    if (await check()) return
    await delay(100)
  }
  assert.fail("Timed out waiting for published revision")
}

const ledger = site => site.query(`SELECT
  (SELECT count(*) FROM payments),
  (SELECT count(*) FROM receipts),
  (SELECT count(*) FROM payment_allocations),
  (SELECT sum(total_sen) FROM payments),
  (SELECT count(*) FROM outbox_events WHERE topic LIKE 'print%')`)

export async function kitchenReadiness(site) {
  const beforeUnhealthy = await snapshot(site)
  const unhealthy = await subscribe(site)
  site.query("ALTER TABLE orders DISABLE TRIGGER route_ticket")
  try {
    assert.equal(await unhealthy.next(), null)
    assert.equal((await call(site, "/kitchen/tickets")).status, 503)
  } finally {
    site.query("ALTER TABLE orders ENABLE TRIGGER route_ticket")
    unhealthy.close()
  }
  assert.equal((await call(site, "/kitchen/tickets")).status, 200)
  assert.deepEqual(await snapshot(site), beforeUnhealthy)
  console.log(site.site, "kitchen readiness interruption and snapshot recovery passed")
}

async function checkSite(site, other) {
  const sql = site.query
  const cookAuth = cook(site)
  if (site.sessionVersion === 2) {
    const cwd = mkdtempSync(join(tmpdir(), "taukei-token-"))
    try {
      mkdirSync(join(cwd, ".runtime"))
      writeFileSync(join(cwd, ".runtime", site.site + ".env"), "JWT_KEY=" + site.jwt, {mode:0o600})
      const script = fileURLToPath(new URL("../../scripts/site.mjs", import.meta.url))
      const issued = execFileSync(process.execPath,[script,site.site,"kitchen-token"],{cwd,encoding:"utf8"}).trim()
      assert.equal((await call(site,"/kitchen/tickets",bearer(issued))).status,200)
      console.log(site.site,"kitchen-token accepted")
    } finally { rmSync(cwd,{recursive:true,force:true}) }
  }
  const foreign = await snapshot(other)
  const advance = (order, revision, auth = cookAuth) =>
    call(site, "/kitchen/tickets/" + order + "/advance", { ...auth, "content-type":"application/json" },
      { method:"POST", body:JSON.stringify({revision}) })
  for (const route of ["/kitchen/stream", "/kitchen/tickets"]) {
    for (const [headers, status] of [[{},401], [cook(other),401], [bearer(site.token),403],
      [{...cookAuth,"x-outlet-id":"outlet-auth-other"},400]]) {
      const response = await call(site, route, headers)
      assert.equal(response.status, status)
      assert.doesNotMatch(response.headers.get("content-type"), /event-stream/)
    }
    assert.equal((await call(site, route + "?installationId=" + other.site)).status, 400)
  }
  assert.equal((await advance(foreign[0].orderId,1)).status,404)
  assert.equal(sql("SELECT has_table_privilege('taukei_app','kitchen_tickets','SELECT,INSERT,UPDATE,DELETE')"),"f")
  assert.equal(sql("SELECT has_table_privilege('taukei_app','kitchen_access','SELECT,INSERT,UPDATE,DELETE')"),"f")
  const initial = await snapshot(site)
  assert.ok(initial.length >= 3)
  for (const ticket of initial) {
    assert.ok(!foreign.some(f => f.orderId === ticket.orderId))
    assert.ok(!("saleId" in ticket || "checkoutId" in ticket || "totalSen" in ticket))
  }

  const stream = await subscribe(site)
  const second = await subscribe(site)
  const checkout = randomUUID()
  const payment = makeSaleBody(checkout, "shift-synthetic-001")
  const key = randomUUID()
  const sell = () => call(site, "/sales", {
    ...bearer(site.token), "content-type":"application/json", "idempotency-key": key,
  }, { method:"POST", body: JSON.stringify(payment) })
  try {
    const before = ledger(site)
    // Even a completed worker notification inside a rolled-back transaction
    // cannot make a ticket appear. The next frame must be the real sale.
    sql(`BEGIN;
      SELECT api_create_sale_scoped('${site.site}','127.0.0.1:${site.apiPort}','staff-cashier-a',${site.sessionVersion},NULL,
        '${checkout}', 'shift-synthetic-001','${key}',repeat('d',64),
        '${JSON.stringify(payment.items)}','cash',2000,now());
      UPDATE outbox_events SET status='publishing',claimed_by='rollback'
        WHERE payload->>'checkoutId'='${checkout}';
      SELECT worker_complete_event(id,'rollback') FROM outbox_events WHERE payload->>'checkoutId'='${checkout}';
      ROLLBACK;`)
    assert.equal(ledger(site), before)
    assert.deepEqual(await snapshot(site),initial)
    const response = await sell()
    assert.equal(response.status,201)
    const sale = await response.json()
    const id = sale.orderId
    assert.match(id,/^[0-9a-f-]{36}$/)
    const queued = await update(stream, id, 1)
    assert.deepEqual(await update(second, id, 1),queued)
    assert.equal(queued.stage,"queued")
    assert.deepEqual(queued.items,[{name:"Nasi Lemak Ayam",quantity:1,modifiers:["Extra Ayam"]}])
    assert.equal(sql(`SELECT id, job_id, status FROM outbox_events WHERE order_id='${id}'`),
      `${queued.eventId}|order.updated:${id}:1|published`)
    assert.equal(sql(`SELECT count(*) FROM payments p JOIN receipts r ON p.id=r.payment_id
      WHERE r.order_id='${id}' AND p.total_sen=1500`),"1")
    const held = ledger(site)
    assert.deepEqual(await (await sell()).json(), sale)
    const board = new KitchenBoard()
    board.apply(queued)
    stream.close()
    // Simulate interrupted acknowledgement. The worker must recover the
    // original job and the projection must accept its exact redelivery.
    sql(`UPDATE outbox_events SET status='publishing',claimed_by='dead-worker',
        claimed_at=now()-interval '6 minutes' WHERE id='${queued.eventId}'`)
    await eventually(() => sql(`SELECT attempts>=2 AND status='published'
      FROM outbox_events WHERE id='${queued.eventId}'`) === "t")
    const changes = await Promise.all([advance(id,1), advance(id,1)])
    assert.deepEqual(changes.map(r=>r.status).sort(),[202,409])
    const preparing = await update(second,id,2)
    assert.equal(preparing.stage,"preparing")
    const accepted = await changes.find(r=>r.status===202).json()
    assert.equal(preparing.eventId,accepted.eventId)
    assert.equal((await advance(id,1)).status,409)
    // Duplicate and stale traffic, then an authoritative REST refresh after
    // disconnect. No notification is entitled to change the stored items.
    for (let n=0; n<10; n++) board.apply(queued)
    sql(`UPDATE outbox_events SET status='published' WHERE id='${queued.eventId}';
      SELECT pg_notify('taukei_order_updated','{"type":"order.updated","orderId":"forged"}')`)
    const reconnect = await subscribe(site)
    try {
      const delayed = await snapshot(site)
      board.merge(delayed)
      assert.deepEqual(board.list().filter(t=>t.orderId===id),[preparing])
      assert.equal((await advance(id,2)).status,202)
      const ready = await update(reconnect,id,3)
      assert.equal(ready.stage,"ready")
      assert.deepEqual(await update(second,id,3), ready)
      board.apply(ready)
      board.merge(delayed)
      board.apply(queued)
      assert.deepEqual(board.list().filter(t=>t.orderId===id),[ready])
      assert.deepEqual((await snapshot(site)).filter(t=>t.orderId===id),[ready])
      assert.equal((await advance(id,3)).status,409)
      // A conflicting body at a published revision must roll back.
      sql(`DO $$ BEGIN
        BEGIN
          UPDATE outbox_events SET status='published', payload=payload||'{"stage":"queued"}'
            WHERE id='${ready.eventId}';
          RAISE EXCEPTION 'conflict was accepted' USING ERRCODE='XX000';
        EXCEPTION WHEN SQLSTATE 'P0001' THEN
          IF SQLERRM <> 'TICKET_REVISION_CONFLICT' THEN RAISE; END IF;
        END;
      END $$`)
      assert.deepEqual((await snapshot(site)).filter(t=>t.orderId===id), [ready])
    } finally { reconnect.close() }

    const login = await call(site, "/auth/session", cookAuth, {method:"POST"})
    assert.equal(login.status,201)
    const csrf = (await login.json()).csrfToken
    const cookie = { cookie: login.headers.get("set-cookie").split(";")[0] }
    const idle = await subscribe(site, cookie)
    const revokedAt = Date.now()
    try {
      assert.equal((await advance(id,2,cookie)).status,403)
      assert.equal((await call(site,"/auth/session",{...cookie,"x-csrf-token":csrf},{method:"DELETE"})).status,204)
      assert.equal((await idle.next()).event,"access-ended")
      assert.equal(await idle.next(),null)
      assert.equal((await call(site,"/kitchen/stream",cookie)).status,401)
    } finally { idle.close() }
    const closeMs = Date.now()-revokedAt
    assert.ok(closeMs<5000)
    // The pre-upgrade API lacks this guard. Exercise it after runtime cutover.
    if (!site.upgradeRuntime) await kitchenReadiness(site)
    const afterUnhealthy = await subscribe(site)
    sql("UPDATE staff SET session_version=session_version+1 WHERE id='staff-kitchen-a'")
    try {
      assert.equal((await afterUnhealthy.next()).event,"access-ended")
      assert.equal(await afterUnhealthy.next(),null)
      assert.equal((await call(site,"/kitchen/tickets",cook(site))).status,401)
    } finally {
      site.sessionVersion++
      afterUnhealthy.close()
    }
    assert.equal(ledger(site),held)
    assert.deepEqual(await snapshot(other),foreign)
    console.log("TK-011 verified", JSON.stringify({site:site.site,orderId:id,eventId:queued.eventId,
      jobId:`order.updated:${id}:1`,revisions:[1,2,3],idleRevokedAt:new Date(revokedAt),closeMs,
      ledgerBeforeReplay:held,ledgerAfterReplay:ledger(site),visibleCopies:board.list().filter(t=>t.orderId===id).length}))
  } finally {
    stream.close()
    second.close()
  }
}

export async function kitchenChecks(sites) {
  await checkSite(sites.a,sites.b)
  await checkSite(sites.b,sites.a)
}
