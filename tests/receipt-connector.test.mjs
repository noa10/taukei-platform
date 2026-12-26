import test from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {deliver,render,testPrinter} from '../scripts/receipt-connector.mjs'

const id=randomUUID()
const job={site:'a',id,attempt:randomUUID(),document:{channel:'counter',amountSen:1500,receipt:id}}
test('short test slip ends in a matching reference and feed with fixed cutter trailer',()=>{
  const bytes=render(job,'a')
  assert.equal(bytes.subarray(0,2).toString('hex'),'1b40')
  assert.equal(bytes.subarray(-7).toString('hex'),'1b64031d564200')
  const slip=bytes.subarray(2,-7).toString()
  assert.ok(slip.endsWith('END '+id.slice(-12)+'\n'))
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
    assert.throws(()=>journal(dir+'/test.db'),/ENOENT/)
    let db=journal(dir+'/test.db',{create:true})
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
      return {site:'a',id,stopped_at:new Date().toISOString()}
    },'a',id)
    if(failure==='write')await assert.rejects(resume(),/Review required/)
    else {
      await assert.rejects(db.stop(async()=>null,'a',id),/acknowledgement/)
      await resume()
    }
    assert.equal(db.read('a',id).state,failure==='write'?'writing':'paper-unverified')
    await assert.rejects(db.send(()=>assert.fail(),'a',randomUUID(),'fixture',()=>{}),/UNIQUE/)
    if(failure==='stop'){
      db.confirmPaper('a',id,'operator')
      assert.equal(db.read('a',id).state,'confirmed')
    }else assert.throws(()=>db.confirmPaper('a',id,'operator'))
    assert.equal(writes,1)
    db.close()
  })
}

test('status bytes before half-close are drained',async t=>{
  const {createServer}=await import('node:net')
  const {once}=await import('node:events')
  const {loopback}=await import('../scripts/receipt-connector.mjs')
  const server=createServer({allowHalfOpen:true},s=>{
    s.resume()
    s.on('end',()=>s.end(Buffer.from([1])))
  })
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>server.close())
  const port=await loopback(server.address().port)
  try{await port.write(render(job,'a'))}finally{await port.close()}
})
