import {generateKeyPairSync,sign} from 'node:crypto'
import {writeFileSync} from 'node:fs'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import test from 'node:test'

test('local drill evidence survives restart and acknowledgement is scoped and single use', t=>{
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
  const id=call(0,'start','a')
  const row=()=>JSON.parse(call(0,'list','a'))[0]
  assert.equal(row().finished,null)
  call(1,'ack','a',id,'early')
  call(0,'finish','a',id,'cut','37')
  call(1,'finish','a',id,'back','0')
  call(1,'ack','b',id,'wrong')
  assert.equal(row().acknowledged,null)
  const challenge=Buffer.from(call(0,'challenge','a',id)+'\n')
  writeFileSync(sig,sign(null,challenge,generateKeyPairSync('ed25519').privateKey))
  call(1,'ack','a',id,sig)
  writeFileSync(sig,sign(null,challenge,privateKey))
  call(1,'ack','b',id,sig)
  call(0,'ack','a',id,sig)
  call(1,'ack','a',id,sig)
  call(1,'ack','a',id,'duplicate')
  const failure=row()
  assert.ok(failure.acknowledged)
  assert.match(failure.actor,/^[a-f0-9]{64}$/)
  assert.equal(failure.status,37)
  const ok=call(0,'start','a')
  call(0,'finish','a',ok,'back','0')
  call(1,'ack','a',ok,'wrong')
  env.DRILL_ALERT_DB=dir
  call(1,'start','a')
})
