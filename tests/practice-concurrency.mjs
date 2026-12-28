import assert from 'node:assert/strict'
import {createRequire} from 'node:module'
import {closeClientWithin} from '../scripts/close-bounded.mjs'

const require=createRequire(new URL('../apps/api/package.json',import.meta.url))
const {Client}=require('pg')
const [dir,site,hostname,actor,version,pin]=process.argv.slice(2)
const tenderSen=10000
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0')
const contested=[6,7,8,9,10].map(id)
const fault=process.env.PRACTICE_HARNESS_FAULT
const bounds={connectionTimeoutMillis:5000,query_timeout:20000,statement_timeout:15000,lock_timeout:15000}
const adminBounds={connectionTimeoutMillis:5000,query_timeout:6000,statement_timeout:5000,lock_timeout:5000}
const admin=new Client({...adminBounds,host:dir,database:'postgres',user:process.env.PGUSER,application_name:'practice-race-admin'})
await admin.connect()

const worker=(name,user='taukei_app')=>new Client({...bounds,host:dir,database:'postgres',user,application_name:name})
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
  'attempts',(SELECT count(*) FROM practice_attempts WHERE request_id=ANY($1::uuid[]))
) AS counts`
const counts=async(ids=contested)=>{
  const result=(await admin.query(sql,[ids])).rows[0].counts
  return Object.fromEntries(Object.entries(result).map(([key,value])=>[key,Number(value)]))
}
const ZERO=Object.freeze({checkouts:0,checkoutRequests:0,orders:0,orderItems:0,payments:0,
  allocations:0,receipts:0,outbox:0,kitchen:0,pairs:0,practiceReceipts:0,abandonments:0,attempts:0})
const PAID={...ZERO,checkouts:1,checkoutRequests:1,orders:1,orderItems:1,payments:1,
  allocations:1,receipts:1,outbox:1,kitchen:1,pairs:1,practiceReceipts:1}
const ABANDONED={...ZERO,abandonments:1}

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
  ${declared('checkouts','checkouts','WHERE id <> ALL($1::text[])')},
  ${declared('checkoutRequests','checkout_requests','WHERE checkout_id <> ALL($1::text[])')},
  ${declared('orders','orders','WHERE checkout_id IS NULL OR checkout_id <> ALL($1::text[])')},
  ${declared('orderItems','order_items','WHERE order_id NOT IN (SELECT id FROM orders WHERE checkout_id=ANY($1::text[]))')},
  ${declared('payments','payments','WHERE checkout_id IS NULL OR checkout_id <> ALL($1::text[])')},
  ${declared('allocations','payment_allocations','WHERE order_id NOT IN (SELECT id FROM orders WHERE checkout_id=ANY($1::text[]))')},
  ${declared('receipts','receipts','WHERE order_id NOT IN (SELECT id FROM orders WHERE checkout_id=ANY($1::text[]))')},
  ${declared('outbox','outbox_events','WHERE order_id IS NULL OR order_id NOT IN (SELECT id FROM orders WHERE checkout_id=ANY($1::text[]))')},
  ${declared('kitchen','kitchen_tickets','WHERE order_id NOT IN (SELECT id FROM orders WHERE checkout_id=ANY($1::text[]))')},
  ${declared('pairs','station_print_pairs','WHERE NOT request_id=ANY($1::uuid[])')},
  ${declared('practiceReceipts','practice_receipts','WHERE NOT request_id=ANY($1::uuid[])')},
  ${declared('practiceAbandonments','practice_abandonments','WHERE NOT request_id=ANY($1::uuid[])')},
  ${declared('practiceAttempts','practice_attempts','WHERE NOT request_id=ANY($1::uuid[])')},
  ${declared('practiceWitnesses','practice_witnesses')},
  ${declared('inspections','practice_inspections','WHERE request_id <> ALL($1::uuid[])')}
) AS snapshot`
const control=async activeRequestId=> (await admin.query(controlSql,[[activeRequestId]])).rows[0].snapshot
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
const assertSequenceCalls=(before,after,calls,label)=>{
  for(const name of ['orders','receipts']){
    const expectedIncrement=calls===0?0:(before[name].is_called?calls:calls-1)
    assert.equal(Number(after[name].last_value)-Number(before[name].last_value),expectedIncrement,label+' '+name)
    assert.equal(after[name].is_called,before[name].is_called||calls>0,label+' '+name+' is_called')
  }
}

const pause=milliseconds=>new Promise(resolve=>setTimeout(resolve,milliseconds))
let failWaiterTermination=fault==='while-blocked-termination'
const backendAbsent=async pid=>{
  if(!pid)return true
  const alive=(await admin.query('SELECT count(*)::int AS count FROM pg_stat_activity WHERE pid=$1',[pid])).rows[0].count
  return alive===0
}
const awaitBackendAbsent=async(pid,milliseconds=3000)=>{
  const deadline=Date.now()+milliseconds
  do {
    if(await backendAbsent(pid))return true
    await pause(25)
  } while(Date.now()<deadline)
  return backendAbsent(pid)
}
const interruptBackend=async client=>{
  if(!client.processID)return
  if(failWaiterTermination){
    failWaiterTermination=false
    throw new Error('Injected waiter termination failure')
  }
  await admin.query('SELECT pg_terminate_backend($1)',[client.processID])
  if(!(await awaitBackendAbsent(client.processID)))
    throw new Error(`PostgreSQL session ${client.processID} remained after termination`)
}
const rollbackWithin=async(client,milliseconds=3000)=>{
  let timer
  try {
    await Promise.race([
      client.query('ROLLBACK'),
      new Promise((_,reject)=>{
        timer=setTimeout(()=>{
          client.connection?.stream?.destroy()
          reject(new Error(`Rollback exceeded ${milliseconds} ms; the open session was destroyed`))
        },milliseconds)
      })
    ])
  } finally {
    clearTimeout(timer)
  }
}
const hold=async(name,requestId,op,overrides,loserOp)=>{
  const winner=worker(name+'-winner'),loser=worker(name+'-loser')
  const connectionErrors=[]
  winner.on('error',error=>connectionErrors.push(error))
  loser.on('error',error=>connectionErrors.push(error))
  let winnerOpen=false,loserOpen=false,loserCloseAttempted=false,failure
  try {
    await Promise.all([winner.connect(),loser.connect()])
    for(const client of [winner,loser])
      assert.equal((await client.query('SHOW transaction_isolation')).rows[0].transaction_isolation,'read committed')
    await winner.query('BEGIN')
    winnerOpen=true
    const first=await call(winner,requestId,op,overrides)
    // The competing write runs in an explicit transaction. Even if its
    // connection cannot be stopped promptly, the harness never sends COMMIT
    // on the failing path, so an unblocked promise cannot publish work itself.
    await loser.query('BEGIN')
    loserOpen=true
    let finished=false
    const second=call(loser,requestId,loserOp,overrides).then(value=>({ok:true,value}),error=>({ok:false,error}))
      .finally(()=>{finished=true})
    const deadline=Date.now()+10000
    let blocked=false
    while(!blocked&&Date.now()<deadline){
      const waiting=await admin.query(`SELECT pid,pg_blocking_pids(pid) AS blockers FROM pg_stat_activity
        WHERE application_name=$1 AND wait_event_type='Lock' AND wait_event='advisory'`,[name+'-loser'])
      if(waiting.rowCount===1){
        const row=waiting.rows[0]
        assert.equal(row.pid,loser.processID,'The competing session itself must be waiting')
        // The activity row and lock-manager snapshot are read separately. Retry
        // an empty reading, and accept the observation only after PostgreSQL
        // identifies the held winner as the blocker of this exact waiter.
        blocked=Array.isArray(row.blockers)&&row.blockers.length>0
        if(blocked)assert.deepEqual(row.blockers,[winner.processID],'The held transaction must be the blocking PostgreSQL session')
      }
      if(!blocked)await pause(25)
    }
    assert.equal(blocked,true,'The second transaction must be observed waiting on the held transaction')
    assert.equal(finished,false,'The second transaction cannot finish while the first holds the lock')
    if(fault==='while-blocked'||fault==='while-blocked-termination')
      throw new Error('Injected early assertion failure while a database transaction is open')
    await winner.query(overrides.rollback?'ROLLBACK':'COMMIT')
    winnerOpen=false
    const outcome=await second
    if(outcome.ok){
      await loser.query('COMMIT')
    } else {
      await loser.query('ROLLBACK')
    }
    loserOpen=false
    return {first,second:outcome,finished:()=>finished}
  } catch(error) {
    failure=error
    throw error
  } finally {
    const cleanupErrors=[]
    if(winnerOpen){
      let waiterGone=!(loserOpen&&loser.processID)
      if(loserOpen&&!waiterGone){
        // Keep the holder's transaction open until the competing backend is
        // absent. A failed administrative termination falls back to closing
        // the waiter's own socket, whose effect is bounded and rollback-only.
        try {
          await interruptBackend(loser)
          waiterGone=true
        } catch(error) {
          cleanupErrors.push(error.message)
        }
        if(!waiterGone){
          loserCloseAttempted=true
          try {
            await closeClientWithin(loser)
          } catch(error) {
            cleanupErrors.push(error.message)
          }
          // Closing the client socket may not stop a backend waiting in a
          // query. Retry administrative termination while the holder remains
          // open, and confirm the waiter is gone before releasing that lock.
          try {
            await admin.query('SELECT pg_terminate_backend($1)',[loser.processID])
            waiterGone=await awaitBackendAbsent(loser.processID)
            if(!waiterGone)cleanupErrors.push(`PostgreSQL waiter backend ${loser.processID} could not be confirmed absent`)
          } catch(error) {
            cleanupErrors.push(error.message)
          }
        }
      }
      if(waiterGone){
        try {
          await rollbackWithin(winner)
          winnerOpen=false
          loserOpen=false
        } catch(error) {
          cleanupErrors.push(error.message)
        }
      } else {
        cleanupErrors.push('The holder transaction stayed open because the waiter backend was not confirmed absent')
      }
    }
    const closing=[]
    let winnerCloseAttempted=false
    if(!winnerOpen||!loserOpen||await backendAbsent(loser.processID)){
      closing.push(closeClientWithin(winner))
      winnerCloseAttempted=true
    } else {
      cleanupErrors.push(`PostgreSQL holder backend ${winner.processID} was left open to protect the unfinished waiter`)
    }
    if(!loserCloseAttempted)closing.push(closeClientWithin(loser))
    const closed=await Promise.allSettled(closing)
    for(const result of closed)if(result.status==='rejected')cleanupErrors.push(result.reason.message)
    for(const client of [winner,loser]){
      if(client===winner&&!winnerCloseAttempted)continue
      if(client.processID&&!(await awaitBackendAbsent(client.processID)))
        cleanupErrors.push(`PostgreSQL backend ${client.processID} remained after client cleanup`)
    }
    if(cleanupErrors.length)
      throw new Error(`Contention cleanup failed${failure?` after ${failure.message}`:''}: ${cleanupErrors.join('; ')}`)
  }
}

try {
  assert.ok(fault===undefined||fault==='while-blocked'||fault==='while-blocked-termination',
    `Unknown fault mode: ${fault}`)
  assert.deepEqual(await counts([id(10)]),ZERO)
  const initialSequences=await sequences()

  if(fault==='while-blocked'||fault==='while-blocked-termination'){
    // This mode runs after the normal cases against the same fixture. Use the
    // ticket reserved for denied operations, which never has committed work.
    const requestId=id(10)
    assert.deepEqual(await counts([requestId]),ZERO)
    const beforeControl=await control(requestId)
    const beforeSequences=await sequences()
    let injected
    try {
      await hold('injected-open-transaction',requestId,'practice',{},'reconcile')
    } catch(error) {
      injected=error
    }
    if(fault==='while-blocked'){
      assert.equal(injected?.message,'Injected early assertion failure while a database transaction is open')
    } else {
      assert.match(injected?.message,/^Contention cleanup failed after Injected early assertion failure while a database transaction is open: /)
      assert.match(injected.message,/Injected waiter termination failure/)
    }
    assert.deepEqual(await counts([requestId]),ZERO,'Failed contention cleanup must leave neither a paid sale nor an abandonment')
    assertSequenceCalls(beforeSequences,await sequences(),1,'An aborted sale attempt consumes a number from each sequence')
    assert.deepEqual(await control(requestId),beforeControl)
    const active=(await admin.query(`SELECT count(*)::int AS count FROM pg_stat_activity
      WHERE application_name LIKE 'injected-open-transaction-%'`)).rows[0].count
    assert.equal(active,0,'Both contested PostgreSQL backends must be gone after cleanup')
    console.log('Practice cleanup: stopped the explicit waiter transaction, rolled back the open sale and restored control records')
  } else {
  {
    const requestId=id(6)
    const beforeControl=await control(requestId)
    const before=await sequences()
    const {first,second,finished}=await hold('sale-first-commit',requestId,'practice',{},'reconcile')
    assert.equal(finished(),true)
    paidShape(requestId,first)
    assert.equal(second.ok,true)
    assert.deepEqual(second.value,first)
    assert.deepEqual(await counts([requestId]),PAID)
    assertSequenceCalls(before,await sequences(),1,'One committed sale allocates one number from each sequence')
    assert.deepEqual(await control(requestId),beforeControl)
  }
  {
    const requestId=id(7)
    const beforeControl=await control(requestId)
    const before=await sequences()
    const {first,second,finished}=await hold('abandonment-first-commit',requestId,'reconcile',{},'practice')
    assert.equal(finished(),true)
    abandonedShape(requestId,first)
    assert.equal(second.ok,false,JSON.stringify(second))
    assert.equal(second.error.code,'P0001')
    assert.equal(second.error.message,'REQUEST_INCOMPLETE')
    assert.deepEqual(await counts([requestId]),ABANDONED)
    assertSequenceCalls(before,await sequences(),0,'Rejected late sale allocates no sequence numbers')
    assert.deepEqual(await control(requestId),beforeControl)
  }
  {
    const requestId=id(8)
    const beforeControl=await control(requestId)
    const before=await sequences()
    const {second,finished}=await hold('sale-first-rollback',requestId,'practice',{rollback:true},'reconcile')
    assert.equal(finished(),true)
    assert.equal(second.ok,true)
    abandonedShape(requestId,second.value)
    assert.deepEqual(await counts([requestId]),ABANDONED)
    assertSequenceCalls(before,await sequences(),1,'Rolled-back sale consumes one number from each sequence')
    assert.deepEqual(await control(requestId),beforeControl)
  }
  {
    const requestId=id(9)
    const beforeControl=await control(requestId)
    const before=await sequences()
    const {second,finished}=await hold('abandonment-first-rollback',requestId,'reconcile',{rollback:true},'practice')
    assert.equal(finished(),true)
    assert.equal(second.ok,true)
    paidShape(requestId,second.value)
    assert.deepEqual(await counts([requestId]),PAID)
    assertSequenceCalls(before,await sequences(),1,'Committed sale after abandoned rollback allocates one number from each sequence')
    assert.deepEqual(await control(requestId),beforeControl)
  }

  const deniedClient=worker('practice-denial-probe')
  await deniedClient.connect()
  try {
    const requestId=id(10)
    for(const [label,overrides] of [
      ['wrong shift',{shiftId:'morning'}],
      ['wrong actor',{actor:'owner-central'}]
    ]){
      const beforeControl=await control(requestId)
      const beforeSequences=await sequences()
      await denied(()=>call(deniedClient,requestId,'reconcile',overrides),'STAFF_FORBIDDEN')
      assert.deepEqual(await counts([requestId]),ZERO,label+' must not create a tombstone or sale')
      assert.deepEqual(await control(requestId),beforeControl,label+' must preserve every unrelated record')
      assert.deepEqual(await sequences(),beforeSequences,label+' must preserve both number sequences exactly')
    }
    const enrolled=await admin.query('SELECT site_id,fingerprint,revoked FROM station_devices WHERE fingerprint=$1 FOR UPDATE',[pin])
    assert.equal(enrolled.rowCount,1)
    const beforeRevocation=await control(requestId)
    try {
      await admin.query('UPDATE station_devices SET revoked=true WHERE site_id=$1 AND fingerprint=$2',[enrolled.rows[0].site_id,pin])
      const beforeDenial=await control(requestId)
      const beforeSequences=await sequences()
      await denied(()=>call(deniedClient,requestId,'reconcile'),'STAFF_FORBIDDEN')
      assert.deepEqual(await counts([requestId]),ZERO,'A revoked device must not create a tombstone or sale')
      assert.deepEqual(await control(requestId),beforeDenial,'Revoked device denial must preserve every unrelated record')
      assert.deepEqual(await sequences(),beforeSequences,'Revoked device denial must preserve both number sequences exactly')
    } finally {
      await admin.query('UPDATE station_devices SET revoked=$3 WHERE site_id=$1 AND fingerprint=$2',
        [enrolled.rows[0].site_id,pin,enrolled.rows[0].revoked])
    }
    assert.deepEqual(await control(requestId),beforeRevocation,'Restoring the enrolled device must restore its original record')
  } finally {
    await closeClientWithin(deniedClient)
  }

  const settledSequences=await sequences()
  // Sequence allocation is non-transactional: the two committed sales and
  // the rolled-back attempt each consume one order and receipt number.
  assertSequenceCalls(initialSequences,settledSequences,3,'All contested cases together')
  console.log('Practice concurrency: four serialized outcomes, late rejection, denial guards and control records verified')
  }
} finally {
  await closeClientWithin(admin)
}
