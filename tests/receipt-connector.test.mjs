import test from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {deliver,render,testPrinter} from '../scripts/receipt-connector.mjs'

const id=randomUUID()
const job={site:'a',id,attempt:randomUUID(),document:{channel:'counter',amountSen:1500,receipt:id}}
test('short test slip ends in a matching reference and feed without controls',()=>{
  const slip=render(job,'a').toString()
  assert.ok(slip.endsWith('END '+id.slice(-12)+'\n'.repeat(10)))
  assert.ok(slip.split('\n').every(line=>/^[ -~]{0,24}$/.test(line)))
  assert.throws(()=>render(job,'b'))
  assert.throws(()=>render({...job,document:{...job.document,channel:'web\x1b'}},'a'))
  assert.throws(()=>testPrinter('localhost'))
})
for(const failure of ['claim','connect','write','close','stop','none']){
  test('single attempt, failure at '+failure,async()=>{
    const events=[]
    function step(value){
      events.push(value)
      if(failure===value)throw Error(value)
    }
    const run=deliver(async(action,data)=>{
      if(action==='stop')assert.equal(data.requestId,job.attempt)
      step(action)
      return job
    },'a',id,async()=>{
      step('connect')
      return {write(){step('write')},close(){step('close')}}
    })
    if(failure==='none')assert.equal((await run).state,'paper-unverified')
    else await assert.rejects(run,{message:failure})
    const all=['claim','connect','write','close','stop']
    assert.deepEqual(events,all.slice(0,failure==='none'?5:failure==='write'?4:all.indexOf(failure)+1))
  })
}

import {journal} from '../scripts/receipt-journal.mjs'
import {mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
for(const failure of ['write','stop']){
  test('reopen journal after '+failure+' without another write',async t=>{
    const dir=mkdtempSync(tmpdir()+'/slip-')
    t.after(()=>rmSync(dir,{recursive:true}))
    let db=journal(dir+'/test.db')
    let writes=0
    const send=()=>db.send(async op=>{
      if(op==='stop')throw Error('lost acknowledgement')
      return job
    },'a',id,'fixture',async()=>({
      write(){writes++;if(failure==='write')throw Error('partial')},close(){}
    }))
    await assert.rejects(send(),/partial|lost acknowledgement/)
    db.close()
    db=journal(dir+'/test.db')
    await assert.rejects(send(),/UNIQUE/)
    await assert.rejects(db.send(()=>assert.fail('second claim'),'a',randomUUID(),'fixture',()=>{}),/UNIQUE/)
    const resume=()=>db.stop(async(op,data)=>{
      assert.equal(op,'stop')
      assert.equal(data.requestId,job.attempt)
    },'a',id)
    if(failure==='write')await assert.rejects(resume(),/Review required/)
    else await resume()
    assert.equal(db.read('a',id).state,failure==='write'?'writing':'paper-unverified')
    assert.equal(writes,1)
    db.close()
  })
}
