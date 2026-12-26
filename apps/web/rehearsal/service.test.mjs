import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { shop } from "./service.mjs";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
function setup(t) {
  let time = 0;
  const dir = mkdtempSync(join(tmpdir(), "taukei-"));
  const open = () => shop(join(dir, "preview.sqlite"), () => time);
  let store = open();
  t.after(() => {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  });
  const staff = (d) => store.command(true, null, d);
  const { token } = staff({ action: "assign", table: 5, previous: null });
  const guest = (d, key = token) => store.command(false, key, d);
  const order = {
    action: "submit",
    revision: 1,
    key: randomUUID(),
    lines: [{ id: "nasi", quantity: 4, options: [0] }],
    total: 6000,
  };
  return {
    staff,
    guest,
    order,
    token,
    tick: () => (time += 3600000),
    restart: () => {
      store.close();
      store = open();
    },
  };
}
const view = { action: "view" };
test("one RM60 unpaid ticket survives retry, changed catalog and restart", (t) => {
  const { guest, staff, order, restart } = setup(t);
  assert.equal(guest({ ...order, action: "quote" }).total, 6000);
  assert.equal(guest(order).number, 1);
  staff({
    ...staff(view).menu[0],
    action: "save",
    revision: 1,
    price: 1900,
    active: false,
  });
  restart();
  assert.equal(guest(order).number, 1);
  assert.throws(() => guest({ ...order, total: 100 }), /reference/);
  assert.throws(() => guest({ ...order, key: randomUUID() }), /changed/);
  assert.throws(
    () => guest({ ...order, revision: 2, key: randomUUID() }),
    /unavailable/,
  );
  const [ticket] = guest(view).tickets;
  assert.equal(ticket.lines[0].unit, 1500);
  assert.equal(ticket.payment, "Unpaid");
  assert.equal(staff(view).tickets.length, 1);
  for (const stage of ["Received", "Preparing"]) {
    staff({ action: "advance", number: 1, stage });
    assert.throws(
      () => staff({ action: "advance", number: 1, stage }),
      /changed/,
    );
  }
  assert.equal(guest(view).tickets[0].stage, "Ready");
});
test("closed, expired and rotated tables cannot cross party boundaries", (t) => {
  const { guest, staff, order, token, tick } = setup(t);
  guest(order);
  for (const action of ["save", "assign", "advance", "close"])
    assert.throws(() => guest({ action }), /Staff/);
  const second = staff({ action: "assign", table: 6, previous: null });
  assert.deepEqual(guest(view, second.token).tickets, []);
  const fresh = staff({ action: "assign", table: 5, generation:1,previous: token });
  assert.deepEqual(guest(view, fresh.token).tickets, []);
  assert.throws(() => guest(order), /ended/);
  assert.throws(
    () => staff({ action: "close", table: 5, generation:1,previous: token }),
    /changed/,
  );
  staff({ action: "close", table: 5, generation:2,previous: fresh.token });
  assert.throws(() => guest(view, fresh.token), /ended/);
  tick();
  assert.throws(() => guest(view, second.token), /ended/);
});
test("reject invalid quantity, duplicated modifiers, stale edits and client totals", (t) => {
  const { staff, guest, order } = setup(t);
  for (const change of [
    { quantity: -1 },
    { quantity: 1.2 },
    { quantity: 21 },
    { options: [0, 0] },
    { options: [1] },
  ]) {
    assert.throws(() =>
      guest({ ...order, lines: [{ ...order.lines[0], ...change }] }),
    );
  }
  assert.throws(() => guest({ ...order, total: 1 }));
  const edit = {
    ...staff(view).menu[0],
    action: "save",
    revision: 1,
    discount: 100,
  };
  staff(edit);
  assert.throws(() => staff(edit), /editor/);
  assert.equal(guest({ ...order, revision: 2, action: "quote" }).total, 5600);
  assert.equal(staff(view).tickets.length, 0);
});
test("drawer review preserves hold and recount history without clearing service", (t) => {
  const { staff, guest, restart } = setup(t);
  const count = {
    action: "review",
    revision: 0,
    count: 19900,
    reason: "Practice shortage",
  };
  assert.throws(() => guest(count), /Staff/);
  assert.equal(staff(count).state, "Hold");
  assert.throws(() => staff(count), /changed/);
  assert.equal(
    staff({ ...count, revision: 1, count: 20000, reason: "Found missing coin" })
      .state,
    "Balanced",
  );
  assert.equal(
    staff({ ...count, revision: 2, count: null, reason: "Witness requested" })
      .state,
    "Reopened",
  );
  restart();
  assert.deepEqual(
    staff(view).drawer.map((e) => e.count),
    [19900, 20000, null],
  );
  assert.equal(guest(view).drawer, undefined);
});
test("closed table rejects stale empty assignment",t=>{
  const {staff,token}=setup(t)
  staff({action:"close",table:5,generation:1,previous:token})
  assert.throws(()=>staff({action:"assign",table:5,previous:null}),/Table changed/)
})
