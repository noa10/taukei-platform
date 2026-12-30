// Integration probe for the TLS-only synthetic kitchen profile. It runs only
// against the disposable cluster and credentials created by tests/enroll.sh.
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { randomUUID } from "node:crypto"
import { existsSync, readFileSync, realpathSync } from "node:fs"
import { createServer as createHttpsServer, request as httpsRequest } from "node:https"
import { connect as connectTcp } from "node:net"
import { userInfo } from "node:os"
import { join } from "node:path"
import { cleanupResources } from "../scripts/cleanup-resources.mjs"
import { createKitchenEventStreamParser } from "../scripts/kitchen-stream-parser.mjs"
import { startBoundedProcess } from "../scripts/worker-lifecycle.mjs"

const [dir, port, orderId] = process.argv.slice(2)
assert.ok(dir && /^\d+$/.test(port) && /^[0-9a-f-]{36}$/.test(orderId))

const read = name => readFileSync(join(dir, name), "utf8").trim()
const authorization = name => read(name).replace(/^Authorization:\s*/i, "")
const databaseEnvironment = { ...process.env }
for (const inherited of [
  "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGOPTIONS", "PGTARGETSESSIONATTRS",
]) {
  delete databaseEnvironment[inherited]
}
databaseEnvironment.PGHOST = dir
databaseEnvironment.PGPORT = "5432"
databaseEnvironment.PGDATABASE = "postgres"
databaseEnvironment.PGUSER = userInfo().username
databaseEnvironment.PGCONNECT_TIMEOUT = "3"
databaseEnvironment.PGOPTIONS = [
  "-c statement_timeout=3000",
  "-c lock_timeout=1000",
  "-c idle_in_transaction_session_timeout=5000",
].join(" ")
const verifiedDatabaseUrl = `postgresql://taukei_app@localhost:5432/postgres?host=${encodeURIComponent(dir)}`
const sql = statement => execFileSync("psql", [
  "-X", "-v", "ON_ERROR_STOP=1", "-At", "-c", statement,
], {
  encoding: "utf8",
  env: databaseEnvironment,
  timeout: 5000,
  killSignal: "SIGKILL",
}).trim()
assert.equal(
  realpathSync(sql("SHOW data_directory")),
  realpathSync(join(dir, "db")),
  "kitchen integration SQL must use the disposable cluster",
)
const practiceStateSql = readFileSync(new URL("./practice-state.sql", import.meta.url), "utf8")
const completeState = () => sql(practiceStateSql)
const repositoryRoot = new URL("..", import.meta.url)

async function waitFor(check, milliseconds, label) {
  const deadline = Date.now() + milliseconds
  while (Date.now() < deadline) {
    if (check()) return
    await new Promise(resolve => setTimeout(resolve, 25))
  }
  throw new Error(`timed out waiting for ${label}`)
}

function startWorker(heartbeat) {
  const environment = {
    ...process.env,
    DATABASE_URL: verifiedDatabaseUrl,
    INSTALLATION_ID: "central",
    PGPORT: "5432",
    NODE_ENV: "test",
    TAUKEI_STAFF_CATALOG: "enabled",
    TAUKEI_CASH_LAB: "synthetic",
    WORKER_ID: "practice-kitchen-test",
    WORKER_HEARTBEAT: heartbeat,
    WORKER_POLL_MS: "50",
  }
  delete environment.TAUKEI_PRACTICE_KITCHEN
  for (const inherited of [
    "PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGOPTIONS", "PGTARGETSESSIONATTRS",
  ]) {
    delete environment[inherited]
  }
  return startBoundedProcess({
    command: process.execPath,
    args: ["apps/api/dist/worker.js"],
    cwd: repositoryRoot,
    env: environment,
    label: "outbox worker",
  })
}

function request(path, {
  method = "GET", host = "pos.example.org", cert = "till", auth, cookie, csrf, body,
} = {}) {
  return new Promise((resolve, reject) => {
    const headers = { Host: host }
    if (auth) headers.Authorization = auth
    if (cookie) headers.Cookie = cookie
    if (csrf) headers["X-CSRF-Token"] = csrf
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

function subscribe({ auth, cookie, endpointPort = port } = {}) {
  const frames = []
  const parser = createKitchenEventStreamParser()
  let waiter
  let ended = false
  let failure

  const settle = () => {
    if (!waiter) return
    if (failure) {
      const current = waiter
      waiter = undefined
      clearTimeout(current.timer)
      current.reject(failure)
    } else if (frames.length) {
      const current = waiter
      waiter = undefined
      clearTimeout(current.timer)
      current.resolve(frames.shift())
    } else if (ended) {
      const current = waiter
      waiter = undefined
      clearTimeout(current.timer)
      current.resolve(null)
    }
  }
  const fail = error => {
    if (failure) return
    failure = error
    frames.length = 0
    parser.reset()
    settle()
  }

  const req = httpsRequest({
    hostname: "127.0.0.1",
    port: Number(endpointPort),
    servername: "pos.example.org",
    path: "/api/v1/kitchen/stream",
    headers: {
      Host: "pos.example.org",
      Accept: "text/event-stream",
      ...(auth ? { Authorization: auth } : {}),
      ...(cookie ? { Cookie: cookie } : {}),
    },
    ca: read("ca.crt"),
    cert: read("till.crt"),
    key: read("till.key"),
    rejectUnauthorized: true,
  }, response => {
    response.on("error", fail)
    try {
      assert.equal(response.statusCode, 200, "kitchen stream must be accepted")
      assert.match(response.headers["content-type"], /text\/event-stream/,
        "kitchen stream must be accepted")
    } catch (error) {
      fail(error)
      response.resume()
      return
    }
    response.setEncoding("utf8")
    response.on("data", chunk => {
      if (failure) return
      try {
        frames.push(...parser.push(chunk))
      } catch (error) {
        fail(error)
        response.resume()
        return
      }
      settle()
    })
    response.on("end", () => {
      try {
        parser.finish()
      } catch (error) {
        fail(error)
        return
      }
      ended = true
      settle()
    })
  })
  req.on("error", fail)
  req.end()

  return {
    next(milliseconds = 7000) {
      if (failure) return Promise.reject(failure)
      if (frames.length) return Promise.resolve(frames.shift())
      if (ended) return Promise.resolve(null)
      assert.equal(waiter, undefined, "stream reads must be sequential")
      return new Promise((resolve, reject) => {
        waiter = {
          resolve,
          reject,
          timer: setTimeout(() => {
            fail(new Error("timed out waiting for kitchen stream frame"))
          }, milliseconds),
        }
      })
    },
    async nextEvent(type, milliseconds = 7000, expectedId) {
      const deadline = Date.now() + milliseconds
      for (;;) {
        const remaining = deadline - Date.now()
        if (remaining <= 0) throw new Error(`timed out waiting for ${type} before the absolute deadline`)
        const frame = await this.next(remaining)
        assert.ok(frame, `kitchen stream ended before ${type}`)
        if (frame.event === "heartbeat") {
          assert.deepEqual(frame.data, {
            installationId: "central", outletId: "outlet-central",
          })
          if (type === "heartbeat") return frame.data
          continue
        }
        assert.equal(frame.event, type)
        if (type === "order.updated") assert.equal(frame.id, frame.data.eventId)
        if (expectedId !== undefined) assert.equal(frame.id, expectedId)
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

function readKitchenGrant(sql) {
  const encoded = sql(`SELECT jsonb_build_object(
    'installation_id',installation_id,'merchant_id',merchant_id,
    'outlet_id',outlet_id,'staff_id',staff_id
  ) FROM kitchen_access WHERE installation_id='central' AND staff_id='clerk'`)
  assert.notEqual(encoded, "", "the probe must begin with its exact synthetic kitchen grant")
  return JSON.parse(encoded)
}

function createKitchenGrantLease(sql, { loseDeleteResponse = false } = {}) {
  let originalGrant
  let restorationRequired = false
  const literal = value => `'${value.replaceAll("'", "''")}'`
  return {
    revoke() {
      originalGrant = readKitchenGrant(sql)
      // Establish the restoration obligation before asking PostgreSQL to delete.
      // A client timeout or lost reply cannot tell us whether that DELETE committed.
      restorationRequired = true
      const removed = sql(`WITH removed AS (
          DELETE FROM kitchen_access
          WHERE installation_id='central' AND staff_id='clerk' RETURNING staff_id
        ) SELECT count(*) FROM removed`)
      if (loseDeleteResponse) {
        throw new Error("simulated lost response after committed kitchen grant deletion")
      }
      assert.equal(removed, "1", "the probe must revoke exactly one synthetic kitchen grant")
    },
    restore() {
      if (!restorationRequired) return
      const values = ["installation_id", "merchant_id", "outlet_id", "staff_id"]
        .map(field => literal(originalGrant[field]))
      sql(`INSERT INTO kitchen_access (installation_id,merchant_id,outlet_id,staff_id)
        VALUES (${values.join(",")})
        ON CONFLICT (installation_id,staff_id) DO UPDATE SET
          merchant_id=EXCLUDED.merchant_id,outlet_id=EXCLUDED.outlet_id`)
      const restored = readKitchenGrant(sql)
      assert.deepEqual(restored, originalGrant,
        "cleanup must restore the exact original synthetic kitchen grant")
      restorationRequired = false
    },
    isRestorationRequired() { return restorationRequired },
  }
}

async function withTestKitchenStream({
  payload, fragments, fragmentDelayMs = 50, held = false, contentType = "text/event-stream",
  stalledHandshake = false,
}, check) {
  const parts = fragments ?? [payload]
  assert.ok(parts.length > 0 && parts.every(part => typeof part === "string"))
  const sockets = new Set()
  const responseTimers = new Set()
  const server = createHttpsServer({
    key: readFileSync(join(dir, "server.key")),
    cert: readFileSync(join(dir, "server.crt")),
  }, (_req, response) => {
    response.writeHead(200, { "Content-Type": contentType })
    if (held) {
      response.write(parts[0])
      return
    }
    const finish = () => response.end(parts.at(-1))
    if (parts.length === 1) finish()
    else {
      response.write(parts.slice(0, -1).join(""))
      const timer = setTimeout(() => {
        responseTimers.delete(timer)
        if (!response.destroyed) finish()
      }, fragmentDelayMs)
      responseTimers.add(timer)
    }
  })
  server.on("connection", socket => {
    sockets.add(socket)
    socket.once("close", () => sockets.delete(socket))
  })
  const startupDeadlineMs = 1000
  async function boundedStartup() {
    let timer
    try {
      await Promise.race([
        new Promise((resolve, reject) => {
          const onError = error => {
            server.off("listening", onListening)
            reject(error)
          }
          const onListening = () => {
            server.off("error", onError)
            resolve()
          }
          server.once("error", onError)
          server.once("listening", onListening)
          server.listen(0, "127.0.0.1")
        }),
        new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error("timed out starting test kitchen server")),
            startupDeadlineMs)
        }),
      ])
    } finally {
      clearTimeout(timer)
    }
  }
  async function boundedShutdown() {
    let timer
    try {
      await Promise.race([
        new Promise((resolve, reject) => {
          server.close(error => error ? reject(error) : resolve())
        }),
        new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error("timed out closing test kitchen server")),
            startupDeadlineMs)
        }),
      ])
    } finally {
      clearTimeout(timer)
    }
  }
  let testStream
  let checkError
  try {
    await boundedStartup()
    if (stalledHandshake) {
      const stalled = connectTcp({ host: "127.0.0.1", port: server.address().port })
      stalled.on("error", () => {})
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error("stalled TLS handshake did not connect")),
          startupDeadlineMs)
        stalled.once("connect", () => { clearTimeout(timer); resolve() })
      })
      await waitFor(() => sockets.size > 0, startupDeadlineMs, "stalled handshake acceptance")
    }
    testStream = subscribe({
      cookie: "taukei_session_synthetic=stream-regression",
      endpointPort: server.address().port,
    })
    await check(testStream)
  } catch (error) {
    checkError = error
  }
  await cleanupResources([
    () => { testStream?.close() },
    () => { for (const timer of responseTimers) clearTimeout(timer) },
    () => { for (const socket of sockets) socket.destroy() },
    () => server.listening ? boundedShutdown() : undefined,
  ], checkError)
}

function workerPublished(worker, { eventId, orderId, revision }) {
  return worker.output().split("\n").some(line => {
    try {
      const entry = JSON.parse(line)
      return entry.event === "order.updated" &&
        entry.installationId === "central" &&
        entry.jobId === `order.updated:${orderId}:${revision}` &&
        entry.payload?.eventId === eventId &&
        entry.payload?.orderId === orderId &&
        entry.payload?.revision === revision
    } catch {
      return false
    }
  })
}

const queuedEventId = sql(`SELECT id FROM outbox_events
  WHERE order_id='${orderId}' AND revision=1 AND status='pending'`)
assert.match(queuedEventId, /^[0-9a-f-]{36}$/)
const pendingBeforeWorker = JSON.parse(sql(`SELECT coalesce(jsonb_agg(id ORDER BY id),'[]'::jsonb)
  FROM outbox_events WHERE status IN ('pending','publishing')`))
assert.ok(pendingBeforeWorker.includes(queuedEventId), "the real worker must publish the selected queued event")
const pendingBeforeWorkerSql = pendingBeforeWorker.map(id => `'${id}'`).join(",")
assert.deepEqual(JSON.parse(sql(`SELECT jsonb_build_object(
  'stage',stage,'revision',revision,'eventId',event_id)
  FROM kitchen_tickets WHERE order_id='${orderId}'`)), {
  stage: null, revision: 0, eventId: null,
})
const workerHeartbeat = join(dir, "practice-kitchen-worker.poll")
const worker = startWorker(workerHeartbeat)
let stream
let grantLease
let projected
let primaryError
try {
  await waitFor(() => existsSync(workerHeartbeat), 5000, "worker heartbeat")
  await waitFor(() => sql(`SELECT status FROM outbox_events
    WHERE id='${queuedEventId}'`) === "published", 7000, "queued worker publication")
  await waitFor(() => workerPublished(worker, {
    eventId: queuedEventId, orderId, revision: 1,
  }), 2000, "queued worker publication log")
  worker.assertRunning("queued publication")
  await waitFor(() => sql(`SELECT count(*) FROM outbox_events
    WHERE id IN (${pendingBeforeWorkerSql}) AND status='published'`) === String(pendingBeforeWorker.length),
  7000, "expected worker publication set")
  assert.equal(sql("SELECT count(*) FROM outbox_events WHERE status IN ('pending','publishing')"), "0")
  assert.equal(sql(ticketSql(orderId)), "queued|1")
  assert.deepEqual(JSON.parse(sql(`SELECT jsonb_build_object(
    'stage',stage,'revision',revision,'eventId',event_id)
    FROM kitchen_tickets WHERE order_id='${orderId}'`)), {
    stage: "queued", revision: 1, eventId: queuedEventId,
  })

  const health = await request("/health/ready", { auth: clerk })
  assert.equal(health.status, 200)
  assert.equal((await request("/kitchen/tickets", {
    host: "wrong.example.org", auth: clerk,
  })).status, 421)
  assert.equal((await request("/kitchen/tickets", { cert: "other", auth: clerk })).status, 403)
  const ownerDenied = await request("/kitchen/tickets", { auth: owner })
  assert.equal(ownerDenied.status, 403)
  assert.equal(ownerDenied.json.code, "ROLE_FORBIDDEN")
  const quoteRequest = randomUUID()
  const isolatedState = completeState()
  assert.equal((await request("/catalog", { auth: clerk })).status, 404)
  assert.equal((await request("/catalog/quote", {
    method: "POST",
    auth: clerk,
    body: {
      requestId: quoteRequest,
      shiftId: "morning",
      items: [{ productId: "rice", quantity: 1, modifiers: ["egg"] }],
    },
  })).status, 404)
  assert.equal(sql(`SELECT count(*) FROM station_quotes WHERE request_id='${quoteRequest}'`), "0")
  assert.equal(completeState(), isolatedState)

  const snapshot = await request("/kitchen/tickets", { auth: clerk })
  assert.equal(snapshot.status, 200)
  assert.equal(snapshot.json.installationId, "central")
  assert.equal(snapshot.json.outletId, "outlet-central")
  const queuedProjection = snapshot.json.tickets.filter(ticket => ticket.orderId === orderId)
  assert.equal(queuedProjection.length, 1)
  assert.equal(queuedProjection[0].stage, "queued")
  assert.equal(queuedProjection[0].revision, 1)
  assert.equal(queuedProjection[0].eventId, queuedEventId)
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
  assert.match(login.json.csrfToken ?? "", /^[A-Za-z0-9_-]+$/)
  const sessionCookie = login.headers["set-cookie"]?.[0]?.split(";", 1)[0]
  assert.match(sessionCookie ?? "", /^taukei_session_[A-Za-z0-9_-]+=/)
  const cookieOnly = await request("/kitchen/tickets", { cookie: sessionCookie })
  assert.equal(cookieOnly.status, 200)

  stream = subscribe({ cookie: sessionCookie })
  assert.deepEqual(await stream.nextEvent("ready"), {
    installationId: "central", outletId: "outlet-central",
  })
  assert.deepEqual(await stream.nextEvent("heartbeat", 3000), {
    installationId: "central", outletId: "outlet-central",
  })
  const missingCsrf = await request(`/kitchen/tickets/${orderId}/advance`, {
    method: "POST", cookie: sessionCookie, body: { revision: 1 },
  })
  assert.equal(missingCsrf.status, 403)
  assert.equal(missingCsrf.json.code, "CSRF_REQUIRED")
  assert.equal(sql(ticketSql(orderId)), "queued|1")
  assert.equal(sql("SELECT count(*) FROM outbox_events WHERE status='pending'"), "0")
  const invalidCsrf = await request(`/kitchen/tickets/${orderId}/advance`, {
    method: "POST", cookie: sessionCookie, csrf: "not-the-csrf-token", body: { revision: 1 },
  })
  assert.equal(invalidCsrf.status, 403)
  assert.equal(invalidCsrf.json.code, "CSRF_INVALID")
  assert.equal(sql(ticketSql(orderId)), "queued|1")
  assert.equal(sql("SELECT count(*) FROM outbox_events WHERE status='pending'"), "0")
  const advanced = await request(`/kitchen/tickets/${orderId}/advance`, {
    method: "POST", cookie: sessionCookie, csrf: login.json.csrfToken, body: { revision: 1 },
  })
  assert.equal(advanced.status, 202)
  assert.match(advanced.json.eventId, /^[0-9a-f-]{36}$/)
  assert.equal(sql(`SELECT order_id||'|'||revision FROM outbox_events
    WHERE id='${advanced.json.eventId}'`), `${orderId}|2`)
  await waitFor(() => sql(`SELECT status FROM outbox_events
    WHERE id='${advanced.json.eventId}'`) === "published", 7000, "real worker publication")
  await waitFor(() => workerPublished(worker, {
    eventId: advanced.json.eventId, orderId, revision: 2,
  }), 2000, "advanced worker publication log")
  worker.assertRunning("advanced publication")
  projected = await stream.nextEvent("order.updated", 7000, advanced.json.eventId)
  assert.equal(projected.eventId, advanced.json.eventId)
  assert.equal(projected.orderId, orderId)
  assert.equal(projected.revision, 2)
  assert.equal(projected.stage, "preparing")
  const stale = await request(`/kitchen/tickets/${orderId}/advance`, {
    method: "POST", auth: clerk, body: { revision: 1 },
  })
  assert.equal(stale.status, 409)
  assert.equal(stale.json.code, "TICKET_REVISION_CONFLICT")

  grantLease = createKitchenGrantLease(sql)
  grantLease.revoke()
  sql("NOTIFY taukei_order_updated")
  assert.deepEqual(await stream.nextEvent("access-ended", 6000), {})
  assert.equal(await stream.next(), null)
} catch (error) {
  primaryError = error
} finally {
  await cleanupResources([
    () => { stream?.close() },
    async () => {
      try {
        await worker.stop()
      } catch (error) {
        console.error(worker.output())
        throw error
      }
    },
    () => { grantLease?.restore() },
  ], primaryError)
}

const finalSnapshot = await request("/kitchen/tickets", { auth: clerk })
assert.equal(finalSnapshot.status, 200)
assert.deepEqual(finalSnapshot.json.tickets.find(ticket => ticket.orderId === orderId), projected)
assert.equal(sql(ticketSql(orderId)), "preparing|2")

// Once revocation is requested, an ambiguous client result must still restore
// the recorded original grant. Inject the lost reply after DELETE commits.
const lostResponseLease = createKitchenGrantLease(sql, { loseDeleteResponse: true })
let lostResponseError
try {
  assert.throws(() => lostResponseLease.revoke(), /simulated lost response after committed kitchen grant deletion/)
  assert.equal(lostResponseLease.isRestorationRequired(), true)
  assert.equal(sql(`SELECT count(*) FROM kitchen_access
    WHERE installation_id='central' AND staff_id='clerk'`), "0",
  "the fault injection must occur after the synthetic grant deletion commits")
} catch (error) {
  lostResponseError = error
}
await cleanupResources([() => lostResponseLease.restore()], lostResponseError)
assert.equal(lostResponseLease.isRestorationRequired(), false)
assert.deepEqual(readKitchenGrant(sql), {
  installation_id: "central",
  merchant_id: "merchant-central",
  outlet_id: "outlet-central",
  staff_id: "clerk",
})

// A wrong content type on a response the peer holds open must reject the
// waiter, survive the reset from closing it, and let later cleanup steps run.
const stepsAfterBadStream = []
await withTestKitchenStream({
  payload: "not an event stream\n", held: true, contentType: "text/plain",
  stalledHandshake: true,
}, async badStream => {
  let streamError
  try {
    await badStream.nextEvent("ready", 1500)
  } catch (error) {
    streamError = error
  }
  try {
    await cleanupResources([
      () => { badStream.close() },
      () => { stepsAfterBadStream.push("cleanup-after-stream-error") },
    ], streamError)
  } catch (error) {
    streamError = error
  }
  assert.match(streamError?.message ?? "", /kitchen stream must be accepted/)
  assert.deepEqual(stepsAfterBadStream, ["cleanup-after-stream-error"])
})

// Network delivery may split or coalesce the valid and malformed frames. Either
// way the malformed frame must fail the stream and keep that failure sticky.
// The deterministic parser tests cover both cases without transport timing.
const mixedFrameChunk = [
  "event: ready",
  'data: {"installationId":"central","outletId":"outlet-central"}',
  "",
  "event: heartbeat",
  "data: {malformed",
  "",
  "",
].join("\n")
const split = mixedFrameChunk.indexOf("event: heartbeat")
await withTestKitchenStream({
  fragments: [mixedFrameChunk.slice(0, split), mixedFrameChunk.slice(split)],
}, async badStream => {
  let readyFrames = 0
  let failure
  const deadline = Date.now() + 1500
  while (!failure && Date.now() < deadline) {
    try {
      const frame = await badStream.next(deadline - Date.now())
      assert.deepEqual(frame, {
        event: "ready", data: { installationId: "central", outletId: "outlet-central" },
      })
      readyFrames++
    } catch (error) {
      failure = error
    }
  }
  assert.ok(readyFrames <= 1, "the stream must not replay a valid frame")
  assert.ok(failure instanceof SyntaxError, "malformed frame must reject before the deadline")
  await assert.rejects(badStream.next(), error => error === failure)
})

console.log("Synthetic TLS kitchen profile, projection, stale advance, grant and stream fault recovery passed")
