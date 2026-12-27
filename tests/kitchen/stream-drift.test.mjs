// Exercise the compiled stream, including its reauthentication boundary.
import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import test from 'node:test'
import { KitchenController } from '../../apps/api/dist/kitchen.controller.js'

const staff = { id: 'staff', installationId: 'a', merchantId: 'merchant', outletId: 'outlet' }
const ticket = {
  schemaVersion: 1, type: 'order.updated', orderId: 'one', orderNumber: '1',
  eventId: 'event', stage: 'queued', revision: 1, createdAt: '2026-12-21T01:00:00Z',
  items: [{name: 'Nasi Lemak', quantity: 1, modifiers: []}],
}

for (const [scenario, rows] of Object.entries({
  missing: [],
  duplicate: [ticket, ticket],
  identity: [{...ticket, eventId: 'changed'}],
  stage: [{...ticket, stage: 'ready'}],
  items: [{...ticket, items: []}],
  unchanged: [ticket],
})) {
  test('kitchen stream refresh / ' + scenario, async t => {
    const snapshots = [[ticket], rows]
    const auth = {now: () => new Date(), authenticate: async () => staff}
    const db = {guardedQuery: async () => snapshots.shift().map(ticket => ({ticket}))}
    let unsubscribed = 0
    const feed = {subscribe: () => () => unsubscribed++, ensureListener() {}}
    const controller = new KitchenController(auth, db, feed)
    const events = []
    const response = Object.assign(new EventEmitter(), {
      set() {},
      write(frame) {
        events.push(frame.match(/event: ([^\n]+)/)?.[1])
        return true
      },
      end() { this.destroyed = true },
    })
    t.after(() => response.emit('close'))
    const errors = t.mock.method(console, 'error', () => {})
    await controller.stream({staff, headers: {}}, response)
    await new Promise(resolve => setImmediate(resolve))
    if (scenario === 'unchanged') {
      assert.deepEqual(events, ['ready', 'heartbeat'])
      assert.equal(unsubscribed, 0)
      assert.equal(errors.mock.callCount(), 0)
    } else {
      assert.deepEqual(events, ['ready'])
      assert.equal(response.destroyed, true)
      assert.equal(unsubscribed, 1)
      assert.equal(errors.mock.calls[0].arguments[1].code, 'KITCHEN_PROJECTION_CONFLICT')
    }
  })
}
