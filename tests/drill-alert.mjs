// Private, local synthetic drill evidence. No network or business database access.
import { DatabaseSync } from 'node:sqlite'
import { randomUUID } from 'node:crypto'
import { isAbsolute } from 'node:path'
import assert from 'node:assert/strict'

process.umask(0o077)
const [action,site,id,arg,code] = process.argv.slice(2)
const file = process.env.DRILL_ALERT_DB
assert(file && isAbsolute(file), 'Set DRILL_ALERT_DB to a dedicated absolute file')
assert(['a','b'].includes(site))
const db = new DatabaseSync(file, { readOnly: action === 'list' })
try {
  db.exec('PRAGMA busy_timeout=3000; PRAGMA synchronous=FULL')
  if (action === 'start') {
    db.exec(`CREATE TABLE IF NOT EXISTS drills(
      id TEXT PRIMARY KEY, site TEXT NOT NULL, started TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      finished TEXT, phase TEXT, status INTEGER, acknowledged TEXT, actor TEXT
    ) STRICT`)
    const run = randomUUID()
    db.prepare('INSERT INTO drills(id,site) VALUES(?,?)').run(run,site)
    console.log(run)
  } else if (action === 'list') {
    console.log(JSON.stringify(db.prepare('SELECT * FROM drills WHERE site=? ORDER BY rowid').all(site)))
  } else {
    assert.match(id,/^[a-f0-9-]{36}$/)
    if (action === 'finish') {
      assert.match(arg,/^(setup|source|cut|back|cleanup|control)$/)
      assert.match(code,/^[0-9]{1,3}$/)
      const result = db.prepare(`UPDATE drills SET finished=CURRENT_TIMESTAMP,phase=?,status=?
        WHERE site=? AND id=? AND finished IS NULL`).run(arg, Number(code), site,id)
      assert.equal(result.changes,1,'Unknown or already finished drill')
      if (Number(code)) console.error('ALERT drill failure',site,id,arg,code)
    } else {
      assert.equal(action,'ack')
      assert.match(arg,/^[a-zA-Z0-9._-]{1,64}$/)
      const result = db.prepare(`UPDATE drills SET acknowledged=CURRENT_TIMESTAMP,actor=?
        WHERE site=? AND id=? AND status<>0 AND acknowledged IS NULL`).run(arg,site,id)
      assert.equal(result.changes,1,'No matching unacknowledged failure')
    }
  }
} finally { db.close() }
