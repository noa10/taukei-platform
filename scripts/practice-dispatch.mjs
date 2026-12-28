// Trusted practice receipt and kitchen projection only. No guest input or printer addresses.
import assert from 'node:assert/strict'
import {kitchenProof,render} from './receipt-connector.mjs'

export function practiceJobs(scope,sale,ticket){
  const uuid=/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/
  const site=scope.site
  assert.match(site,/^[a-z][a-z0-9-]{2,31}$/)
  assert.equal(sale.installationId,site)
  assert.equal(sale.outletId,'outlet-'+site)
  assert.match(scope.requestId,uuid)
  assert.equal(sale.requestId,scope.requestId)
  assert.match(scope.shiftId,/^[a-zA-Z0-9_-]{1,100}$/)
  assert.equal(sale.shiftId,scope.shiftId)
  assert.equal(sale.practice,true)
  assert.equal(sale.status,'paid')
  const ids=[sale.orderId,sale.receiptId,sale.saleId,ticket.eventId,sale.requestId]
  for(const id of ids)assert.match(id,uuid)
  assert.equal(new Set(ids).size,ids.length)
  assert.equal(ticket.orderId,sale.orderId)
  assert.equal(ticket.orderNumber,sale.orderNumber)
  kitchenProof(ticket)
  const money=n=>Number.isSafeInteger(n)&&n>=0&&n<=2147483647
  assert.ok([sale.totalSen,sale.tenderedSen,sale.changeSen].every(money))
  assert.equal(sale.tenderedSen-sale.changeSen,sale.totalSen)
  let total=0
  assert.deepEqual(sale.lines.map((line,index)=>{
    assert.equal(line.lineNumber,index+1)
    assert.ok(money(line.unitPriceSen)&&money(line.lineTotalSen))
    assert.equal(line.unitPriceSen*line.quantity,line.lineTotalSen)
    total+=line.lineTotalSen
    return {quantity:line.quantity,name:line.name,modifiers:line.modifiers.map(m=>m.name)}
  }),ticket.items)
  assert.equal(total,sale.totalSen)
  assert.deepEqual(sale,scope.authority.sale)
  assert.equal(ticket.eventId,scope.authority.eventId)
  assert.equal(ticket.createdAt,scope.authority.createdAt)
  const receipt={site,id:sale.receiptId,document:{channel:'counter',amountSen:total,receipt:sale.receiptId}}
  render(receipt,site)
  return [receipt,{site,id:sale.orderId,kind:'kitchen',document:structuredClone(ticket)}]
}

// Each row freezes both outputs. The mock sink owns a separate, non-restored
// journal. A restored producer must never restore or recreate the sink.
export function admitPair(db,scope,sale,ticket,routes){
  const [receipt,kitchen]=practiceJobs(scope,sale,ticket)
  assert.match(routes.receipt,/^[a-z0-9-]{1,48}$/)
  assert.match(routes.kitchen,/^[a-z0-9-]{1,48}$/)
  assert.notEqual(routes.receipt,routes.kitchen)
  db.exec('PRAGMA busy_timeout=5000; PRAGMA synchronous=FULL; BEGIN IMMEDIATE')
  try{
    db.prepare('INSERT INTO pairs VALUES (?,?,?,?,?,?,?,?)').run(
      scope.site,scope.requestId,receipt.id,kitchen.id,routes.receipt,routes.kitchen,
      render(receipt,scope.site),kitchenProof(kitchen.document))
    db.exec('COMMIT')
  }catch(error){
    try{db.exec('ROLLBACK')}
    catch(rollback){
      if(/^cannot rollback - no transaction is active$/.test(rollback?.message??''))throw error
      throw new AggregateError([error,rollback],'Pair transaction and rollback failed')
    }
    throw error
  }
}

export const practiceSchema=`CREATE TABLE pairs(
 site TEXT NOT NULL, request TEXT NOT NULL, receipt TEXT UNIQUE NOT NULL, kitchen TEXT UNIQUE NOT NULL,
 counterRoute TEXT NOT NULL, kitchenRoute TEXT NOT NULL, counterBytes BLOB NOT NULL, kitchenBytes BLOB NOT NULL,
 PRIMARY KEY(site,request)) STRICT`

// Server-issued IDs are single use, including after a lost dispatch reply.
export function pairedAttempts(pair){
  const attempts=pair?.attempts
  const valid=id=>typeof id==='string'&&/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id)
  if(!valid(attempts?.receipt)||!valid(attempts?.kitchen)||attempts.receipt===attempts.kitchen)
    throw Error('Hold pair for review')
  return attempts
}

export function inspectionRecord(db,pair,kind,scope){
  assert.equal(pair.installationId,scope.site)
  const jobs=practiceJobs(scope,pair.sale,pair.ticket)
  const attempts=pairedAttempts(pair)
  const {installationId:site,sale}=pair
  if(kind!=='receipt'&&kind!=='kitchen')throw Error('Invalid kind')
  const target=kind==='receipt'?sale.receiptId:sale.orderId
  const row=db.read(site,target)
  if(!['paper-unverified','confirmed'].includes(row?.state)||row.attempt!==attempts[kind]||db.review(site,target))
    throw Error('Hold for manual investigation')
  const expected=kind==='receipt'?render(jobs[0],site):kitchenProof(jobs[1].document)
  if(!expected.equals(row.slip))throw Error('Inspection output mismatch')
  const orderNumber=sale.orderNumber
  if(typeof orderNumber!=='string'||!/^[1-9][0-9]{0,18}$/.test(orderNumber)||
     (kind==='kitchen'&&!Buffer.from(row.slip).includes(Buffer.from('\nORDER '+orderNumber+'\n'))))
    throw Error('Order mismatch')
  return {site,orderNumber,requestId:sale.requestId,shiftId:sale.shiftId,kind,target,attempt:row.attempt}
}

// Request a fresh single-use decision after connection and immediately before
// handing bytes to the transport. Never cache a decision or retry a lost reply.
export function fencedPort(port,consume,record){
  let used=false
  const expected={attempt:record.attempt,target:record.target,kind:record.kind}
  return {
    close:()=>port.close(),
    async write(bytes,verify){
      assert.equal(used,false)
      used=true
      assert.deepEqual(await consume({...record}),expected)
      // The journal may have changed while reservation or consume was pending.
      verify?.()
      await port.write(bytes)
    }
  }
}

// Bind the decision to the same verified projection written to the journal.
export function sendPractice(db,scope,pair,kind,route,connect,consume,stop,retained){
  assert.equal(scope.site,'central')
  assert.equal(pair.installationId,scope.site)
  assert.ok(kind==='receipt'||kind==='kitchen')
  assert.equal(typeof consume,'function')
  assert.equal(typeof retained?.reserve,'function')
  const attempt=pairedAttempts(pair)[kind]
  const job=practiceJobs(scope,pair.sale,pair.ticket)[kind==='receipt'?0:1]
  const record={requestId:scope.requestId,shiftId:scope.shiftId,kind,target:job.id,
    attempt,orderNumber:pair.sale.orderNumber}
  const claimed={...job,route,attempt,claimed_by:'clerk'}
  const call=(op,data)=>op==='claim'?claimed:stop(data)
  return db.send(call,scope.site,job.id,route,async()=>fencedPort(await connect(),async body=>{
    await retained.reserve({...body})
    return consume(body)
  },record),kind)
}
