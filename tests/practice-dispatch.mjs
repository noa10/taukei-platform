import {createServer} from 'node:net'
import {once} from 'node:events'
import {loopback} from '../scripts/receipt-connector.mjs'
import assert from 'node:assert/strict'
import {copyFileSync,readFileSync,writeFileSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
import {DatabaseSync} from 'node:sqlite'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {practiceSchema,practiceJobs,pairedAttempts,inspectionRecord} from '../scripts/practice-dispatch.mjs'
import {journal} from '../scripts/receipt-journal.mjs'

const [dir,requestId]=process.argv.slice(2)
const read=name=>JSON.parse(readFileSync(dir+'/'+name))
const sale=read('resp'), ticket=read('ticket')
const scope={authority:read("authority"),site:'central',shiftId:'morning',requestId}
const dispatch=read('claimed')
const attempts=pairedAttempts(dispatch)
assert.throws(()=>pairedAttempts({attempts:{...attempts,kitchen:attempts.receipt}}))
const {attempts:_,...payload}=dispatch
assert.deepEqual(payload,{installationId:scope.site,sale,ticket})
console.log('Claimed pair matched independent kitchen and receipt reads')
const other=randomUUID()
for(const mutate of [
  s=>s.receiptId=other,(s,t)=>t.eventId=other,s=>s.saleId=other,(s,t)=>t.createdAt="stale",
  (s,t)=>t.orderId=other,(s,t)=>t.orderNumber='9999999',(s,t)=>t.revision++,
  (s,t)=>t.items[0].modifiers=[], (s,t)=>t.items[0].quantity++,
  s=>s.changeSen++,s=>s.totalSen++,s=>s.practice=false,s=>s.requestId=other,
  s=>s.shiftId='night',s=>s.outletId='other',s=>s.lines[0].lineTotalSen++
]){
  const pair=structuredClone([sale,ticket])
  mutate(...pair)
  assert.throws(()=>practiceJobs(scope,...pair))
}
const jobs=practiceJobs(scope,sale,ticket)
const producer=new DatabaseSync(dir+'/producer.db')
producer.exec(practiceSchema)
copyFileSync(dir+"/producer.db",dir+"/empty.db")
const race=()=>promisify(execFile)(process.execPath,['tests/practice-racer.mjs',dir,requestId])
const results=await Promise.all([race(),race()])
assert.deepEqual(results.map(r=>r.stdout.trim()).sort(),['admitted','held'])
const [pair]=producer.prepare('SELECT * FROM pairs').all()
assert.equal(pair.request,requestId)
producer.close()
console.log('Two producer processes, one atomic pair')
const ref=sale.receiptId.slice(-12)
const golden=lines=>Buffer.concat([Buffer.from([27,64]),Buffer.from(lines.join('\n')+'\n'),Buffer.from([27,100,3,29,86,66,0])])
assert.deepEqual(Buffer.from(pair.counterBytes),golden(['TAUKEI TEST T53','ORIGINAL','NOT A SALE','COUNTER','RM 13.00','REF '+ref,'NO PAYMENT DUE','END '+ref]))
assert.deepEqual(Buffer.from(pair.kitchenBytes),golden(['KITCHEN TEST - DO NOT PREPARE','ORDER '+sale.orderNumber,'2 x Rice','  + Egg','END TEST '+sale.orderNumber]))
const file=dir+'/paired.db'
const recovery={witness:dir+'/paired-mirror.db',anchor:dir+'/paired-generation.db'}
let db=journal(file,{...recovery,create:true})
for(const job of jobs){
  const route=job.kind??'receipt'
  const bytesAtAdmission=Buffer.from(job.kind?pair.kitchenBytes:pair.counterBytes)
  assert.equal(job.id,pair[route])
  assert.equal(route,job.kind?pair.kitchenRoute:pair.counterRoute)
  const claimed={...job,route,claimed_by:'test',attempt:attempts[route]}
  const chunks=[]
  let connections=0
  let ended
  const received=new Promise(resolve=>{ended=resolve})
  const server=createServer(socket=>{
    connections++
    socket.once('end',ended)
    socket.setTimeout(5000,()=>socket.destroy())
    socket.on('data',chunk=>chunks.push(chunk))
  })
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  const send=()=>db.send(async op=>{
    if(op==='claim')return claimed
    throw Error('lost stop')
  },scope.site,job.id,route,()=>loopback(server.address().port),job.kind)
  try{
    await assert.rejects(send(),/lost stop/)
    // Local socket close may precede the server accepting the connection.
    await Promise.race([received,new Promise((_,reject)=>{
      setTimeout(()=>reject(Error('Missing printer EOF')),6000).unref()
    })])
  }finally{
    await new Promise(resolve=>server.close(resolve))
  }
  assert.deepEqual(Buffer.concat(chunks),bytesAtAdmission)
  assert.deepEqual(bytesAtAdmission,Buffer.from(db.read(scope.site,job.id).slip))
  db.close()
  db=journal(file,recovery)
  await assert.rejects(send(),/UNIQUE/)
  await db.stop(async()=>({...claimed,stopped_at:new Date().toISOString()}),scope.site,job.id)
  assert.equal(db.read(scope.site,job.id).state,'paper-unverified')
  const record=inspectionRecord(db,dispatch,route)
  assert.throws(()=>inspectionRecord(db,{...dispatch,attempts:{receipt:attempts.kitchen,kitchen:attempts.receipt}},route))
  writeFileSync(dir+'/'+route+'.json',JSON.stringify(record))
  assert.equal(connections,1)
}
db.close()
// Roll back the producer only. The output boundary retains independent history.
copyFileSync(dir+'/empty.db',dir+'/producer.db')
assert.equal((await race()).stdout.trim(),'admitted')
db=journal(file,recovery)
for(const job of jobs){
  const route=job.kind??'receipt'
  await assert.rejects(db.send(()=>assert.fail(),scope.site,job.id,route,()=>assert.fail(),job.kind),/UNIQUE/)
}
db.close()
console.log('Golden bytes matched, restored producer blocked by retained sink')
console.log('Paired practice sale verified, 16 mixed or invalid cases refused, two single writes across reopen')
