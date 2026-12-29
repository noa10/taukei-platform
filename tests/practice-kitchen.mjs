// Integration probe for the TLS-only synthetic kitchen profile. It runs only
// against the disposable cluster and credentials created by tests/enroll.sh.
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"
import { request as httpsRequest } from "node:https"
import { join } from "node:path"

const [dir, port, orderId] = process.argv.slice(2)
assert.ok(dir && /^\d+$/.test(port) && /^[0-9a-f-]{36}$/.test(orderId))

const read = name => readFileSync(join(dir, name), "utf8").trim()
const authorization = name => read(name).replace(/^Authorization:\s*/i, "")
const sql = statement => execFileSync("psql", [
  "-X", "-v", "ON_ERROR_STOP=1", "-At", "-c", statement,
], { encoding: "utf8" }).trim()

function request(path, {
  method = "GET", host = "pos.example.org", cert = "till", auth, body,
} = {}) {
  return new Promise((resolve, reject) => {
    const headers = { Host: host }
    if (auth) headers.Authorization = auth
    if (body !== undefined) headers["Content-Type"] = "application/json"
    const req = httpsRequest({
      hostname: "127.0.0.1",
      port: Number(port),
      servername: "pos.example.org",
      path: "/api/v1" + path,
      method,
      headers,
      ca: read("ca.crt"),
      cert: read(cert + ".crt"),
      key: read(cert + ".key"),
      rejectUnauthorized: true,
    }, response => {
      const chunks = []
      response.on("data", chunk => chunks.push(chunk))
      response.on("end", () => {
        const text = Buffer.concat(chunks).toString("utf8")
        let json
        try { json = text ? JSON.parse(text) : undefined } catch {}
        resolve({ status: response.statusCode, headers: response.headers, text, json })
      })
      response.on("error", reject)
    })
    req.setTimeout(7000, () => req.destroy(new Error(`timeout: ${method} ${path}`)))
    req.on("error", reject)
    if (body !== undefined) req.write(JSON.stringify(body))
    req.end()
  })
}

function subscribe(auth) {
  const frames = []
  let buffer = ""
  let waiter
  let ended = false
  let failure

  const settle = () => {
    if (!waiter) return
    if (frames.length) {
      const current = waiter
      waiter = undefined
      clearTimeout(current.timer)
      current.resolve(frames.shift())
    } else if (failure) {
      const current = waiter
      waiter = undefined
      clearTimeout(current.timer)
      current.reject(failure)
    } else if (ended) {
      const current = waiter
      waiter = undefined
      clearTimeout(current.timer)
      current.resolve(null)
    }
  }
  const parse = () => {
    for (;;) {
      const boundary = buffer.indexOf("\n\n")
      if (boundary < 0) return
      const frame = buffer.slice(0, boundary)
      buffer = buffer.slice(boundary + 2)
      if (frame.startsWith(":")) continue
      const event = /^event: (.*)$/m.exec(frame)?.[1]
      const data = /^data: (.*)$/m.exec(frame)?.[1]
      if (event && data) frames.push({ event, data: JSON.parse(data) })
    }
  }

  const req = httpsRequest({
    hostname: "127.0.0.1",
    port: Number(port),
    servername: "pos.example.org",
    path: "/api/v1/kitchen/stream",
    headers: { Host: "pos.example.org", Authorization: auth, Accept: "text/event-stream" },
    ca: read("ca.crt"),
    cert: read("till.crt"),
    key: read("till.key"),
    rejectUnauthorized: true,
  }, response => {
    if (response.statusCode !== 200) {
      failure = new Error(`kitchen stream returned ${response.statusCode}`)
      response.resume()
      settle()
      return
    }
    assert.match(response.headers["content-type"], /text\/event-stream/)
    response.on("data", chunk => {
      buffer += chunk.toString("utf8")
      parse()
      settle()
    })
    response.on("end", () => {
      ended = true
      settle()
    })
    response.on("error", error => {
      failure = error
      settle()
    })
  })
  req.on("error", error => {
    failure = error
    settle()
  })
  req.end()

  return {
    next(milliseconds = 7000) {
      if (frames.length) return Promise.resolve(frames.shift())
      if (failure) return Promise.reject(failure)
      if (ended) return Promise.resolve(null)
      assert.equal(waiter, undefined, "stream reads must be sequential")
      return new Promise((resolve, reject) => {
        waiter = {
          resolve,
          reject,
          timer: setTimeout(() => {
            failure = new Error("timed out waiting for kitchen stream frame")
            settle()
          }, milliseconds),
        }
      })
    },
    async nextEvent(type, milliseconds) {
      for (;;) {
        const frame = await this.next(milliseconds)
        assert.ok(frame, `kitchen stream ended before ${type}`)
        if (frame.event === "heartbeat") continue
        assert.equal(frame.event, type)
        return frame.data
      }
    },
    close() { req.destroy() },
  }
}

const clerk = authorization("cashier")
const owner = authorization("reviewer")
const ticketSql = orderId => `SELECT stage||'|'||revision FROM kitchen_tickets
  WHERE order_id='${orderId}'`

// Publish the queued sales created by the preceding concurrency cases before
// opening the stream. This keeps the stream assertion limited to our advance.
sql(`SELECT worker_complete_event(id,'test') FROM worker_claim_events('central','test',100)`)
assert.equal(sql("SELECT count(*) FROM outbox_events WHERE status IN ('pending','publishing')"), "0")
assert.equal(sql(ticketSql(orderId)), "queued|1")

const health = await request("/health/ready", { auth: clerk })
assert.equal(health.status, 200)
assert.equal((await request("/kitchen/tickets", {
  host: "wrong.example.org", auth: clerk,
})).status, 421)
assert.equal((await request("/kitchen/tickets", { cert: "other", auth: clerk })).status, 403)
const ownerDenied = await request("/kitchen/tickets", { auth: owner })
assert.equal(ownerDenied.status, 403)
assert.equal(ownerDenied.json.code, "ROLE_FORBIDDEN")
assert.equal((await request("/catalog/quote", { auth: clerk })).status, 404)

const snapshot = await request("/kitchen/tickets", { auth: clerk })
assert.equal(snapshot.status, 200)
assert.equal(snapshot.json.installationId, "central")
assert.equal(snapshot.json.outletId, "outlet-central")
assert.ok(snapshot.json.tickets.some(ticket => ticket.orderId === orderId &&
  ticket.stage === "queued" && ticket.revision === 1))
for (const ticket of snapshot.json.tickets) {
  for (const privateField of ["saleId", "checkoutId", "totalSen"]) {
    assert.equal(privateField in ticket, false)
  }
}

const login = await request("/auth/session", { method: "POST", auth: clerk })
assert.equal(login.status, 201)
assert.match(login.headers["set-cookie"]?.[0] ?? "", /;\s*Secure\b/i)
assert.match(login.headers["set-cookie"]?.[0] ?? "", /;\s*HttpOnly\b/i)
assert.match(login.headers["set-cookie"]?.[0] ?? "", /;\s*SameSite=Strict\b/i)

const stream = subscribe(clerk)
let grantRemoved = false
try {
  assert.deepEqual(await stream.nextEvent("ready"), {
    installationId: "central", outletId: "outlet-central",
  })
  const advanced = await request(`/kitchen/tickets/${orderId}/advance`, {
    method: "POST", auth: clerk, body: { revision: 1 },
  })
  assert.equal(advanced.status, 202)
  assert.match(advanced.json.eventId, /^[0-9a-f-]{36}$/)
  assert.equal(sql("SELECT count(*) FROM outbox_events WHERE status='pending'"), "1")
  assert.equal(sql("SELECT id FROM worker_claim_events('central','test',1)"), advanced.json.eventId)
  assert.equal(sql(`SELECT worker_complete_event('${advanced.json.eventId}','test')`), "t")
  const projected = await stream.nextEvent("order.updated")
  assert.equal(projected.eventId, advanced.json.eventId)
  assert.equal(projected.orderId, orderId)
  assert.equal(projected.revision, 2)
  assert.equal(projected.stage, "preparing")
  const stale = await request(`/kitchen/tickets/${orderId}/advance`, {
    method: "POST", auth: clerk, body: { revision: 1 },
  })
  assert.equal(stale.status, 409)
  assert.equal(stale.json.code, "TICKET_REVISION_CONFLICT")

  grantRemoved = sql(`WITH removed AS (
      DELETE FROM kitchen_access
      WHERE installation_id='central' AND staff_id='clerk' RETURNING staff_id
    ) SELECT count(*) FROM removed`) === "1"
  assert.equal(grantRemoved, true)
  sql("NOTIFY taukei_order_updated")
  assert.deepEqual(await stream.nextEvent("access-ended", 6000), {})
  assert.equal(await stream.next(), null)
} finally {
  stream.close()
  if (grantRemoved) {
    sql(`INSERT INTO kitchen_access
      VALUES ('central','merchant-central','outlet-central','clerk')
      ON CONFLICT DO NOTHING`)
  }
}

assert.equal((await request("/kitchen/tickets", { auth: clerk })).status, 200)
assert.equal(sql(ticketSql(orderId)), "preparing|2")
console.log("Synthetic TLS kitchen profile, projection, stale advance and grant revocation passed")
