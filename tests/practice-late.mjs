// A queued kitchen snapshot can still be claimed after the live ticket moves on.
// Validate the persisted dispatch response through the same print adapter used
// by the real producer.
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import {pairedAttempts, practiceJobs} from "../scripts/practice-dispatch.mjs"

const [dir, shiftId = "dispatch-late"] = process.argv.slice(2)
assert.ok(dir)
const read = name => JSON.parse(readFileSync(`${dir}/${name}`, "utf8"))
const claimed = read("claimed")
const original = read("ticket")
const authority = read("authority")
const persistedAttempts = read("persisted-attempts")
const sale = claimed.sale
const scope = {
  authority,
  site: "central",
  shiftId,
  requestId: sale.requestId,
}

assert.deepEqual(claimed, {
  installationId: "central",
  sale,
  ticket: original,
  attempts: claimed.attempts,
})
assert.equal(original.stage, "queued")
assert.equal(original.revision, 1)
assert.deepEqual(original.items, [{quantity: 2, name: "Rice", modifiers: ["Egg"]}])
assert.equal(original.eventId, authority.eventId)
assert.equal(original.createdAt, authority.createdAt)
assert.deepEqual(sale, authority.sale)
assert.deepEqual(pairedAttempts(claimed), persistedAttempts)
assert.notEqual(claimed.attempts.receipt, claimed.attempts.kitchen)
practiceJobs(scope, sale, original)

console.log("Late dispatch preserved the complete original queued snapshot and both persisted attempts")
