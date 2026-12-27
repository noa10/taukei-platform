// Private, local synthetic drill evidence. No network or business database access.
import { DatabaseSync } from 'node:sqlite'
import {readFileSync} from 'node:fs'
import { createPublicKey, randomUUID, verify, createHash } from 'node:crypto'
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
    db.exec('CREATE TABLE IF NOT EXISTS operators(run TEXT PRIMARY KEY, pem TEXT NOT NULL) STRICT')
    const path = process.env.DRILL_OPERATOR_PUBLIC_KEY
    let pem
    if (path) {
      const input = readFileSync(path,'utf8')
      assert.ok(input.startsWith('-----BEGIN PUBLIC KEY-----'))
      const key = createPublicKey(input)
      assert.equal(key.asymmetricKeyType,'ed25519')
      pem = key.export({format:'pem',type:'spki'})
    }
    const run = randomUUID()
    db.exec('BEGIN IMMEDIATE')
    db.prepare('INSERT INTO drills(id,site) VALUES(?,?)').run(run,site)
    if (pem) db.prepare('INSERT INTO operators VALUES(?,?)').run(run,pem)
    db.exec('COMMIT')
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
      assert.ok(action==='challenge'||action==='ack')
      db.exec('BEGIN IMMEDIATE')
      const row=db.prepare(`SELECT d.id,d.site,d.started,d.finished,d.phase,d.status,o.pem
        FROM drills d JOIN operators o ON d.id=o.run
        WHERE site=? AND id=? AND status<>0 AND acknowledged IS NULL`).get(site,id)
      assert.ok(row,'No pending failure with pinned operator')
      const {pem,...failure}=row
      const actor=createHash('sha256').update(pem).digest('hex')
      const challenge=Buffer.from(JSON.stringify(['taukei-drill-ack-v1',actor,failure])+'\n')
      if(action==='challenge'){
        db.exec('COMMIT')
        process.stdout.write(challenge)
      } else {
        assert.ok(verify(null,challenge,pem,readFileSync(arg)),'Invalid operator signature')
        const result = db.prepare(`UPDATE drills SET acknowledged=CURRENT_TIMESTAMP,actor=?
          WHERE site=? AND id=? AND status<>0 AND acknowledged IS NULL`).run(actor,site,id)
        assert.equal(result.changes,1,'No matching unacknowledged failure')
        db.exec('COMMIT')
      }
    }
  }
} finally { db.close() }
