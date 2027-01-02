import assert from "node:assert/strict"
import test from "node:test"
import { createKitchenEventStreamParser } from "../scripts/kitchen-stream-parser.mjs"

const ready = [
  "event: ready",
  'data: {"installationId":"central","outletId":"outlet-central"}',
  "",
  "",
].join("\n")
const malformedHeartbeat = "event: heartbeat\ndata: {malformed\n\n"

test("a malformed frame suppresses a valid frame in the same push and stays failed", () => {
  const parser = createKitchenEventStreamParser()
  let error
  try {
    parser.push(ready + malformedHeartbeat)
  } catch (caught) {
    error = caught
  }
  assert.ok(error instanceof SyntaxError)
  assert.throws(() => parser.push(ready), caught => caught === error)
})

test("fragmented delivery commits only completed pushes and keeps the parse error sticky", () => {
  const parser = createKitchenEventStreamParser()
  assert.deepEqual(parser.push(ready), [{
    event: "ready",
    data: { installationId: "central", outletId: "outlet-central" },
  }])
  const partial = malformedHeartbeat.slice(0, 12)
  assert.deepEqual(parser.push(partial), [])
  let error
  try {
    parser.push(malformedHeartbeat.slice(partial.length))
  } catch (caught) {
    error = caught
  }
  assert.ok(error instanceof SyntaxError)
  assert.throws(() => parser.push(ready), caught => caught === error)
})

test("comments do not hide event fields", () => {
  const parser = createKitchenEventStreamParser()
  assert.deepEqual(parser.push(": ping\n\n: next\n" + ready), createKitchenEventStreamParser().push(ready))
  parser.finish()
})

for (const frame of ["event: ready\n\n", "data: {}\n\n", ready.slice(0, -1)]) {
  test(`rejects incomplete frame ${JSON.stringify(frame)}`, () => {
    const parser = createKitchenEventStreamParser()
    assert.throws(() => {
      parser.push(frame)
      parser.finish()
    }, SyntaxError)
    assert.throws(() => parser.push(ready), SyntaxError)
  })
}
