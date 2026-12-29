import {DatabaseSync} from 'node:sqlite'
import {generateKeyPairSync,sign,createHash,randomUUID} from 'node:crypto'
import {writeFileSync,readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
import {promisify} from 'node:util'
import {execFile,spawnSync} from 'node:child_process'
import {mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import test from 'node:test'
import {notifyDrill} from '../scripts/telegram-drill.mjs'

test('Telegram sends only a persisted failed drill and checks the destination',{
  skip:process.platform==='win32' && 'Telegram drill alerts require POSIX file permissions'
},async t=>{
  const dir=mkdtempSync(join(tmpdir(),'telegram-drill-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const env={DRILL_ALERT_DB:join(dir,'db'),TAUKEI_DRILL_TELEGRAM_FILE:join(dir,'config')}
  const token='123:synthetic_test_token_only'
  writeFileSync(env.TAUKEI_DRILL_TELEGRAM_FILE,JSON.stringify({token,chatId:'123'}),{mode:0o600})
  const id=randomUUID()
  const db=new DatabaseSync(env.DRILL_ALERT_DB)
  db.exec('CREATE TABLE drills(site,id,phase,finished,status)')
  const insert=db.prepare("INSERT INTO drills VALUES('a',?,'cut-backup',CURRENT_TIMESTAMP,?)")
  insert.run(id,1)
  const success=randomUUID()
  insert.run(success,0)
  db.close()
  let calls=0
  const send=async(url,options)=>{
    calls++
    assert.equal(url,`https://api.telegram.org/bot${token}/sendMessage`)
    assert.equal(options.redirect,'error')
    const body=JSON.parse(options.body)
    assert.equal(body.chat_id,'123')
    assert.match(body.text,/TAUKEI TEST.*cut-backup/)
    assert.ok(body.text.includes(id))
    assert.ok(!body.text.includes(token))
    return Response.json({ok:true,result:{chat:{id:123},message_id:42}})
  }
  await assert.rejects(notifyDrill('b',id,env,send),/failure required/)
  await assert.rejects(notifyDrill('a',success,env,send),/failure required/)
  assert.equal(await notifyDrill('a',id,env,send),42)
  assert.equal(calls,1)
  await assert.rejects(notifyDrill('a',id,env,async()=>Response.json({
    ok:true,result:{chat:{id:321},message_id:42}
  })),/unconfirmed/)
})

test('local drill evidence survives restart and acknowledgement is scoped and single use', async t=>{
  const dir=mkdtempSync(join(tmpdir(),'drill-alert-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const env={...process.env,DRILL_ALERT_DB:join(dir,'alerts.sqlite')}
  function call(expected,...args){
    const result=spawnSync(process.execPath,['tests/drill-alert.mjs',...args],{env,encoding:'utf8'})
    assert.equal(result.status,expected,result.stderr)
    return result.stdout.trim()
  }
  const {privateKey,publicKey}=generateKeyPairSync('ed25519')
  const sig=join(dir,'signature')
  env.DRILL_OPERATOR_PUBLIC_KEY=join(dir,'operator.pem')
  writeFileSync(env.DRILL_OPERATOR_PUBLIC_KEY,publicKey.export({format:'pem',type:'spki'}))
  const producer=generateKeyPairSync('ed25519')
  env.DRILL_SOURCE_PUBLIC_KEY=join(dir,'source.pem')
  writeFileSync(env.DRILL_SOURCE_PUBLIC_KEY,producer.publicKey.export({format:'pem',type:'spki'}))
  const producerPath=env.DRILL_SOURCE_PUBLIC_KEY
  env.DRILL_SOURCE_PUBLIC_KEY=env.DRILL_OPERATOR_PUBLIC_KEY
  call(1,'start','a')
  env.DRILL_SOURCE_PUBLIC_KEY=producerPath
  const id=call(0,'start','a')
  const row=()=>JSON.parse(call(0,'list','a'))[0]
  assert.equal(row().finished,null)
  call(1,'ack','a',id,'early')
  call(0,'finish','a',id,'cut','37')
  call(1,'finish','a',id,'back','0')
  call(1,'ack','b',id,'wrong')
  assert.equal(row().acknowledged,null)
  const source=Buffer.from(call(0,'source','a',id)+'\n')
  writeFileSync(sig,sign(null,source,privateKey))
  call(1,'challenge','a',id,sig)
  writeFileSync(sig,sign(null,source,producer.privateKey))
  env.DRILL_SOURCE_PUBLIC_KEY=join(dir,'replacement.pem')
  const substitute=generateKeyPairSync('ed25519')
  writeFileSync(env.DRILL_SOURCE_PUBLIC_KEY,substitute.publicKey.export({format:'pem',type:'spki'}))
  writeFileSync(sig,sign(null,source,substitute.privateKey))
  call(1,'challenge','a',id,sig)
  env.DRILL_SOURCE_PUBLIC_KEY=producerPath
  writeFileSync(sig,sign(null,source,producer.privateKey))
  const challenge=Buffer.from(call(0,'challenge','a',id,sig)+'\n')
  const transfer=join(dir,'transfer.json')
  writeFileSync(transfer,challenge)
  const receiver={...env,DRILL_INBOX_DB:join(dir,'received.sqlite')}
  delete receiver.DRILL_ALERT_DB
  const delivery=await promisify(execFile)(process.execPath,
    ['tests/drill-alert.mjs','deliver','a',id,transfer],{env:receiver})
  assert.equal(delivery.stdout,'Delivered a '+id+'\n')
  const inspected=await promisify(execFile)(process.execPath,
    ['tests/drill-alert.mjs','inspect','a',id],{env:receiver,encoding:'buffer'})
  assert.deepEqual(inspected.stdout,challenge)
  assert.equal(row().acknowledged,null)
  writeFileSync(sig,sign(null,challenge,generateKeyPairSync('ed25519').privateKey))
  call(1,'ack','a',id,sig)
  writeFileSync(sig,sign(null,inspected.stdout,privateKey))
  call(1,'ack','b',id,sig)
  const connection = new DatabaseSync(env.DRILL_ALERT_DB)
  connection.exec("CREATE TRIGGER fail_ack BEFORE UPDATE OF acknowledged ON drills BEGIN SELECT RAISE(ABORT,'fault'); END")
  call(1,'ack','a',id,sig)
  assert.equal(row().acknowledged,null)
  assert.equal(connection.prepare("SELECT count(*) n FROM sqlite_master WHERE name='proofs'").get().n,0)
  connection.exec('DROP TRIGGER fail_ack')
  connection.exec('BEGIN IMMEDIATE')
  try {
    const blocked=spawnSync(process.execPath,['tests/drill-alert.mjs','ack','a',id,sig],{env,encoding:'utf8',timeout:10000})
    assert.equal(blocked.status,1)
    assert.match(blocked.stderr,/database is locked/)
  } finally { connection.exec('ROLLBACK') }
  connection.close()
  const acknowledge=()=>promisify(execFile)(process.execPath,['tests/drill-alert.mjs','ack','a',id,sig],{env})
  const [one,two]=await Promise.all([acknowledge(),acknowledge()])
  assert.equal(one.stdout,two.stdout)
  const receipt=one.stdout.trim()
  assert.equal(call(0,'ack','a',id,sig),receipt)
  const exported=join(dir,'receipt.json')
  writeFileSync(exported,receipt+'\n')
  call(0,'offline','a',id,exported)
  call(1,'offline','b',id,exported)
  writeFileSync(exported,receipt.slice(0,-1))
  call(1,'offline','a',id,exported)
  for (const patch of [{status:0},{extra:true},{finished:null},{phase:'other'}]) {
    const {actor,failure:original}=JSON.parse(receipt)
    const failure={...original,...patch}
    const signed=values=>Buffer.from(JSON.stringify(values)+'\n')
    const source=sign(null,signed(['taukei-drill-source-v1',actor,failure]),producer.privateKey).toString('base64')
    const signature=sign(null,signed(['taukei-drill-ack-v2',actor,failure,source]),privateKey).toString('base64')
    writeFileSync(exported,signed({actor,failure,source,signature}))
    call(1,'offline','a',id,exported)
  }
  writeFileSync(exported,receipt.replace('"status":37','"status":38')+'\n')
  call(1,'offline','a',id,exported)
  call(1,'ack','a',id,'duplicate')
  const failure=row()
  assert.ok(failure.acknowledged)
  assert.match(failure.actor,/^[a-f0-9]{64}$/)
  assert.equal(failure.status,37)
  const proof=JSON.parse(call(0,'verify','a',id))
  assert.equal(proof.actor,failure.actor)
  assert.equal(proof.failure.id,id)
  assert.equal(proof.signature,sign(null,challenge,privateKey).toString('base64'))
  call(1,'verify','b',id)
  const pinned=env.DRILL_OPERATOR_PUBLIC_KEY
  env.DRILL_OPERATOR_PUBLIC_KEY=join(dir,'wrong.pem')
  writeFileSync(env.DRILL_OPERATOR_PUBLIC_KEY,generateKeyPairSync('ed25519').publicKey.export({format:'pem',type:'spki'}))
  call(1,'verify','a',id)
  env.DRILL_OPERATOR_PUBLIC_KEY=pinned
  const db=new DatabaseSync(env.DRILL_ALERT_DB)
  db.exec('UPDATE drills SET acknowledged=NULL,actor=NULL')
  call(1,'ack','a',id,sig)
  db.prepare('UPDATE drills SET acknowledged=?,actor=?,status=7').run(failure.acknowledged,failure.actor)
  db.close()
  call(1,'verify','a',id)
  const ok=call(0,'start','a')
  call(0,'finish','a',ok,'back','0')
  call(1,'ack','a',ok,'wrong')
  env.DRILL_ALERT_DB=dir
  call(1,'start','a')
})

test('isolated receiver verifies signed alerts and persists one copy across retries', async t=>{
  const dir=mkdtempSync(join(tmpdir(),'inbox-'))
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const env={...process.env,DRILL_INBOX_DB:join(dir,'inbox.sqlite'),
    DRILL_SOURCE_PUBLIC_KEY:join(dir,'source.pem'),DRILL_OPERATOR_PUBLIC_KEY:join(dir,'operator.pem')}
  delete env.DRILL_ALERT_DB
  const producer=generateKeyPairSync('ed25519')
  const operator=generateKeyPairSync('ed25519')
  const publish=(path,key)=>writeFileSync(path,key.publicKey.export({format:'pem',type:'spki'}))
  publish(env.DRILL_SOURCE_PUBLIC_KEY,producer)
  publish(env.DRILL_OPERATOR_PUBLIC_KEY,operator)
  const actor=createHash('sha256').update(readFileSync(env.DRILL_OPERATOR_PUBLIC_KEY)).digest('hex')
  const id=randomUUID()
  const file=join(dir,'challenge')
  const deliver=(site='a')=>promisify(execFile)(process.execPath,
    ['tests/drill-alert.mjs','deliver',site,id,file],{env})
  function issue(status){
    const failure={id,site:'a',started:'2026-12-20 01:00:00',finished:'2026-12-20 01:00:02',phase:'cut',status}
    const payload=Buffer.from(JSON.stringify(['taukei-drill-source-v1',actor,failure])+'\n')
    const source=sign(null,payload,producer.privateKey).toString('base64')
    return JSON.stringify(['taukei-drill-ack-v2',actor,failure,source])+'\n'
  }
  const first=issue(37)
  writeFileSync(file,first)
  await assert.rejects(deliver('b'))
  const results=await Promise.all([deliver(),deliver()])
  assert.deepEqual(results.map(r=>r.stdout.split(' ')[0]).sort(),['Delivered','Duplicate'])
  publish(env.DRILL_SOURCE_PUBLIC_KEY,generateKeyPairSync('ed25519'))
  await assert.rejects(deliver(),/Invalid alert source/)
  publish(env.DRILL_SOURCE_PUBLIC_KEY,producer)
  writeFileSync(file,issue(38))
  await assert.rejects(deliver(),/Conflicting delivery/)
  const inspect=(site)=>promisify(execFile)(process.execPath,
    ['tests/drill-alert.mjs','inspect',site,id],{env})
  await assert.rejects(inspect('b'),/Missing delivery/)
  const db=new DatabaseSync(env.DRILL_INBOX_DB)
  try { assert.deepEqual(db.prepare('SELECT challenge FROM inbox').all().map(r=>r.challenge),[first]) }
  finally { db.close() }
  const corrupt=new DatabaseSync(env.DRILL_INBOX_DB)
  try { corrupt.prepare('UPDATE inbox SET challenge=?').run(first.replace('"status":37','"status":39')) }
  finally { corrupt.close() }
  await assert.rejects(inspect('a'),error=>error.stdout==='' && /Invalid alert source/.test(error.stderr))
})
