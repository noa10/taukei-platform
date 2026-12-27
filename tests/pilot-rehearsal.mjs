// Synthetic completeness and arithmetic checks only. No authorization output.
import assert from 'node:assert/strict'

const fields = (value, keys) => assert.deepEqual(Object.keys(value).sort(),keys.split(' ').sort())
function ref(value) {
  assert.equal(typeof value,'string')
  assert.match(value,/^fixture-[a-z0-9-]+$/)
}
function sen(value) {
  assert.ok(Number.isSafeInteger(value) && value >= 0)
  return value
}
function distinct(values) {
  values.forEach(ref)
  assert.equal(new Set(values).size,values.length)
}

export function opening(record) {
  fields(record,'outlet shift commit window now approver review authorization operator witness staff devices fallback rollback incident floatSen countedSen prerequisites')
  for (const key of ['outlet','shift','rollback','incident']) ref(record[key])
  distinct([record.operator,record.witness,record.approver])
  const {start,stop}=record.window
  fields(record.window,'start stop')
  for(const time of [start,stop,record.now])sen(time)
  assert.ok(start<=record.now && record.now<stop)
  assert.equal(typeof record.commit,'string')
  assert.match(record.commit,/^[0-9a-f]{40}$/)
  for (const proof of [record.review,record.authorization,...record.prerequisites]) {
    fields(proof,proof===record.authorization?'outlet shift commit kind evidence scope':'outlet shift commit kind evidence')
    for (const key of ['outlet','shift','commit']) assert.equal(proof[key],record[key])
    ref(proof.evidence)
  }
  assert.equal(record.review.kind,'approved-review')
  assert.equal(record.authorization.kind,'approved-shift')
  assert.deepEqual(record.prerequisites.map(p=>p.kind).sort(),['TK-021','TK-022','TK-023','TK-024','funding','signed-builds'])
  distinct([record.review,record.authorization,...record.prerequisites].map(p=>p.evidence))
  assert.ok(Array.isArray(record.staff) && record.staff.length)
  distinct(record.staff.map(person=>person.id))
  for(const person of record.staff) {
    fields(person,'id training active')
    ref(person.training)
    assert.equal(person.active,true)
  }
  assert.ok(record.staff.some(person=>person.id===record.operator))
  fields(record.devices,'till kitchen printer')
  assert.deepEqual(record.authorization.scope,{
    window:record.window,operator:record.operator,witness:record.witness,
    approver:record.approver,devices:record.devices,floatSen:record.floatSen,
    fallback:record.fallback,staff:record.staff
  })
  for(const device of Object.values(record.devices)){
    fields(device,'model build tested')
    ref(device.model)
    ref(device.build)
    assert.equal(device.tested,true)
  }
  fields(record.fallback,'book first last')
  ref(record.fallback.book)
  assert.ok(Number.isSafeInteger(record.fallback.first) && record.fallback.first>0)
  assert.ok(Number.isSafeInteger(record.fallback.last) && record.fallback.last>=record.fallback.first)
  assert.equal(sen(record.countedSen),sen(record.floatSen))
  return 'READY_FOR_INDEPENDENT_REVIEW'
}

export function closing(record,end) {
  opening(record)
  fields(end,'outlet shift commit movements sales csv countSen unresolved exceptions operator witness reconciliation snapshot')
  for(const key of ['outlet','shift','commit','operator','witness']) assert.equal(end[key],record[key])
  assert.deepEqual(end.unresolved,[])
  assert.ok(Array.isArray(end.exceptions))
  for(const item of end.exceptions){
    fields(item,'event disposition')
    ref(item.event)
    ref(item.disposition)
  }
  ref(end.reconciliation)
  const {snapshot,...observed}=end
  assert.deepEqual(snapshot,observed,'Close differs from witnessed snapshot')
  assert.ok(Array.isArray(end.sales) && end.sales.length)
  assert.ok(Array.isArray(end.movements))
  distinct([...end.sales,...end.movements].map(row=>row.id))
  const totals={web:0,counter:0}
  for(const row of end.sales) {
    fields(row,'id channel amount tender')
    assert.equal(row.tender,'cash','Cash-only rehearsal')
    assert.ok(['web','counter'].includes(row.channel))
    assert.ok(sen(row.amount)>0)
    totals[row.channel]=sen(totals[row.channel]+row.amount)
  }
  let net=0
  for(const row of end.movements) {
    fields(row,'id amount reason')
    ref(row.reason)
    assert.ok(Number.isSafeInteger(row.amount) && row.amount!==0)
    net+=row.amount
    assert.ok(Number.isSafeInteger(net))
  }
  const sales=sen(totals.web+totals.counter)
  const expected=sen(sen(record.floatSen+sales)+net)
  assert.equal(sen(end.countSen),expected)
  const header='openingSen,webSen,counterSen,cashSalesSen,movementSen,expectedSen,countedSen,varianceSen,state'
  const row=[record.floatSen,totals.web,totals.counter,sales,net,expected,end.countSen,0,'balanced']
  assert.equal(end.csv,header+'\r\n'+row.join(',')+'\r\n')
  return 'READY_FOR_INDEPENDENT_REVIEW'
}
