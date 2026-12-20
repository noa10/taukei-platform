// TK-011 contract model. The transport, server authorization and REST snapshot
// are simulated here. This test does not establish runtime isolation.
import assert from "node:assert/strict";
import test from "node:test";

function kitchen(session) {
  const tickets = new Map();
  let generation = 0;
  let connected = false;
  function disconnect() {
    connected = false;
    generation++;
  }
  function subscribe(installation) {
    if (!session.active || installation !== session.installation) throw Error("forbidden");
    connected = true;
    const current = ++generation;
    return (source, event) => {
      if (!session.active) {
        disconnect();
        tickets.clear();
        return;
      }
      if (!connected || current !== generation || source !== installation) return;
      if (event.schemaVersion !== 1 || event.type !== "order.updated" ||
          !event.orderId || !event.eventId || !Number.isSafeInteger(event.revision) ||
          event.revision < 1) return;
      if ((tickets.get(event.orderId)?.revision ?? 0) < event.revision) {
        tickets.set(event.orderId, event);
      }
    };
  }
  return { tickets, subscribe, disconnect, connected: () => connected };
}

const paid = { schemaVersion: 1, type: "order.updated", eventId: "e1",
  orderId: "one", revision: 1, status: "paid" };
const preparing = { ...paid, eventId: "e2", revision: 2, status: "preparing" };

test("one ticket survives duplicate, stale and reordered events across a REST refresh", () => {
  const view = kitchen({ active: true, installation: "a" });
  const old = view.subscribe("a");
  old("a", paid);
  view.disconnect();
  old("a", preparing);
  assert.equal(view.tickets.get("one"), paid);
  const receive = view.subscribe("a");
  const restSnapshot = [preparing];
  for (const row of restSnapshot) receive("a", row);
  receive("a", preparing);
  receive("a", paid);
  old("a", { ...preparing, revision: 3 });
  receive("b", { ...preparing, revision: 4 });
  assert.deepEqual([...view.tickets.values()], [preparing]);
});

test("foreign subscription denied and revoked session stops receiving", () => {
  const session = { active: true, installation: "a" };
  const view = kitchen(session);
  assert.throws(() => view.subscribe("b"), /forbidden/);
  const receive = view.subscribe("a");
  receive("a", paid);
  session.active = false;
  receive("a", preparing);
  assert.equal(view.connected(), false);
  assert.equal(view.tickets.size, 0);
  assert.throws(() => view.subscribe("a"), /forbidden/);
});
