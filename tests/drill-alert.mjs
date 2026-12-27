// Private, local synthetic drill evidence. No network or business database access.
import { DatabaseSync } from 'node:sqlite'
import {readFileSync} from 'node:fs'
import { createPublicKey, randomUUID, verify, createHash } from 'node:crypto'
import { isAbsolute } from 'node:path'
import assert from 'node:assert/strict'

process.umask(0o077)
const [action,site,id,arg,code] = process.argv.slice(2)
function trustedOperator(path = process.env.DRILL_OPERATOR_PUBLIC_KEY) {
  const input = readFileSync(path,'utf8')
  assert.ok(input.startsWith('-----BEGIN PUBLIC KEY-----'))
  const key = createPublicKey(input)
  assert.equal(key.asymmetricKeyType,'ed25519')
  return key.export({format:'pem',type:'spki'})
}

function sourceMessage(actor,failure) {
  return Buffer.from(JSON.stringify(['taukei-drill-source-v1',actor,failure])+'\n')
}

function checkSource(actor,failure,source,pem) {
  const path = process.env.DRILL_SOURCE_PUBLIC_KEY
  assert.ok(path,'Set DRILL_SOURCE_PUBLIC_KEY')
  const producer = trustedOperator(path)
  assert.notEqual(producer,pem,'Independent source key required')
  const bytes = Buffer.from(source,'base64')
  assert.equal(bytes.toString('base64'),source)
  assert.ok(verify(null,sourceMessage(actor,failure),producer,bytes),'Invalid alert source')
}

function message(actor,failure,source) {
  return Buffer.from(JSON.stringify(['taukei-drill-ack-v2',actor,failure,source])+'\n')
}

if (action === 'offline') {
  const pem = trustedOperator()
  const actor = createHash('sha256').update(pem).digest('hex')
  const raw = readFileSync(arg,'utf8')
  const {failure,source,signature} = JSON.parse(raw)
  assert.ok(['a','b'].includes(site) && site===failure.site && id===failure.id)
  const bytes = Buffer.from(signature,'base64')
  assert.equal(bytes.toString('base64'),signature)
  assert.ok(raw===JSON.stringify({actor,failure,source,signature})+'\n','Unexpected receipt format')
  checkSource(actor,failure,source,pem)
  assert.ok(verify(null,message(actor,failure,source),pem,bytes),'Invalid receipt')
  console.log('Verified operator acknowledgement',site,id)
  process.exit(0)
}

const file = process.env.DRILL_ALERT_DB
assert(file && isAbsolute(file), 'Set DRILL_ALERT_DB to a dedicated absolute file')
assert(['a','b'].includes(site))
const db = new DatabaseSync(file, { readOnly: ['list','verify'].includes(action) })
try {
  db.exec('PRAGMA busy_timeout=3000; PRAGMA synchronous=FULL')
  if (action === 'start') {
    db.exec(`CREATE TABLE IF NOT EXISTS drills(
      id TEXT PRIMARY KEY, site TEXT NOT NULL, started TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      finished TEXT, phase TEXT, status INTEGER, acknowledged TEXT, actor TEXT
    ) STRICT`)
    db.exec('CREATE TABLE IF NOT EXISTS operators(run TEXT PRIMARY KEY, pem TEXT NOT NULL) STRICT')
    const pem = process.env.DRILL_OPERATOR_PUBLIC_KEY && trustedOperator()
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
      assert.ok(action==='source'||action==='challenge'||action==='ack'||action==='verify')
      const audit = action === 'verify'
      db.exec(audit ? 'BEGIN' : 'BEGIN IMMEDIATE')
      const row=db.prepare(`SELECT d.id,d.site,d.started,d.finished,d.phase,d.status,o.pem,d.acknowledged
        FROM drills d JOIN operators o ON d.id=o.run
        WHERE site=? AND id=? AND status<>0`).get(site,id)
      assert.ok(row,'No pending failure with pinned operator')
      const {pem,acknowledged,...failure}=row
      assert.ok(action==='ack'||(audit ? acknowledged : !acknowledged),'Wrong acknowledgement state')
      assert.ok(trustedOperator()===pem,'Operator trust mismatch')
      const actor=createHash('sha256').update(pem).digest('hex')
      if (action==='source') {
        db.exec('COMMIT')
        process.stdout.write(sourceMessage(actor,failure))
      } else {
        if (action==='challenge') {
          const supplied = readFileSync(arg).toString('base64')
          checkSource(actor,failure,supplied,pem)
          db.exec('CREATE TABLE IF NOT EXISTS sources(run TEXT PRIMARY KEY, signature TEXT NOT NULL) STRICT')
          db.prepare('INSERT OR IGNORE INTO sources VALUES(?,?)').run(id,supplied)
        }
        const source = db.prepare('SELECT signature FROM sources WHERE run=?').get(id)?.signature
        checkSource(actor,failure,source,pem)
        const challenge=message(actor,failure,source)
        if (acknowledged) {
          const proof = db.prepare(`SELECT signature FROM proofs JOIN drills ON run=id
            WHERE run=? AND actor=?`).get(id,actor)
          assert.ok(proof && verify(null,challenge,pem,proof.signature),'Invalid acknowledgement proof')
          if (!audit) assert.ok(readFileSync(arg).equals(proof.signature),'Conflicting replay')
          db.exec('COMMIT')
          console.log(JSON.stringify({actor,failure,source,signature:Buffer.from(proof.signature).toString('base64')}))
        } else if(action==='challenge'){
          db.exec('COMMIT')
          process.stdout.write(challenge)
        } else {
          const signature = readFileSync(arg)
          assert.ok(verify(null,challenge,pem,signature),'Invalid operator signature')
          db.exec('CREATE TABLE IF NOT EXISTS proofs(run TEXT PRIMARY KEY, signature BLOB NOT NULL) STRICT')
          db.prepare('INSERT INTO proofs VALUES(?,?)').run(id,signature)
          const result = db.prepare(`UPDATE drills SET acknowledged=CURRENT_TIMESTAMP,actor=?
            WHERE site=? AND id=? AND status<>0 AND acknowledged IS NULL`).run(actor,site,id)
          assert.equal(result.changes,1,'No matching unacknowledged failure')
          db.exec('COMMIT')
          console.log(JSON.stringify({actor,failure,source,signature:signature.toString('base64')}))
        }
      }
    }
  }
} finally { db.close() }
