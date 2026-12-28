import {Worker} from 'node:worker_threads'
import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import Stripe from 'stripe'
import {ledger} from './ledger.mjs'

const stripe = new Stripe('sk_test_fixture_only')
const secret = 'whsec_local_synthetic'
const payment = {id:'pi_85',object:'payment_intent',status:'succeeded',livemode:false,
  currency:'myr',amount:8500,amount_received:8500,metadata:{order:'web',outlet:'A'}}
const refund = {id:'re_25',object:'refund',status:'succeeded',livemode:false,
  currency:'myr',amount:2500,payment_intent:'pi_85',metadata:{...payment.metadata,request:'r1'}}
function signed(obj=payment,id='evt_1',extra={}) {
  const payload=JSON.stringify({id,object:'event',type:obj.object==='refund'?'refund.updated':'payment_intent.succeeded',
    account:'acct_fixture',livemode:false,data:{object:obj},...extra})
  return [payload,stripe.webhooks.generateTestHeaderString({payload,secret})]
}
function setup(t) {
  const dir=mkdtempSync(join(tmpdir(),'payments-'))
  const open=()=>ledger(join(dir,'ledger.db'),secret)
  let db=open()
  t.after(()=>{db.close();rmSync(dir,{recursive:true})})
  db.seed('qr','A',1500)
  db.seed('web','A',8500,'pi_85')
  return {db,path:join(dir,'ledger.db'),restart(){db.close();db=open();return db}}
}

test('guest claims stay unpaid and only outlet staff can verify once',t=>{
  const {db}=setup(t)
  assert.throws(()=>db.verify('qr','cashier-a'),/declaration/)
  db.declare('qr')
  for(const actor of ['guest','cashier-b']) assert.throws(()=>db.verify('qr',actor),/unauthorized/)
  assert.equal(db.entry('qr'),undefined)
  assert.equal(db.verify('qr','cashier-a'),1)
  assert.equal(db.verify('qr','cashier-a'),0)
  const original=db.entry('qr')
  assert.equal(original.actor,'cashier-a')
  assert.ok(original.recorded)
  db.flag('qr','cashier-a','mistaken verification')
  assert.equal(db.review('qr').reason,'mistaken verification')
  assert.deepEqual(db.entry('qr'),original)
  assert.throws(()=>db.refund('qr','r1',100),/invalid/)
  assert.throws(()=>db.verify('web','cashier-a'),/unauthorized/)
  db.callback(...signed())
  assert.deepEqual(db.report('A'),{staffQR:1500,provider:8500,reversed:0,pending:0,providerNet:8500})
  assert.equal(db.report('B').staffQR,0)
})

test('unsigned, stale, tampered and foreign notifications leave checkout unpaid',t=>{
  const {db}=setup(t)
  const [raw,header]=signed()
  assert.throws(()=>db.callback(raw,''))
  assert.throws(()=>db.callback(raw+' ',header))
  assert.throws(()=>db.callback(raw,stripe.webhooks.generateTestHeaderString({payload:raw,secret,timestamp:1})))
  for(const change of [{amount:8499},{amount_received:8501},{currency:'usd'},{id:'pi_other'},
    {livemode:true},{metadata:{order:'web',outlet:'B'}},{status:'processing'}])
    assert.throws(()=>db.callback(...signed({...payment,...change})))
  for(const extra of [{account:'acct_other'},{livemode:true},{type:'other'}])
    assert.throws(()=>db.callback(...signed(payment,'evt_1',extra)))
  assert.equal(db.entry('web'),undefined)
  assert.equal(db.callback(raw,header),'posted')
})

test('delayed delivery, restart, duplicate IDs and conflicting content',t=>{
  const {db,restart}=setup(t)
  const args=signed(payment,'evt_old',{created:1})
  assert.equal(db.callback(...args),'posted')
  const recovered=restart()
  assert.equal(recovered.callback(...args),'duplicate')
  assert.throws(()=>recovered.callback(...signed(payment,'evt_old')),/conflict/)
  assert.equal(recovered.callback(...signed(payment,'evt_other')),'duplicate')
  assert.equal(recovered.report('A').provider,8500)
})

test('pending refunds reserve funds and retries after restart reconcile once',t=>{
  const {db,restart}=setup(t)
  const reply=signed(refund,'evt_refund')
  assert.throws(()=>db.callback(...reply),/mismatch/)
  db.callback(...signed())
  assert.equal(db.refund('web','r1',2500),'pending')
  assert.equal(db.report('A').providerNet,8500)
  assert.equal(db.report('A').pending,2500)
  const recovered=restart()
  assert.equal(recovered.refund('web','r1',2500),'pending')
  assert.throws(()=>recovered.refund('web','r1',2501),/conflict/)
  assert.throws(()=>recovered.refund('web','r2',6001),/excess/)
  for(const change of [{amount:2499},{payment_intent:'pi_other'},{status:'pending'}])
    assert.throws(()=>recovered.callback(...signed({...refund,...change},'evt_refund')))
  assert.equal(recovered.callback(...reply),'posted')
  assert.equal(recovered.callback(...reply),'duplicate')
  assert.equal(recovered.callback(...signed(refund,'evt_late')),'duplicate')
  assert.equal(recovered.refund('web','r1',2500),'re_25')
  assert.throws(()=>recovered.refund('web','r2',6001),/excess/)
  assert.deepEqual(recovered.report('A'),{staffQR:0,provider:8500,reversed:2500,pending:0,providerNet:6000})
})

test('concurrent RM50 requests cannot reserve more than RM85',async t=>{
  const {db,path}=setup(t)
  db.callback(...signed())
  const gate=new SharedArrayBuffer(4)
  const race=key=>new Promise((resolve,reject)=>{
    const worker=new Worker(new URL('./racer.mjs',import.meta.url),{workerData:{path,secret,key,gate}})
    let outcome
    worker.once('message',value=>{outcome=value})
    worker.once('error',reject)
    worker.once('exit',code=>code ? reject(Error('Worker failed')) : resolve(outcome))
  })
  const results=await Promise.all([race('a'),race('b')])
  assert.deepEqual(results.sort(),['excess','pending'])
  assert.equal(db.report('A').pending,5000)
})

test('missing metadata is rejected without consuming the event ID',t=>{
  const {db}=setup(t)
  for(const metadata of [undefined,null,{}, {order:'web'}, {order:42,outlet:'A'}])
    assert.throws(()=>db.callback(...signed({...payment,metadata})),/missing order metadata/)
  assert.equal(db.callback(...signed()),'posted')
  db.refund('web','r1',2500)
  assert.throws(()=>db.callback(...signed({...refund,metadata:payment.metadata},'evt_r')),/missing refund metadata/)
  assert.equal(db.callback(...signed(refund,'evt_r')),'posted')
})
