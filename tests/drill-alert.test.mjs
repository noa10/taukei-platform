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
  const id=call(0,'start','a')
  const row=()=>JSON.parse(call(0,'list','a'))[0]
  assert.equal(row().finished,null)
  call(1,'ack','a',id,'early')
  call(0,'finish','a',id,'cut','37')
  call(1,'finish','a',id,'back','0')
  call(1,'ack','b',id,'wrong')
  assert.equal(row().acknowledged,null)
  call(0,'ack','a',id,'test-operator')
  call(1,'ack','a',id,'duplicate')
  const failure=row()
  assert.ok(failure.acknowledged)
  assert.equal(failure.actor,'test-operator')
  assert.equal(failure.status,37)
  const ok=call(0,'start','a')
  call(0,'finish','a',ok,'back','0')
  call(1,'ack','a',ok,'wrong')
  env.DRILL_ALERT_DB=dir
  call(1,'start','a')
})
