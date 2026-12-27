import test from 'node:test'
import assert from 'node:assert/strict'
import {opening,closing} from './pilot-rehearsal.mjs'

const scope={outlet:'fixture-a',shift:'fixture-day',commit:'a'.repeat(40)}
const people={operator:'fixture-cashier',witness:'fixture-supervisor'}
const proof=kind=>({...scope,kind,evidence:'fixture-'+kind.toLowerCase()})
const device=name=>({model:'fixture-'+name,build:'fixture-v1',tested:true})
const start={
  ...scope,...people,window:{start:1,stop:10},now:2,approver:'fixture-owner',review:proof('approved-review'),authorization:proof('approved-shift'),
  prerequisites:['funding','signed-builds','TK-021','TK-022','TK-023','TK-024'].map(proof),
  staff:[{id:people.operator,training:'fixture-drill',active:true}],
  devices:{till:device('phone'),printer:device('printer'),kitchen:device('screen')},
  fallback:{book:'fixture-book',first:1,last:20},
  rollback:'fixture-lead',incident:'fixture-support',floatSen:20000,countedSen:20000
}
const {window,operator,witness,approver,devices,floatSen,fallback,staff}=start
start.authorization.scope=structuredClone({window,operator,witness,approver,devices,floatSen,fallback,staff})
const finish={
  ...scope,...people,
  sales:[{id:'fixture-table',tender:'cash',channel:'web',amount:8500},{id:'fixture-till',tender:'cash',channel:'counter',amount:1500}],
  movements:[],countSen:30000,unresolved:[],exceptions:[],reconciliation:'fixture-signed',
  csv:'openingSen,webSen,counterSen,cashSalesSen,movementSen,expectedSen,countedSen,varianceSen,state\r\n20000,8500,1500,10000,0,30000,30000,0,balanced\r\n'
}
const witnessed=record=>({...record,snapshot:structuredClone(record)})
test('synthetic RM100 shift and recorded withdrawal',()=>{
  assert.equal(opening(start),'READY_FOR_INDEPENDENT_REVIEW')
  assert.equal(closing(start,witnessed(finish)),'READY_FOR_INDEPENDENT_REVIEW')
  closing(start,witnessed({...finish,movements:[{id:'fixture-out',amount:-500,reason:'fixture-drop'}],
    countSen:29500,csv:finish.csv.replace('0,30000,30000,','-500,29500,29500,')}))
})
for(const field of Object.keys(start)) test('missing opening '+field,()=>{
  const record=structuredClone(start)
  delete record[field]
  assert.throws(()=>opening(record))
})
for(const [name,mutate] of Object.entries({
  expired:r=>r.now=10,
  early:r=>r.now=0,
  selfApproval:r=>r.approver=r.operator,
  revoked:r=>r.staff[0].active=false,
  replacedTill:r=>r.devices.till.build='fixture-v2',
  staleReview:r=>r.review.commit='b'.repeat(40),
  foreignApproval:r=>r.authorization.outlet='fixture-b',
  wrongShift:r=>r.authorization.shift='fixture-evening',
  absentFallback:r=>r.prerequisites.pop(),
  selfWitness:r=>r.witness=r.operator,
  missingTraining:r=>delete r.staff[0].training,
  brokenPrinter:r=>r.devices.printer.tested=false,
  badRange:r=>r.fallback.last=0,
  shortFloat:r=>r.countedSen--
})) test('opening blocks '+name,()=>{
  const record=structuredClone(start)
  mutate(record)
  assert.throws(()=>opening(record))
})
for(const [name,mutate] of Object.entries({
  mixedTender:r=>r.sales[0].tender='card',
  wrongShift:r=>r.shift='fixture-evening',
  unsigned:r=>delete r.reconciliation,
  uncertain:r=>r.unresolved.push('pending'),
  missingDisposition:r=>r.exceptions.push({event:'fixture-print'}),
  duplicate:r=>r.sales.push(r.sales[0]),
  unsafe:r=>r.sales[0].amount=Number.MAX_SAFE_INTEGER,
  fractional:r=>r.sales[1].amount=1.5,
  shortage:r=>r.countSen--,
  surplus:r=>r.countSen++,
  alteredSplit:r=>r.csv=r.csv.replace('8500,1500','8000,2000'),
  trailingRow:r=>r.csv+=r.csv,
  held:r=>r.csv=r.csv.replace('balanced','hold')
})) test('closing blocks '+name,()=>{
  const record=structuredClone(finish)
  mutate(record)
  assert.throws(()=>closing(start,witnessed(record)))
})

test('equal totals cannot conceal changed payment identity after witnessing',()=>{
  const record=witnessed(structuredClone(finish))
  record.sales[0].id='fixture-other'
  assert.throws(()=>closing(start,record),/witnessed snapshot/)
})
