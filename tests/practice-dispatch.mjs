import {provisionRetention,retention} from '../scripts/practice-retention.mjs'
import {createServer} from 'node:net'
import {once} from 'node:events'
import {loopback} from '../scripts/receipt-connector.mjs'
import assert from 'node:assert/strict'
import {copyFileSync,readFileSync,writeFileSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
import {DatabaseSync} from 'node:sqlite'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {sendPractice,fencedPort,practiceSchema,practiceJobs,pairedAttempts,inspectionRecord} from '../scripts/practice-dispatch.mjs'
import {journal} from '../scripts/receipt-journal.mjs'

const [dir,requestId]=process.argv.slice(2)
const read=name=>JSON.parse(readFileSync(dir+'/'+name))
const sale=read('resp'), ticket=read('ticket')
const scope={authority:read("authority"),site:'central',shiftId:'morning',requestId}
const dispatch=read('claimed')
const attempts=pairedAttempts(dispatch)
const assertion={name:'AssertionError'}
assert.throws(()=>pairedAttempts({attempts:{...attempts,kitchen:attempts.receipt}}),/Hold pair for review/)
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
  assert.throws(()=>practiceJobs(scope,...pair),assertion)
}
const jobs=practiceJobs(scope,sale,ticket)
const producer=new DatabaseSync(dir+'/producer.db')
producer.exec(practiceSchema)
copyFileSync(dir+"/producer.db",dir+"/empty.db")
const race=()=>promisify(execFile)(process.execPath,['tests/practice-racer.mjs',dir,requestId,scope.site,scope.shiftId])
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
const retainedFile=dir+'/independent.db'
const storeId=provisionRetention(retainedFile)
let retained=retention(retainedFile,storeId)
let db=journal(file,{...recovery,create:true})
db.close()
for(const path of [file,recovery.anchor,recovery.witness])copyFileSync(path,path+'.initial')
db=journal(file,recovery)
for(const job of jobs){
  const route=job.kind??'receipt'
  const bytesAtAdmission=Buffer.from(job.kind?pair.kitchenBytes:pair.counterBytes)
  assert.equal(job.id,pair[route])
  assert.equal(route,job.kind?pair.kitchenRoute:pair.counterRoute)
  const claimed={...job,route,claimed_by:'clerk',attempt:attempts[route]}
  const record={requestId,shiftId:'morning',kind:route,target:job.id,attempt:attempts[route],orderNumber:sale.orderNumber}
  const consume=async body=>{
    const {stdout}=await promisify(execFile)('curl',['-q','-sS','--noproxy','*','--max-time','4',
      '--cacert',dir+'/ca.crt','--cert',dir+'/till.crt','--key',dir+'/till.key','-H','Host: pos.example.org',
      '-H','@'+dir+'/cashier','-H','Content-Type: application/json','--data-binary',JSON.stringify(body),
      '-w','%{http_code}','https://127.0.0.1:14351/api/v1/catalog/consume'])
    if(!stdout.endsWith('200'))throw Error('Fence '+stdout.slice(-3))
    return JSON.parse(stdout.slice(0,-3))
  }
  const sink={write:()=>assert.fail('unexpected bytes')}
  const revoke=value=>promisify(execFile)('psql',['-X','-v','ON_ERROR_STOP=1','-c','UPDATE station_devices SET revoked='+value+' WHERE print_enabled'])
  await revoke(true)
  await assert.rejects(fencedPort(sink,consume,record).write([]),/Fence 403/)
  await revoke(false)
  await assert.rejects(consume({...record,target:randomUUID()}),/Fence 409/)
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
  const send=()=>sendPractice(db,scope,dispatch,route,route,()=>loopback(server.address().port),
    async body=>{
      const decisions=await Promise.allSettled([consume(body),consume(body)])
      const accepted=decisions.filter(d=>d.status==='fulfilled')
      const denied=decisions.filter(d=>d.status==='rejected')
      assert.equal(accepted.length,1)
      assert.equal(denied.length,1)
      assert.equal(denied[0].reason.message,'Fence 409')
      console.log(route+' simultaneous consume 200/409')
      return accepted[0].value
    },()=>{throw Error('lost stop')},retained)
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
  const report=inspectionRecord(db,dispatch,route,scope)
  assert.throws(()=>inspectionRecord(db,{...dispatch,attempts:{receipt:attempts.kitchen,kitchen:attempts.receipt}},route,scope),/Hold for manual investigation/)
  for(const patch of [{shiftId:'night'},{orderNumber:'9999999'},{requestId:randomUUID()}]){
    assert.throws(()=>inspectionRecord(db,{...dispatch,sale:{...sale,...patch}},route,scope),assertion)
  }
  writeFileSync(dir+'/'+route+'.json',JSON.stringify(report))
  assert.equal(connections,1)
  await assert.rejects(fencedPort(sink,consume,record).write([]),/Fence 409/)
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

// Restore every local journal to before the first write. Simulate an API
// that lost both consume records and would authorize new attempt IDs.
retained.close()
retained=retention(retainedFile,storeId)
for(const path of [file,recovery.anchor,recovery.witness])copyFileSync(path+'.initial',path)
db=journal(file,recovery)
let approvals=0,writes=0
for(const kind of ['receipt','kitchen']){
  const restored={...dispatch,attempts:{receipt:randomUUID(),kitchen:randomUUID()}}
  await assert.rejects(sendPractice(db,scope,restored,kind,kind,
    async()=>({write(){writes++},close(){}}),
    async({attempt,target,kind})=>{approvals++;return {attempt,target,kind}},
    ()=>assert.fail(),retained),/Hold print for review/)
}
assert.equal(approvals,0)
assert.equal(writes,0)
db.close()
retained.close()
console.log('Full local rollback and simulated server reset held both slips before authorization')
