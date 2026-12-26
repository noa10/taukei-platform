// Local rehearsal only. One connector per outlet database. Never auto-retry
// after crossing the write boundary, even after process death.
import { DatabaseSync } from "node:sqlite";
import { closeSync, openSync, statSync } from "node:fs";
import assert from "node:assert/strict";

const uuid = /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

export function spool(path, site, { create = false } = {}) {
  assert.match(site, /^[a-z0-9-]{1,48}$/);
  if (create) closeSync(openSync(path, "wx", 0o600));
  else assert.ok(statSync(path).size > 0, "Missing spool");
  const db = new DatabaseSync(path);
  db.exec(`
    PRAGMA synchronous=FULL;
    PRAGMA busy_timeout=2000;
  `);
  if (create) {
    db.exec(`
    CREATE TABLE outlet(id INTEGER PRIMARY KEY CHECK(id=1), site TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS jobs(
      id TEXT PRIMARY KEY, event TEXT UNIQUE, payload TEXT, original TEXT REFERENCES jobs(id),
      state TEXT NOT NULL DEFAULT 'queued', actor TEXT, reason TEXT,
      created INTEGER NOT NULL, finished INTEGER
    ) STRICT;
  `);
    db.prepare("INSERT OR IGNORE INTO outlet VALUES(1,?)").run(site);
  }
  if (db.prepare("SELECT site FROM outlet").get()?.site !== site) {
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
    db.exec("BEGIN IMMEDIATE");
    let row;
    try {
      db.prepare("INSERT INTO jobs(id,event,payload,created) VALUES(?,?,?,?) ON CONFLICT DO NOTHING")
        .run(jobId, p.eventId, JSON.stringify(p), Date.now());
      row = get(jobId);
      try {
        assert.equal(row?.event, p.eventId);
        assert.deepEqual(JSON.parse(row.payload), p);
      } catch (error) {
        db.prepare(`UPDATE jobs SET state='conflict' WHERE id=? OR original=? OR event=?
          OR original IN (SELECT id FROM jobs WHERE event=?)`).run(jobId, jobId, p.eventId, p.eventId);
        db.exec("COMMIT");
        throw error;
      }
      db.exec("COMMIT");
    } catch (error) {
      if (db.isTransaction) db.exec("ROLLBACK");
      throw error;
    }
    return row;
  }
  function reprint(original, request, actor, reason) {
    assert.match(request, uuid);
    assert.match(actor, /^[a-z0-9-]{1,48}$/);
    assert.ok(typeof reason === "string" && reason.trim().length >= 8 && reason.length <= 240);
    const id = "copy:" + request;
    db.prepare(`INSERT INTO jobs(id,original,actor,reason,created)
      SELECT ?,id,?,?,? FROM jobs WHERE id=? AND original IS NULL AND state IN ('review','sent')
        AND NOT EXISTS (SELECT 1 FROM jobs c WHERE c.original=jobs.id AND c.state!='sent')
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
    let owned = false, sent = false;
    try {
      const claimed = db.prepare("UPDATE jobs SET state='writing' WHERE id=? AND state='queued'").run(id);
      if (!claimed.changes) return get(id);
      owned = true;
      const label = row.original ? "REPRINT " + id : "ORIGINAL";
      const bytes = Buffer.from("\x1b@TAUKEI TEST " + site + "\n" + label + "\n" +
        (row.original ?? id) + "\n\n\n\x1dV\x00", "ascii");
      // A completed write is transport evidence only, never proof of paper.
      await port.write(bytes);
      sent = true;
    } finally {
      await port.close();
      if (owned) db.prepare("UPDATE jobs SET state=?,finished=? WHERE id=? AND state='writing'")
        .run(sent ? "sent" : "review", Date.now(), id);
    }
    return get(id);
  }
  return { get, ingest, reprint, deliver, close: () => db.close() };
}
