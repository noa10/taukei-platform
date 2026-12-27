// Private, local synthetic drill evidence. No network or business database access.
import { DatabaseSync } from 'node:sqlite'
import {readFileSync} from 'node:fs'
import { createPublicKey, randomUUID, verify, createHash } from 'node:crypto'
import { isAbsolute } from 'node:path'
import assert from 'node:assert/strict'

process.umask(0o077)
const [action,site,id,arg,code] = process.argv.slice(2)
function trustedKey(path = process.env.DRILL_OPERATOR_PUBLIC_KEY) {
  const input = readFileSync(path,'utf8')
  assert.ok(input.startsWith('-----BEGIN PUBLIC KEY-----'))
  const key = createPublicKey(input)
  assert.equal(key.asymmetricKeyType,'ed25519')
  return key.export({format:'pem',type:'spki'})
}

const phasePattern=/^(setup|source|(?:cut|back)(?:-backup|-service)?|cleanup|control)$/

function validateFailure(failure) {
  assert.deepEqual(Object.keys(failure),['id','site','started','finished','phase','status'])
  assert.match(failure.id,/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/)
  assert.ok(['a','b'].includes(site) && failure.site===site && failure.id===id)
  for (const stamp of [failure.started,failure.finished]) {
    assert.match(stamp,/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d$/)
    assert.equal(new Date(stamp.replace(' ','T')+'Z').toISOString(),stamp.replace(' ','T')+'.000Z')
  }
  assert.ok(failure.finished>=failure.started)
  assert.match(failure.phase,phasePattern)
  assert.ok(Number.isInteger(failure.status) && failure.status>0 && failure.status<=999)
}

function sourceMessage(actor,failure) {
  return Buffer.from(JSON.stringify(['taukei-drill-source-v1',actor,failure])+'\n')
}

function checkSource(actor,failure,source,pem) {
  const path = process.env.DRILL_SOURCE_PUBLIC_KEY
  assert.ok(path,'Set DRILL_SOURCE_PUBLIC_KEY')
  const producer = trustedKey(path)
  assert.notEqual(producer,pem,'Independent source key required')
  const bytes = Buffer.from(source,'base64')
  assert.equal(bytes.toString('base64'),source)
  assert.ok(verify(null,sourceMessage(actor,failure),producer,bytes),'Invalid alert source')
}

function message(actor,failure,source) {
  return Buffer.from(JSON.stringify(['taukei-drill-ack-v2',actor,failure,source])+'\n')
}

// Receiver uses only the signed challenge and its own trusted public keys.
if (action === 'deliver' || action === 'inspect') {
  const inbox = process.env.DRILL_INBOX_DB
  assert(inbox && isAbsolute(inbox), 'Set DRILL_INBOX_DB to a dedicated absolute file')
  function storedChallenge() {
    const db = new DatabaseSync(inbox,{readOnly:true})
    try {
      const row = db.prepare('SELECT challenge FROM inbox WHERE id=? AND site=?').get(id,site)
      assert.ok(row,'Missing delivery')
      return row.challenge
    } finally { db.close() }
  }
  const raw = action === 'inspect' ? storedChallenge() : readFileSync(arg,'utf8')
  const [,actor,failure,source] = JSON.parse(raw)
  const pem = trustedKey()
  assert.equal(actor,createHash('sha256').update(pem).digest('hex'))
  validateFailure(failure)
  assert.equal(raw,message(actor,failure,source).toString(),'Unexpected delivery format')
  checkSource(actor,failure,source,pem)
  if (action === 'inspect') {
    // Preserve the exact bytes including the final newline for external signing.
    process.stdout.write(raw)
  } else {
    const dest = new DatabaseSync(inbox)
    try {
      dest.exec(`PRAGMA busy_timeout=3000; PRAGMA synchronous=FULL;
        BEGIN IMMEDIATE;
        CREATE TABLE IF NOT EXISTS inbox(
          id TEXT PRIMARY KEY, site TEXT NOT NULL, challenge TEXT NOT NULL,
          received TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        ) STRICT`)
      const result = dest.prepare('INSERT INTO inbox(id,site,challenge) VALUES(?,?,?) ON CONFLICT(id) DO NOTHING')
        .run(id,site,raw)
      const row = dest.prepare('SELECT challenge FROM inbox WHERE id=?').get(id)
      assert.equal(row.challenge,raw,'Conflicting delivery')
      dest.exec('COMMIT')
      console.log(result.changes ? 'Delivered' : 'Duplicate',site,id)
    } finally { dest.close() }
  }
} else if (action === 'offline') {
  const pem = trustedKey()
  const actor = createHash('sha256').update(pem).digest('hex')
  const raw = readFileSync(arg,'utf8')
  const {failure,source,signature} = JSON.parse(raw)
  validateFailure(failure)
  const bytes = Buffer.from(signature,'base64')
  assert.equal(bytes.toString('base64'),signature)
  assert.ok(raw===JSON.stringify({actor,failure,source,signature})+'\n','Unexpected receipt format')
  checkSource(actor,failure,source,pem)
  assert.ok(verify(null,message(actor,failure,source),pem,bytes),'Invalid receipt')
  console.log('Verified operator acknowledgement',site,id)
} else {
  journal()
}

function journal() {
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
      const pem = process.env.DRILL_OPERATOR_PUBLIC_KEY && trustedKey()
      db.exec('CREATE TABLE IF NOT EXISTS producers(run TEXT PRIMARY KEY, pem TEXT NOT NULL) STRICT')
      const producer = process.env.DRILL_SOURCE_PUBLIC_KEY && trustedKey(process.env.DRILL_SOURCE_PUBLIC_KEY)
      assert.equal(Boolean(pem),Boolean(producer),'Configure both drill keys or neither')
      if (pem) assert.notEqual(pem,producer,'Independent source key required')
      const run = randomUUID()
      db.exec('BEGIN IMMEDIATE')
      db.prepare('INSERT INTO drills(id,site) VALUES(?,?)').run(run,site)
      if (producer) db.prepare('INSERT INTO producers VALUES(?,?)').run(run,producer)
      if (pem) db.prepare('INSERT INTO operators VALUES(?,?)').run(run,pem)
      db.exec('COMMIT')
      console.log(run)
    } else if (action === 'list') {
      console.log(JSON.stringify(db.prepare('SELECT * FROM drills WHERE site=? ORDER BY rowid').all(site)))
    } else {
      assert.match(id,/^[a-f0-9-]{36}$/)
      if (action === 'finish') {
        assert.match(arg,phasePattern)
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
        validateFailure(failure)
        const producer = db.prepare('SELECT pem FROM producers WHERE run=?').get(id)
        assert.ok(producer && process.env.DRILL_SOURCE_PUBLIC_KEY &&
          producer.pem===trustedKey(process.env.DRILL_SOURCE_PUBLIC_KEY),'Source trust mismatch')
        const recorded = db.prepare('SELECT actor FROM drills WHERE id=?').get(id)
        assert.equal(acknowledged!==null,recorded.actor!==null,'Incomplete acknowledgement')
        if (acknowledged!==null) assert.ok(acknowledged && acknowledged>=failure.finished)
        if (!acknowledged && db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='proofs'").get()) {
          assert.ok(!db.prepare('SELECT run FROM proofs WHERE run=?').get(id),'Orphaned proof')
        }
        assert.ok(action==='ack'||(audit ? acknowledged : !acknowledged),'Wrong acknowledgement state')
        assert.ok(trustedKey()===pem,'Operator trust mismatch')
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
              WHERE site=? AND id=? AND status<>0 AND acknowledged IS NULL AND CURRENT_TIMESTAMP>=finished`).run(actor,site,id)
            assert.equal(result.changes,1,'No matching unacknowledged failure')
            db.exec('COMMIT')
            console.log(JSON.stringify({actor,failure,source,signature:signature.toString('base64')}))
          }
        }
      }
    }
  } finally { db.close() }
}
