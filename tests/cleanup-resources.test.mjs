import assert from "node:assert/strict"
import test from "node:test"
import { cleanupResources } from "../scripts/cleanup-resources.mjs"

test("every cleanup runs and preserves primary and cleanup errors", async () => {
  const calls = []
  const primary = new Error("publication failed")
  const stop = new Error("worker did not stop")
  await assert.rejects(cleanupResources([
    () => { calls.push("stream") },
    async () => { calls.push("worker"); throw stop },
    () => { calls.push("grant") },
  ], primary), error => {
    assert.ok(error instanceof AggregateError)
    assert.match(error.message, /publication failed.*worker did not stop/)
    assert.deepEqual(error.errors, [primary, stop])
    return true
  })
  assert.deepEqual(calls, ["stream", "worker", "grant"])
})

test("grant restoration runs even when worker shutdown fails", async () => {
  const calls = []
  await assert.rejects(cleanupResources([
    async () => { calls.push("worker"); throw new Error("shutdown failed") },
    () => { calls.push("grant") },
  ]), /shutdown failed/)
  assert.deepEqual(calls, ["worker", "grant"])
})

test("multiple cleanup messages survive aggregation", async () => {
  await assert.rejects(cleanupResources([
    () => { throw new Error("stop failed") },
    () => { throw new Error("restore failed") },
  ]), /stop failed.*restore failed/)
})
