import {DatabaseSync} from "node:sqlite"
import {initial,apply,check} from "../../api/src/table-engine.cjs"
// One transaction per command. The database is private to a disposable rehearsal.
export function shop(path = ":memory:", now = Date.now) {
  const db = new DatabaseSync(path);
  db.exec(
    "CREATE TABLE IF NOT EXISTS rehearsal(id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL)",
  );
  db.prepare("INSERT OR IGNORE INTO rehearsal VALUES(1,?)").run(
    JSON.stringify(initial()),
  );
  function command(staff, token, d) {
    check(d && typeof d.action === "string");
    db.exec("BEGIN IMMEDIATE");
    try {
      const s = JSON.parse(db.prepare("SELECT data FROM rehearsal").get().data);
      const result = apply(s, staff, token, d, now);
      if (!["view", "quote"].includes(d.action))
        db.prepare("UPDATE rehearsal SET data=?").run(JSON.stringify(s));
      db.exec("COMMIT");
      return result;
    } catch (e) {
      db.exec("ROLLBACK");
      throw e;
    }
  }
  return { command, close: () => db.close() };
}
