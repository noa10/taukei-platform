import test from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {deliver,render,testPrinter} from '../scripts/receipt-connector.mjs'

const id=randomUUID()
const job={claimed_by:'manager',site:'a',id,attempt:randomUUID(),document:{channel:'counter',amountSen:1500,receipt:id}}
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
      return action==='stop'?{...job,stopped_at:new Date().toISOString()}:job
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
      return {...job,stopped_at:new Date().toISOString()}
    },'a',id)
    if(failure==='write')await assert.rejects(resume(),/Review required/)
    else {
      await assert.rejects(db.stop(async()=>null,'a',id),/acknowledgement/)
      await assert.rejects(db.stop(async()=>({...job,claimed_by:'other',stopped_at:new Date().toISOString()}),'a',id),/acknowledgement/)
      assert.equal(db.read('a',id).state,'closed')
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

test('altered route ownership and missing inspections block reopen',async t=>{
  const {DatabaseSync}=await import('node:sqlite')
  const dir=mkdtempSync(tmpdir()+'/shape-')
  t.after(()=>rmSync(dir,{recursive:true}))
  for(const change of ["DROP INDEX route_owner; CREATE UNIQUE INDEX route_owner ON attempts(target) WHERE state IN ('claiming','writing','closed','paper-unverified')","DROP TABLE inspections"]){
    const file=dir+'/'+randomUUID()
    journal(file,{create:true}).close()
    const db=new DatabaseSync(file)
    try{db.exec(change)}finally{db.close()}
    assert.throws(()=>journal(file),/supervised/)
  }
})

test('stop needs the claimed attempt and timestamp',async()=>{
  for(const proof of [{...job,stopped_at:null},{...job,attempt:randomUUID(),stopped_at:new Date().toISOString()}]){
    await assert.rejects(deliver(async op=>op==='claim'?job:proof,'a',id,
      async()=>({write(){},close(){}})),/acknowledgement/)
  }
})

test('reset between connection and write rejects without process exit',async t=>{
  const {createServer}=await import('node:net')
  const {once}=await import('node:events')
  const {loopback}=await import('../scripts/receipt-connector.mjs')
  const server=createServer()
  const accepted=once(server,'connection')
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>server.close())
  const port=await loopback(server.address().port)
  const [peer]=await accepted
  peer.resetAndDestroy()
  await new Promise(resolve=>setTimeout(resolve,100))
  await assert.rejects(port.write(render(job,'a')))
  await port.close().catch(()=>{})
})

test('a cleanly closed populated v53 journal in default mode stays fenced and byte-identical',async t=>{
  const {DatabaseSync}=await import('node:sqlite')
  const {readFileSync}=await import('node:fs')
  const dir=mkdtempSync(tmpdir()+'/legacy-')
  t.after(()=>rmSync(dir,{recursive:true}))
  const file=dir+'/dispatch.sqlite'
  const legacy=new DatabaseSync(file)
  try{
    legacy.exec(`PRAGMA user_version=53;
      CREATE TABLE inspections(site TEXT,target TEXT,operator TEXT,checked INTEGER,PRIMARY KEY(site,target));
      CREATE TABLE attempts(site TEXT,target TEXT,route TEXT NOT NULL,state TEXT NOT NULL,
        attempt TEXT,slip BLOB,PRIMARY KEY(site,target)) STRICT;
      CREATE UNIQUE INDEX route_owner ON attempts(route)
        WHERE state IN ('claiming','writing','closed','paper-unverified');`)
    legacy.prepare("INSERT INTO attempts VALUES('a',?,'counter','closed',?,?)")
      .run(id,job.attempt,render(job,'a'))
  }finally{legacy.close()}
  const before=readFileSync(file)
  assert.throws(()=>journal(file),/supervised/)
  assert.throws(()=>journal(file,{create:true}),{code:'EEXIST'})
  assert.deepEqual(readFileSync(file),before)
})

for(const fault of ['write','stop','reroute','wrong-order']){
  test('kitchen journal holds '+fault+' across reopen',async t=>{
    const dir=mkdtempSync(tmpdir()+'/ticket-')
    t.after(()=>rmSync(dir,{recursive:true}))
    const path=dir+'/jobs.db'
    let db=journal(path,{create:true})
    const kitchen={...job,kind:'kitchen',route:fault==='reroute'?'other':'line1',
      document:{schemaVersion:1,type:'order.updated',stage:'queued',revision:1,
        orderId:fault==='wrong-order'?randomUUID():id,orderNumber:'45',
        items:[{name:'Rice',quantity:2,modifiers:['Egg']}]}}
    let writes=0
    const send=()=>db.send(async op=>{
      if(op==='stop')throw Error('lost acknowledgement')
      return kitchen
    },'a',id,'line1',async()=>({
      write(bytes){
        writes++
        assert.deepEqual(Buffer.from(db.read('a',id).slip),bytes)
        assert.match(bytes.toString(),/2 x Rice\n  \+ Egg/)
        if(fault==='write')throw Error('partial')
      },close(){}
    }),'kitchen')
    await assert.rejects(send())
    db.close()
    db=journal(path)
    await assert.rejects(send(),/UNIQUE/)
    await assert.rejects(db.send(()=>assert.fail(),'a',randomUUID(),'line1',()=>{},'kitchen'),/UNIQUE/)
    if(fault==='stop'){
      await db.stop(async()=>({...kitchen,stopped_at:new Date().toISOString()}),'a',id)
      db.confirmPaper('a',id,'witness')
      assert.equal(db.read('a',id).state,'confirmed')
    }else{
      assert.equal(db.read('a',id).state,fault==='write'?'writing':'claiming')
      assert.throws(()=>db.confirmPaper('a',id,'witness'))
    }
    assert.equal(writes,['write','stop'].includes(fault)?1:0)
    db.close()
  })
}

import {lanStation} from '../scripts/lan-station.mjs'
test('LAN restart recovers a stop only on the original printer and never redials',async t=>{
  const dir=mkdtempSync(tmpdir()+'/printer-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/print.db'
  const ip='192.168.0.99'
  const db=journal(file,{create:true})
  await assert.rejects(db.send(async op=>{
    if(op==='claim')return job
    throw Error('lost stop')
  },'a',id,ip+':9100',async()=>({write(){},close(){}})),/lost stop/)
  db.close()
  for(const bad of ['localhost','192.168.0.0','192.168.1.255','192.168.1.2;echo']){
    assert.throws(()=>lanStation(file,'a',bad))
  }
  const wrong=lanStation(file,'a','192.168.0.98')
  assert.throws(()=>wrong.status(id),/mismatch/)
  wrong.close()
  const port=lanStation(file,'a',ip)
  const events=[]
  const call=async op=>{events.push(op);return {...job,stopped_at:new Date().toISOString()}}
  assert.equal(await port.recover(call,id),'paper-unverified')
  assert.equal(await port.recover(call,id),'paper-unverified')
  await assert.rejects(port.send(call,id),/UNIQUE/)
  port.confirm(id,'operator')
  assert.equal(port.status(id),'confirmed')
  assert.deepEqual(events,['stop'])
  port.close()
})
