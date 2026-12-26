import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spool } from "./printer.mjs";
import { shop } from "./service.mjs";

function setup(t) {
  const dir = mkdtempSync(join(tmpdir(), "printer-"));
  const file = join(dir, "queue.db");
  const orderId = randomUUID();
  const message = {
    installationId: "a", jobId: "order.updated:" + orderId + ":1",
    payload: { status: "paid", schemaVersion: 1, type: "order.updated", eventId: randomUUID(), orderId, revision: 1 },
  };
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const open = () => spool(file, "a");
  const q = spool(file, "a", {create:true});
  const { id } = q.ingest(message);
  return { file, open, q, message, id };
}

test("disconnected before write, two connectors race after reconnect", async t => {
  const { q, file, open, message, id } = setup(t);
  assert.throws(() => spool(file, "b"), /Wrong outlet/);
  assert.throws(() => q.ingest({ ...message, installationId: "b" }));
  assert.throws(() => q.reprint(id, randomUUID(), "cook", "not sent yet"));
  await assert.rejects(q.deliver(id, async () => { throw Error("offline"); }), /offline/);
  assert.equal(q.get(id).state, "queued");
  q.close();
  const a = open(), b = open(), writes = [];
  const connect = async () => ({ write: bytes => writes.push(bytes), close() {} });
  await Promise.all([a.deliver(id, connect), b.deliver(id, connect)]);
  assert.equal(a.ingest(message).state, "sent");
  assert.equal(writes.length, 1);
  assert.match(writes[0].toString(), /ORIGINAL/);
  a.close();
  b.close();
});

test("lost reply parks original across restart, audited copy never changes payment", async t => {
  const { q, open, message, id } = setup(t);
  const store = shop();
  const staff = d => store.command(true, null, d);
  const { token } = staff({ action: "assign", table: 5, previous: null });
  store.command(false, token, { action: "submit", revision: 1, key: randomUUID(),
    lines: [{ id: "nasi", quantity: 4, options: [0] }], total: 6000 });
  staff({ action: "settle", ...staff({ action: "bills" }).bills[0], key: randomUUID() });
  const before = staff({ action: "bills" }).payments;
  assert.equal(before.length, 1);
  const writes = [];
  await assert.rejects(q.deliver(id, async () => ({
    write(bytes) { writes.push(bytes); throw Error("lost reply"); }, close() {},
  })), /lost reply/);
  q.close();
  const b = open();
  assert.equal(b.ingest(message).state, "review");
  const connect = async () => ({ write: bytes => writes.push(bytes), close() {} });
  await b.deliver(id, connect);
  assert.equal(writes.length, 1);
  const key = randomUUID();
  const copy = b.reprint(id, key, "cook", "paper jam checked");
  assert.throws(() => b.reprint(id, key, "cook", "different reason"));
  await b.deliver(copy.id, connect);
  b.close();
  const c = open();
  const replay = c.reprint(id, key, "cook", "paper jam checked");
  assert.equal(replay.actor, "cook");
  assert.equal(replay.original, id);
  assert.ok(replay.created && replay.finished);
  await c.deliver(replay.id, connect);
  assert.equal(writes.length, 2);
  assert.match(writes[1].toString(), /REPRINT/);
  assert.deepEqual(staff({ action: "bills" }).payments, before);
  c.close();
  store.close();
});

test("connector process exits after writing to loopback, restart never resends", async t => {
  const { spawn } = await import("node:child_process");
  const { createServer } = await import("node:net");
  const { once } = await import("node:events");
  const { q, open, file, id } = setup(t);
  q.close();
  const chunks = [];
  const server = createServer(socket => socket.on("data", data => chunks.push(data)));
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => server.close());
  const child = spawn(process.execPath, ["--input-type=module", "-e", `
    import { connect } from "node:net";
    import { once } from "node:events";
    import { spool } from "${new URL("./printer.mjs",import.meta.url).href}";
    const [file, id, port] = process.argv.slice(1);
    await spool(file,"a").deliver(id, async () => {
      const socket = connect(Number(port), "127.0.0.1");
      await once(socket, "connect");
      return {
        write(bytes) { return new Promise(() => socket.end(bytes, () => process.exit(73))); },
        close() { socket.destroy(); }
      };
    });
  `, file, id, String(server.address().port)], { timeout: 5000 });
  const [code] = await once(child, "exit");
  assert.equal(code, 73);
  await new Promise(resolve => server.close(resolve));
  assert.equal(Buffer.concat(chunks).toString(), "\x1b@TAUKEI TEST a\nORIGINAL\n" + id + "\n\n\n\x1dV\x00");
  const restarted = open();
  assert.equal((await restarted.deliver(id, () => assert.fail("unexpected retry"))).state, "writing");
  restarted.close();
});

test("status revisions do not print and changed source records fail closed", t => {
  const { q, id, message } = setup(t);
  try {
    const later = id.slice(0, -1) + "2";
    assert.equal(q.ingest({ ...message, jobId: later, payload: {
      ...message.payload, eventId: randomUUID(), revision: 2, status: "ready",
    } }), null);
    assert.equal(q.get(later), undefined);
    assert.throws(() => q.ingest({ ...message, payload: { ...message.payload, saleId: randomUUID() } }));
    assert.equal(q.ingest(message).state, "conflict");
  } finally {
    q.close();
  }
});

test("active connector and pending copy block overlapping reprints", async t => {
  const {q, id, open, file} = setup(t);
  const b = open();
  const copy = () => b.reprint(id, randomUUID(), "manager", "paper jam checked");
  await q.deliver(id, async () => ({
    write() { assert.throws(copy); },
    close() { assert.throws(copy); },
  }));
  copy();
  assert.throws(copy);
  b.close();
  q.close();
  rmSync(file);
  assert.throws(open);
});

test('conflicting delivery after send blocks copies',async t=>{
  const {q,message,id}=setup(t)
  try {
    await q.deliver(id,async()=>({write(){},close(){}}))
    assert.equal(q.get(id).state,'sent')
    assert.throws(()=>q.ingest({...message,payload:{...message.payload,eventId:randomUUID()}}))
    assert.equal(q.get(id).state,'conflict')
  assert.throws(()=>q.reprint(id,randomUUID(),'cook','paper jam observed'))
  } finally { q.close() }
})

test('reused event blocks dispatch across order IDs',async t=>{
  const {q,message,id}=setup(t)
  try {
    const orderId=randomUUID()
    assert.throws(()=>q.ingest({...message,jobId:'order.updated:'+orderId+':1',payload:{...message.payload,orderId}}))
    assert.equal((await q.deliver(id,()=>assert.fail())).state,'conflict')
    assert.throws(()=>q.reprint(id,randomUUID(),'cook','paper jam observed'))
  } finally { q.close() }
})
