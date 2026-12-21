import assert from "node:assert/strict"
import { randomUUID } from "node:crypto"
import test from "node:test"
import { KitchenBoard, TicketConflict } from "../../apps/web/src/kitchen-board.ts"

const queued = {
  schemaVersion: 1, type: "order.updated", eventId: randomUUID(), orderId: randomUUID(),
  orderNumber: "10", revision: 1, stage: "queued", createdAt: "2026-12-21T01:00:00.000Z",
  items: [{name: "Nasi Lemak Ayam", quantity: 1, modifiers: ["Extra Ayam"]}],
}
const preparing = { ...queued, eventId: randomUUID(), revision: 2, stage: "preparing" }
const ready = { ...queued, eventId: randomUUID(), revision: 3, stage: "ready" }
const second = { ...queued, eventId: randomUUID(), orderId: randomUUID(), orderNumber: "2" }

test("live revision beats delayed REST, including duplicates and an independent order", () => {
  const board = new KitchenBoard()
  board.apply(preparing)
  board.merge([queued,second])
  assert.equal(board.apply({...preparing}),false)
  for (let n=0; n<10; n++) assert.equal(board.apply(queued),false)
  assert.deepEqual(board.list(),[second,preparing])
  board.apply(ready)
  board.merge([preparing])
  assert.deepEqual(board.list(),[second,ready])
})

test("REST rebuilds a fresh board after a disconnected client missed updates", () => {
  const old = new KitchenBoard()
  old.apply(queued)
  const board = new KitchenBoard()
  board.merge([ready])
  old.apply(preparing)
  assert.deepEqual(board.list(),[ready])
})

test("same revision with changed identity, items or order metadata is a conflict", () => {
  const board = new KitchenBoard()
  board.apply(queued)
  for (const update of [
    { ...queued, eventId: randomUUID() },
    { ...queued, items: [{ ...queued.items[0], quantity:2 }] },
    { ...preparing, orderNumber:"3" },
    { ...preparing, eventId:queued.eventId },
    { ...second, eventId:queued.eventId },
  ]) assert.throws(() => board.apply(update), TicketConflict)
  assert.deepEqual(board.list(),[queued])
})

test("reject invalid event envelopes and unknown revisions", () => {
  const board = new KitchenBoard()
  for (const change of [{schemaVersion:0},{type:"payment.created"},{eventId:""},{orderId:null},
    {revision:0},{revision:2},{stage:"done"},{revision:4,stage:null},{items:[]},{items:[{}]}]) {
    assert.throws(() => board.apply({...queued,...change}),TicketConflict)
  }
  assert.deepEqual(board.list(),[])
})
