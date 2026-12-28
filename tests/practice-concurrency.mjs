import assert from 'node:assert/strict'
import {createRequire} from 'node:module'

const require=createRequire(new URL('../apps/api/package.json',import.meta.url))
const {Client}=require('pg')
const [dir,site,hostname,actor,version,pin]=process.argv.slice(2)
const tenderSen=10000
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0')
const contested=[6,7,8,9,10].map(id)
const admin=new Client({host:dir,database:'postgres',user:process.env.PGUSER,application_name:'practice-race-admin'})
await admin.connect()

const worker=(name,user='taukei_app')=>new Client({host:dir,database:'postgres',user,application_name:name})
const call=(client,requestId,op,overrides={})=>client.query(
  'SELECT public.practice_cash($1,$2,$3,$4::integer,$5,$6,$7::jsonb) AS result',
  [overrides.site??site,overrides.hostname??hostname,overrides.actor??actor,
    overrides.version??Number(version),overrides.pin??pin,op,
    JSON.stringify({requestId,shiftId:overrides.shiftId??'concurrency',tenderedSen:tenderSen})]
).then(result=>result.rows[0].result)

const sql=`
WITH contested_orders AS (
  SELECT id FROM orders WHERE checkout_id=ANY($1::text[])
)
SELECT jsonb_build_object(
  'checkouts',(SELECT count(*) FROM checkouts WHERE id=ANY($1::text[])),
  'checkoutRequests',(SELECT count(*) FROM checkout_requests WHERE checkout_id=ANY($1::text[])),
  'orders',(SELECT count(*) FROM contested_orders),
  'orderItems',(SELECT count(*) FROM order_items WHERE order_id IN (SELECT id FROM contested_orders)),
  'payments',(SELECT count(*) FROM payments WHERE checkout_id=ANY($1::text[])),
  'allocations',(SELECT count(*) FROM payment_allocations WHERE order_id IN (SELECT id FROM contested_orders)),
  'receipts',(SELECT count(*) FROM receipts WHERE order_id IN (SELECT id FROM contested_orders)),
  'outbox',(SELECT count(*) FROM outbox_events WHERE order_id IN (SELECT id FROM contested_orders)),
  'kitchen',(SELECT count(*) FROM kitchen_tickets WHERE order_id IN (SELECT id FROM contested_orders)),
  'pairs',(SELECT count(*) FROM station_print_pairs WHERE request_id=ANY($1::uuid[])),
  'practiceReceipts',(SELECT count(*) FROM practice_receipts WHERE request_id=ANY($1::uuid[])),
  'abandonments',(SELECT count(*) FROM practice_abandonments WHERE request_id=ANY($1::uuid[])),
  'paidDecisions',(SELECT count(*) FROM practice_decisions WHERE outcome='paid' AND request_id=ANY($1::uuid[])),
  'abandonedDecisions',(SELECT count(*) FROM practice_decisions WHERE outcome='abandoned' AND request_id=ANY($1::uuid[])),
  'attempts',(SELECT count(*) FROM practice_attempts WHERE request_id=ANY($1::uuid[]))
) AS counts`
const counts=async(ids=contested)=>{
  const result=(await admin.query(sql,[ids])).rows[0].counts
  return Object.fromEntries(Object.entries(result).map(([key,value])=>[key,Number(value)]))
}
const ZERO=Object.freeze({checkouts:0,checkoutRequests:0,orders:0,orderItems:0,payments:0,
  allocations:0,receipts:0,outbox:0,kitchen:0,pairs:0,practiceReceipts:0,abandonments:0,
  paidDecisions:0,abandonedDecisions:0,attempts:0})
const PAID={...ZERO,checkouts:1,checkoutRequests:1,orders:1,orderItems:1,payments:1,
  allocations:1,receipts:1,outbox:1,kitchen:1,pairs:1,practiceReceipts:1,paidDecisions:1}
const ABANDONED={...ZERO,abandonments:1,abandonedDecisions:1}

const declared=(key,table,extra='')=>`'${key}',(SELECT jsonb_agg(to_jsonb(row) ORDER BY to_jsonb(row)::text) FROM (SELECT * FROM ${table} ${extra}) row)`
const controlSql=`SELECT jsonb_build_object(
  ${declared('staff','staff')},
  ${declared('shifts','shifts')},
  ${declared('devices','station_devices')},
  ${declared('quotes','station_quotes')},
  ${declared('menu','menu_items')},
  ${declared('products','outlet_products')},
  ${declared('modifiers','modifiers')},
  ${declared('productModifiers','product_modifiers')},
  ${declared('memberships','outlet_memberships')},
  ${declared('cashResolutions','cash_resolutions')},
  ${declared('cashIntents','cash_intents')},
  ${declared('noCashReleases','no_cash_releases')},
  ${declared('authority','intent_authority')},
  ${declared('inspections','practice_inspections','WHERE request_id <> ALL($1::uuid[])')}
) AS snapshot`
const control=async()=> (await admin.query(controlSql,[contested])).rows[0].snapshot
const sequences=async()=>{
  const result=await admin.query(`SELECT
    (SELECT row_to_json(sequence_state) FROM (SELECT last_value::text,is_called FROM order_number_seq) sequence_state) AS orders,
    (SELECT row_to_json(sequence_state) FROM (SELECT last_value::text,is_called FROM receipt_number_seq) sequence_state) AS receipts`)
  return result.rows[0]
}
const denied=async(operation,message)=>{
  try {
    await operation()
  } catch(error) {
    assert.equal(error.code,'P0001')
    assert.equal(error.message,message)
    return
  }
  assert.fail(`Expected ${message}`)
}
const paidShape=(requestId,winner)=>{
  assert.equal(winner.status,'paid')
  assert.equal(winner.requestId,requestId)
  assert.equal(winner.practice,true)
}
const abandonedShape=(requestId,result)=>assert.deepEqual(result,{
  installationId:site,outletId:'outlet-'+site,requestId,shiftId:'concurrency',practice:true,status:'abandoned'
})

const hold=async(name,requestId,op,overrides={},loserOp=op)=>{
  const winner=worker(name+'-winner'),loser=worker(name+'-loser')
  await Promise.all([winner.connect(),loser.connect()])
  try {
    for(const client of [winner,loser])
      assert.equal((await client.query('SHOW transaction_isolation')).rows[0].transaction_isolation,'read committed')
    await winner.query('BEGIN')
    const first=await call(winner,requestId,op,overrides)
    let finished=false
    const second=call(loser,requestId,loserOp,overrides).then(value=>({ok:true,value}),error=>({ok:false,error}))
      .finally(()=>{finished=true})
    const deadline=Date.now()+10000
    let blocked=false
    while(!blocked&&Date.now()<deadline){
      const row=(await admin.query(`SELECT count(*)=1 AS blocked FROM pg_stat_activity
        WHERE application_name=$1 AND wait_event_type='Lock' AND wait_event='advisory'`,[name+'-loser'])).rows[0]
      blocked=row.blocked
      if(!blocked)await new Promise(resolve=>setTimeout(resolve,25))
    }
    assert.equal(blocked,true,'The second transaction must be waiting on the shared database lock')
    assert.equal(finished,false,'The second transaction cannot finish while the first holds the lock')
    return {first,second:await (async()=>{
      await winner.query(overrides.rollback?'ROLLBACK':'COMMIT')
      return await second
    })(),finished:()=>finished}
  } finally {
    await Promise.allSettled([winner.end(),loser.end()])
  }
}

try {
  assert.deepEqual(await counts([id(10)]),ZERO)
  const baseline=await control()
  const initialSequences=await sequences()

  {
    const requestId=id(6)
    const {first,second,finished}=await hold('sale-first-commit',requestId,'practice')
    assert.equal(finished(),true)
    paidShape(requestId,first)
    assert.equal(second.ok,true)
    assert.deepEqual(second.value,first)
    assert.deepEqual(await counts([requestId]),PAID)
    assert.deepEqual(await control(),baseline)
  }
  {
    const requestId=id(7)
    const {first,second,finished}=await hold('abandonment-first-commit',requestId,'reconcile',{},'practice')
    assert.equal(finished(),true)
    abandonedShape(requestId,first)
    assert.equal(second.ok,false,JSON.stringify(second))
    assert.equal(second.error.code,'P0001')
    assert.equal(second.error.message,'REQUEST_INCOMPLETE')
    assert.deepEqual(await counts([requestId]),ABANDONED)
    assert.deepEqual(await control(),baseline)
  }
  {
    const requestId=id(8)
    const {second,finished}=await hold('sale-first-rollback',requestId,'practice',{rollback:true},'reconcile')
    assert.equal(finished(),true)
    assert.equal(second.ok,true)
    abandonedShape(requestId,second.value)
    assert.deepEqual(await counts([requestId]),ABANDONED)
    assert.deepEqual(await control(),baseline)
  }
  {
    const requestId=id(9)
    const {second,finished}=await hold('abandonment-first-rollback',requestId,'reconcile',{rollback:true},'practice')
    assert.equal(finished(),true)
    assert.equal(second.ok,true)
    paidShape(requestId,second.value)
    assert.deepEqual(await counts([requestId]),PAID)
    assert.deepEqual(await control(),baseline)
  }

  const deniedClient=worker('practice-denial-probe')
  await deniedClient.connect()
  try {
    const requestId=id(10)
    for(const [label,overrides] of [
      ['wrong shift',{shiftId:'morning'}],
      ['wrong actor',{actor:'owner-central'}]
    ]){
      await denied(()=>call(deniedClient,requestId,'reconcile',overrides),'STAFF_FORBIDDEN')
      assert.deepEqual(await counts([requestId]),ZERO,label+' must not create a tombstone or sale')
    }
    const enrolled=await admin.query('SELECT site_id,fingerprint,revoked FROM station_devices WHERE fingerprint=$1 FOR UPDATE',[pin])
    assert.equal(enrolled.rowCount,1)
    try {
      await admin.query('UPDATE station_devices SET revoked=true WHERE site_id=$1 AND fingerprint=$2',[enrolled.rows[0].site_id,pin])
      await denied(()=>call(deniedClient,requestId,'reconcile'),'STAFF_FORBIDDEN')
      assert.deepEqual(await counts([requestId]),ZERO,'A revoked device must not create a tombstone or sale')
    } finally {
      await admin.query('UPDATE station_devices SET revoked=$3 WHERE site_id=$1 AND fingerprint=$2',
        [enrolled.rows[0].site_id,pin,enrolled.rows[0].revoked])
    }
    assert.deepEqual(await control(),baseline)
  } finally {
    await deniedClient.end()
  }

  const settledSequences=await sequences()
  // Sequence allocation is non-transactional: the two committed sales and
  // the rolled-back attempt each consume one order and receipt number.
  assert.equal(Number(settledSequences.orders.last_value),Number(initialSequences.orders.last_value)+3)
  assert.equal(Number(settledSequences.receipts.last_value),Number(initialSequences.receipts.last_value)+3)
  console.log('Practice concurrency: four serialized outcomes, late rejection, denial guards and control records verified')
} finally {
  await admin.end()
}
