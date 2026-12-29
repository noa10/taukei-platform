import {request} from 'node:https'
import {readFileSync as read,writeFileSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
import assert from 'node:assert/strict'
import {token} from '../scripts/token.mjs'
const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const load=file=>read(KEY_DIR+'/'+file)
let session
async function call(role,action,data={},status=201){
  const guest=role==='guest'
  const headers=guest?{'X-Table-Session':session}:{Authorization:'Bearer '+token(JWT_KEY,SITE,'staff-'+role+'-a',role==='cashier'?6:2)}
  const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/table-lab/'+(guest?'guest':'staff'),{
    ca:load('ca.crt'),key:load('other.key'),cert:load('other.crt'),agent:false,
    method:'POST',headers:{...headers,'Content-Type':'application/json'}})
  const response=new Promise((resolve,reject)=>req.on('response',resolve).on('error',reject))
  req.end(JSON.stringify({...data,action}))
  const res=await response
  if(status===null){
    assert.equal(action,'settle')
    res.destroy()
    return res.statusCode
  }
  if(status==='lose-stop'){
    assert.equal(process.argv[2],'--crash-after-stop')
    assert.equal(action,'stop')
    assert.equal(res.statusCode,201)
    res.destroy()
    await new Promise((resolve,reject)=>process.send('stop-201',e=>e?reject(e):resolve()))
    // Stay alive until the parent terminates us, even with no other handles.
    await new Promise(()=>setInterval(()=>{},60000))
  }
  let text=''
  for await(const chunk of res)text+=chunk
  const body=JSON.parse(text)
  if(status==='race')return {status:res.statusCode,body}
  assert.equal(res.statusCode,status,role+' '+action+' '+res.statusCode+' '+body.code)
  return body
}
// Kill only the disposable connector child, after the actual stop committed.
if(process.argv[2]==='--crash-after-stop'){
  const {journal}=await import('../scripts/receipt-journal.mjs')
  const {loopback}=await import('../scripts/receipt-connector.mjs')
  const store=journal(KEY_DIR+'/dispatch.sqlite',{create:true})
  await store.send((op,data)=>call('manager',op,data,op==='stop'?'lose-stop':201),
    SITE,process.argv[3],'fixture',()=>loopback(Number(process.argv[4])))
  throw Error('Expected connector crash')
}
await call('cashier','view',{},403)
const menu=await call('manager','view')
await call('manager','save',{...menu.menu[0],revision:1})
session=(await call('manager','assign',{table:5,previous:null})).token
await call('guest','bills',{},403)
await call('guest','quote',{revision:1},409)
const orders=[[4,'nasi',[0],6000],[3,'teh',[],1500],[1,'cendol',[],1000]]
for(const [quantity,id,options,total] of orders){
  const earlier=(await call('cashier','bills')).bills[0]
  const d={revision:2,lines:[{id,quantity,options}],total,key:randomUUID()}
  const result=await call('guest','submit',d)
  if(earlier)await call('cashier','settle',{...earlier,key:randomUUID()},409)
  assert.deepEqual(await call('guest' ,'submit',d),result)
  await call('guest','submit',{...d,total:0},409)
}
assert.equal((await call('kitchen','kitchen')).tickets.length,3)
await call('kitchen','advance',{number:1,stage:'Received'})
assert.equal((await call('kitchen','kitchen')).tickets[0].stage,'Preparing')
await call('kitchen','advance',{number:1,stage:'Preparing'})
assert.equal((await call('kitchen','kitchen')).tickets[0].stage,'Ready')
await call('manager','assign',{generation:1,previous:session,table:5})
await call('guest','view',{},403)
const [bill]=(await call('cashier','bills')).bills
assert.equal(bill.total,8500)
assert.deepEqual(bill.amounts,[6000,1500,1000])
const sale={...bill,key:randomUUID()}
await call('cashier','settle',{...sale,amounts:[1500,6000,1000]},409)
await call('cashier','settle',{...sale,numbers:[1]},409)
// Drop the winning response after the server processes it. Recover from
// the original key and require the other key to conflict.
const attempts=[sale,{...sale,key:randomUUID()}]
const statuses=await Promise.all(attempts.map(d=>call('cashier','settle',d,null)))
assert.deepEqual([...statuses].sort(),[201,409])
const winner=attempts[statuses.indexOf(201)]
if(process.argv[2])writeFileSync(process.argv[2],JSON.stringify({
  site:SITE,number:2,channel:'web',amount:8500,attempt:winner.key
}),{flag:'wx',mode:0o600})
const a=await call('cashier','settle',winner)
assert.equal(a.allocations.length,3)
assert.deepEqual(a.allocations.map(l=>l.amount),[6000,1500,1000])
assert.equal(new Set(a.allocations.map(l=>l.receipt)).size,3)
assert.deepEqual(await call('cashier','settle',winner),a)
await call('cashier','settle',{...sale,key:randomUUID()},409)
assert.equal((await call('cashier','bills')).bills.length,0)
console.log(SITE,'Table 5 duplicate, rotation, grouped settlement and receipts passed')
const jobs=await call('manager','jobs')
assert.equal(jobs.length,4)
assert.equal(jobs.reduce((sum,j)=>sum+j.document.amountSen,0),10000)
assert.equal(jobs.filter(j=>j.document.channel==='counter').length,1)
for(const line of a.allocations)assert.ok(jobs.some(j=>j.id===line.receipt&&j.document.amountSen===line.amount))
const counter=jobs.find(j=>j.document.channel==='counter')
if(SITE==='a' && process.env.SHIFT_BRIDGE){
  assert.equal(read(process.env.SHIFT_BRIDGE+'/receipt','utf8').trim(),counter.id)
  console.log('Flutter receipt matched counter job')
}
const source=jobs.find(j=>j.id!==counter.id)
const target=source.id
const copy={target,requestId:randomUUID(),reason:'Synthetic paper jam'}
await call('cashier','jobs',{},403)
await call('kitchen','claim',{target},403)
await call('manager','reprint',copy,409)
const results=await Promise.all([1,2].map(()=>call('manager','claim',{target},'race')))
const claims=results.map(r=>r.status)
const requestId=results.find(r=>r.status===201).body.attempt
assert.ok(requestId)
assert.ok((await call('manager','jobs')).every(j=>!('attempt' in j)))
assert.deepEqual(claims.sort(),[201,409])
await call('cashier','reprint',copy,403)
await call('manager','reprint',copy,409)
await call('manager','stop',{target,requestId:randomUUID()},409)
const stopped=await call('manager','stop',{target,requestId})
assert.deepEqual(await call('manager','stop',{target,requestId}),stopped)
await call('manager','stop',{target},409)
const paymentsBeforeCopy=(await call('cashier','bills')).payments
const [first,replayed]=await Promise.all([
  call('manager','reprint',copy),
  call('manager','reprint',copy)
])
assert.deepEqual(replayed,first)
assert.equal(first.id,copy.requestId)
assert.equal(first.reason,copy.reason)
await call('manager','reprint',{...copy,requestId:randomUUID()},409)
assert.equal(first.actor,'staff-manager-a')
assert.equal(first.original,target)
assert.deepEqual(first.document,source.document)
assert.deepEqual(await call('manager','reprint',copy),first)
await call('manager','reprint',{...copy,reason:'Another reason'},409)
assert.equal((await call('manager','jobs')).length,5)
assert.deepEqual((await call('cashier','bills')).payments,[a])
console.log(SITE,'four originals, one audited copy, Ready and RM100 passed')

const {deliver,loopback,render,managerSession}=await import('../scripts/receipt-connector.mjs')
const {createServer}=await import('node:net')
const {once}=await import('node:events')
const {mkdtempSync,rmSync}=await import('node:fs')
const dir=mkdtempSync(KEY_DIR+'/manager-')
let manager
try {
  for(const file of ['other.crt','other.key','ca.crt'])
    writeFileSync(dir+'/'+file.replace('other','till'),load(file),{mode:0o600})
  writeFileSync(dir+'/manager.token',token(JWT_KEY,SITE,'staff-manager-a',2),{mode:0o600})
  manager=await managerSession(SITE,Number(API_PORT),dir)
} finally {rmSync(dir,{recursive:true})}
const chunks=[]
let received
const complete=new Promise(resolve=>{received=resolve})
const printer=createServer(socket=>socket.setTimeout(10000,()=>socket.destroy()).on('data',bytes=>chunks.push(bytes)).on('end',received))
printer.listen(0,'127.0.0.1')
await once(printer,'listening')
try {
  async function boundedEnd(end){
    let timer
    try {
      await Promise.race([end,new Promise((_,reject)=>{
        timer=setTimeout(()=>reject(Error('Loopback socket did not end')),10000)
      })])
    } finally {clearTimeout(timer)}
  }
  const {journal}=await import('../scripts/receipt-journal.mjs')
  const path=KEY_DIR+'/dispatch.sqlite'
  const {fork}=await import('node:child_process')
  const {fileURLToPath}=await import('node:url')
  let connections=0
  printer.on('connection',()=>connections++)
  const child=fork(fileURLToPath(import.meta.url),
    ['--crash-after-stop',counter.id,String(printer.address().port)],{execArgv:[]})
  let observed, forced=false, expired=false
  child.once('message',value=>{
    observed=value
    if(value==='stop-201' && !expired && child.exitCode===null && child.signalCode===null){
      forced=child.kill('SIGKILL')
    }
  })
  const deadline=setTimeout(()=>{
    expired=true
    child.kill('SIGKILL')
  },30000)
  try {
    const [code,signal]=await once(child,'exit',{signal:AbortSignal.timeout(35000)})
    assert.equal(expired,false,'Child watchdog fired')
    assert.equal(observed,'stop-201')
    assert.equal(forced,true,'Parent did not terminate the live child')
    assert.equal(signal,'SIGKILL')
    assert.equal(code,null)
  } finally {
    clearTimeout(deadline)
    if(child.exitCode===null && child.signalCode===null){
      if(child.connected)child.disconnect()
      child.unref()
      child.kill('SIGKILL')
    }
  }
  const store=journal(path)
  try {
    assert.equal(store.read(SITE,counter.id).state,'closed')
    const lookup=async()=>(await call('manager','jobs')).find(j=>j.id===counter.id)
    const committed=await lookup()
    assert.ok(committed.stopped_at)
    await assert.rejects(store.send(()=>assert.fail(),SITE,counter.id,'fixture',()=>assert.fail()),/UNIQUE/)
    await store.stop(manager,SITE,counter.id)
    assert.equal(store.read(SITE,counter.id).state,'paper-unverified')
    assert.deepEqual(await lookup(),committed)
    await boundedEnd(complete)
    assert.equal(connections,1)
    console.log(SITE,'lost stop body recovered after reopen with one connection')
  } finally {store.close()}
  await assert.rejects(manager('stop',{target:counter.id,requestId:randomUUID()}))
  assert.deepEqual(Buffer.concat(chunks),render(counter,SITE))
  assert.match(Buffer.concat(chunks).toString(),/ORIGINAL/)
  const copyBytes=[]
  await deliver(manager,SITE,first.id,async()=>({write(bytes){copyBytes.push(bytes)},close(){}}))
  assert.equal(copyBytes.length,1)
  assert.deepEqual(copyBytes[0],render(first,SITE))
  assert.match(copyBytes[0].toString(),/REPRINT/)
  assert.ok(copyBytes[0].toString().includes('END '+target.slice(-12)+'\n'))
  await call('manager','reprint',{...copy,target:first.id,requestId:randomUUID()},409)
  const copies=(await call('manager','jobs')).filter(job=>job.original===target)
  assert.equal(copies.length,1)
  const [audit]=copies
  assert.equal(audit.id,copy.requestId)
  assert.equal(audit.reason,copy.reason)
  assert.equal(audit.actor,first.actor)
  assert.ok(audit.stopped_at)
  assert.deepEqual((await call('cashier','bills')).payments,paymentsBeforeCopy)
  console.log(SITE,'concurrent reprint retries produced one audited copy and preserved payments')
  await call('manager','claim',{target:first.id},409)
  await call('manager','claim',{target:counter.id},409)
  const uncertain=jobs.find(j=>j.id!==target && j.id!==counter.id).id
  const prefix=[]
  let finish
  const partialEnd=new Promise(resolve=>{finish=resolve})
  const partial=createServer(socket=>socket.setTimeout(10000,()=>socket.destroy()).on('data',bytes=>prefix.push(bytes)).on('end',finish))
  partial.listen(0,'127.0.0.1')
  await once(partial,'listening')
  try {
    await assert.rejects(deliver(manager,SITE,uncertain,async()=>({
    async write(bytes){
      const p=await loopback(partial.address().port)
      try{await p.write(bytes.subarray(0,12))}finally{await p.close()}
      throw Error('partial output')
    },close(){}
    })),/partial output/)
    await boundedEnd(partialEnd)
    assert.equal(Buffer.concat(prefix).length,12)
    assert.equal(connections,1)
  } finally {partial.close()}
  await call('manager','claim',{target:uncertain},409)
  await call('manager','reprint',{...copy,target:uncertain,requestId:randomUUID()},409)
  assert.equal((await call('manager','jobs')).find(j=>j.id===uncertain).stopped_at,null)
  assert.deepEqual((await call('cashier','bills')).payments,[a])
  console.log(SITE,'manager connector, one copy and partial delivery hold passed')
} finally {printer.close()}
