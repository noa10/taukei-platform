// Local rehearsal only. One connector per outlet database. Never auto-retry
// after crossing the write boundary, even after process death.
import { DatabaseSync } from "node:sqlite";
import assert from "node:assert/strict";

const uuid = /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

export function spool(path, site) {
  assert.match(site, /^[a-z0-9-]{1,48}$/);
  const db = new DatabaseSync(path);
  db.exec(`
    PRAGMA synchronous=FULL;
    PRAGMA busy_timeout=2000;
    CREATE TABLE IF NOT EXISTS outlet(id INTEGER PRIMARY KEY CHECK(id=1), site TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS jobs(
      id TEXT PRIMARY KEY, event TEXT UNIQUE, payload TEXT, original TEXT REFERENCES jobs(id),
      state TEXT NOT NULL DEFAULT 'queued', actor TEXT, reason TEXT,
      created INTEGER NOT NULL, finished INTEGER
    ) STRICT;
  `);
  db.prepare("INSERT OR IGNORE INTO outlet VALUES(1,?)").run(site);
  if (db.prepare("SELECT site FROM outlet").get().site !== site) {
    db.close();
    throw Error("Wrong outlet");
  }
  const get = id => db.prepare("SELECT * FROM jobs WHERE id=?").get(id);
  function ingest({ installationId, jobId, payload: p }) {
    assert.equal(installationId, site);
    assert.equal(p.schemaVersion, 1);
    assert.equal(p.type, "order.updated");
    assert.match(p.orderId, uuid);
    assert.match(p.eventId, uuid);
    assert.ok(Number.isSafeInteger(p.revision) && p.revision > 0);
    assert.equal(jobId, `order.updated:${p.orderId}:${p.revision}`);
    // Later kitchen status revisions are never new print requests.
    if (p.revision !== 1) return null;
    assert.equal(p.status, "paid");
    db.prepare("INSERT INTO jobs(id,event,payload,created) VALUES(?,?,?,?) ON CONFLICT(id) DO NOTHING")
      .run(jobId, p.eventId, JSON.stringify(p), Date.now());
    const row = get(jobId);
    assert.equal(row.event, p.eventId);
    assert.deepEqual(JSON.parse(row.payload), p);
    return row;
  }
  function reprint(original, request, actor, reason) {
    assert.match(request, uuid);
    assert.match(actor, /^[a-z0-9-]{1,48}$/);
    assert.ok(typeof reason === "string" && reason.trim().length >= 8 && reason.length <= 240);
    const id = "copy:" + request;
    db.prepare(`INSERT INTO jobs(id,original,actor,reason,created)
      SELECT ?,id,?,?,? FROM jobs WHERE id=? AND original IS NULL AND state IN ('review','sent')
      ON CONFLICT(id) DO NOTHING`).run(id, actor, reason, Date.now(), original);
    const row = get(id);
    assert.ok(row && row.original === original && row.actor === actor && row.reason === reason,
      "Invalid reprint or conflicting request");
    return row;
  }
  async function deliver(id, connect) {
    const row = get(id);
    if (!row || row.state !== "queued") return row;
    // A failed connection has sent no bytes. It is safe to retry.
    const port = await connect();
    try {
      const claimed = db.prepare("UPDATE jobs SET state='review' WHERE id=? AND state='queued'").run(id);
      if (!claimed.changes) return get(id);
      const label = row.original ? "REPRINT " + id : "ORIGINAL";
      const bytes = Buffer.from("\x1b@TAUKEI TEST " + site + "\n" + label + "\n" +
        (row.original ?? id) + "\n\n\n\x1dV\x00", "ascii");
      // A completed write is transport evidence only, never proof of paper.
      await port.write(bytes);
      db.prepare("UPDATE jobs SET state='sent',finished=? WHERE id=?").run(Date.now(), id);
      return get(id);
    } finally {
      await port.close();
    }
  }
  return { get, ingest, reprint, deliver, close: () => db.close() };
}
