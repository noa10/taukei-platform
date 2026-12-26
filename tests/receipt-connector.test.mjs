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
