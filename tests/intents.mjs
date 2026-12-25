// Disposable native fixtures only. Creates synthetic settlements.
import assert from "node:assert/strict"
import {randomUUID} from "node:crypto"
import {token} from "../scripts/token.mjs"
export async function intentChecks(sites,signal){
const reviews=new Map()
const timeout=()=>signal?AbortSignal.any([signal,AbortSignal.timeout(12000)]):AbortSignal.timeout(12000)
const cases=Array.from({length:13},()=>({checkoutId:randomUUID(),key:randomUUID()}))
for(const site of [sites.a,sites.b]){
const other=site===sites.a?sites.b:sites.a
const cashier=site.token,manager=token(site.jwt,site.site,"staff-manager-a",2)
const ledger=()=>site.query("SELECT "+["checkouts","orders","payments","receipts","payment_allocations","checkout_requests","outbox_events"].map(t=>"(SELECT count(*) FROM "+t+")").join(",")).split("|").map(Number)
const base="/cash/intents"
const numbers=()=>site.query("SELECT last_value,is_called FROM order_number_seq; SELECT last_value,is_called FROM receipt_number_seq")
for(let i=0;i<13;i++){
  const before=ledger()
  const {checkoutId,key}=cases[i],path=base+"/"+checkoutId
  const sale={checkoutId,shiftId:"shift-synthetic-001",items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],payment:{method:"cash",tenderedSen:2000}}
  const call=async(route,auth,body,k=key)=>{
    const r=await fetch("http://127.0.0.1:"+site.apiPort+"/api/v1"+route,{method:body?"POST":"GET",
      headers:{"Content-Type":"application/json",Authorization:"Bearer "+auth,...(k?{"Idempotency-Key":k}:{})},body:JSON.stringify(body),signal:timeout()})
    const data=await r.json()
    return [r.status,data]
  }
  const strict=process.argv.includes("--strict-cash")
  if(strict){
    const beforeUnprepared=numbers()
    assert.equal((await call("/sales",cashier,sale))[0],409)
    assert.deepEqual(ledger(),before)
    assert.equal(numbers(),beforeUnprepared)
  }
  if(i===0){
    assert.equal((await call(base,cashier,{...sale,items:[{...sale.items[0],quantity:2}],payment:{method:"cash",tenderedSen:3000}}))[0],409)
    for(const items of [[{...sale.items[0],quantity:2}],[{...sale.items[0],modifierIds:[]}],sale.items.concat(sale.items)]){
      assert.equal((await call(base,cashier,{...sale,items}))[0],409)
    }
    assert.equal((await call(base,cashier,{...sale,payment:{method:"cash",tenderedSen:1499}}))[0],409)
    assert.equal(site.query("SELECT count(*) FROM cash_intents WHERE checkout_id='"+checkoutId+"'"),"0")
  }
  const [status,intent]=await call(base,cashier,sale)
  assert.equal(status,201,JSON.stringify(intent))
  assert.deepEqual(await call(base,cashier,sale),[201,intent])
  assert.equal((await call(base,cashier,{...sale,items:[{...sale.items[0],modifierIds:[]}]}))[0],409)
  assert.deepEqual(await call(path,manager,undefined,null),[200,intent])
  assert.equal((await call(path,cashier,undefined,randomUUID()))[0],409)
  assert.equal((await call(path,token(other.jwt,other.site,"staff-manager-a",2)))[0],401)
  const decision={revision:intent.revision,cashCollected:false,installationId:site.site,reason:"Synthetic drawer and customer checked"}
  const release=(who=manager,body=decision)=>call(path+"/release",who,body,null)
  assert.equal((await release(cashier))[0],403)
  assert.equal((await release(manager,{...decision,revision:randomUUID()}))[0],409)
  assert.equal((await release(manager,{...decision,cashCollected:true}))[0],400)
  const original=numbers()
  assert.equal((await call("/sales",cashier,sale,randomUUID()))[0],409)
  assert.equal((await call("/cash/reviews/"+checkoutId,cashier))[0],403)
  const pay=()=>call("/sales",cashier,sale)
  if(strict&&i===0){
    // Manager inspection must still work when a cashier shift closes.
    try{
      site.query("UPDATE shifts SET closed_at=now() WHERE id='shift-synthetic-001'")
      assert.equal((await call(path,cashier))[0],409)
      assert.equal((await call(path,manager))[0],200)
      assert.equal((await pay())[0],422)
      assert.deepEqual(ledger(),before)
    }finally{
      site.query("UPDATE shifts SET closed_at=NULL WHERE id='shift-synthetic-001'")
    }
    const prices=(a,b)=>site.query("BEGIN; UPDATE menu_items SET price_sen="+a+" WHERE id='nasi-lemak-ayam'; UPDATE modifiers SET price_sen="+b+" WHERE id='extra-ayam'; COMMIT")
    try{
      for(const [a,b] of [[1250,300],[1250,250]]){
        prices(a,b)
        assert.equal((await call(path,cashier))[0],409)
        assert.equal((await call(base,cashier,sale))[0],409)
        assert.equal((await pay())[0],409)
        assert.deepEqual(ledger(),before)
      }
    }finally{prices(1200,300)}
  }
  assert.equal((await call("/sales",cashier,{...sale,payment:{method:"cash",tenderedSen:2100}}))[0],409)
  assert.equal(numbers(),original)
  if(i===0){
    const retiredKey=randomUUID(),retired={...sale,checkoutId:randomUUID()}
    const retiredPath=base+"/"+retired.checkoutId
    assert.equal((await call(base,cashier,retired,retiredKey))[0],201)
    site.query("SELECT api_retire_idempotency_key('"+retiredKey+"')")
    assert.equal((await call(retiredPath,cashier,undefined,retiredKey))[0],409)
    assert.equal((await call(retiredPath,manager,undefined,null))[0],200)
    for(const tenderedSen of [2000,2100]){
      const [retiredStatus,retiredError]=await call("/sales",cashier,{...retired,payment:{method:"cash",tenderedSen}},retiredKey)
      assert.equal(retiredStatus,409)
      assert.equal(retiredError.code,"IDEMPOTENCY_KEY_RETIRED")
      assert.equal(numbers(),original)
    }
    // Existing unpaid bound checkout from an owner-controlled legacy caller.
    // The nested exception block rolls the disposable pending row back too.
    site.query(`DO $$ DECLARE i cash_intents%ROWTYPE; inserted boolean := false; BEGIN
      SELECT * INTO STRICT i FROM cash_intents WHERE checkout_id='${checkoutId}';
      BEGIN
        INSERT INTO checkouts(id,staff_id,shift_id,status,business_date,created_at)
          VALUES(i.checkout_id,i.cashier,i.shift_id,'pending',taukei_business_date(now()),now());
        inserted := true;
        PERFORM api_create_sale(i.checkout_id,i.shift_id,i.cashier,i.request_key,i.fingerprint,
          '[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":[]}]'::jsonb,'cash',i.tendered_sen,now());
        RAISE EXCEPTION 'unexpected legacy sale';
      EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF NOT inserted OR SQLERRM <> 'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
      END;
    END $$;`)
    assert.deepEqual(ledger(),before)
    assert.equal(numbers(),original)
  }
  const [a,b]=i===0?[await release(),await pay()]:i===1?[await pay(),await release()]:await Promise.all([release(),pay()])
  assert.deepEqual([a[0],b[0]].sort(),[201,409])
  if(i===1){
    const review="/cash/reviews/"+checkoutId
    const receiptId=a[1].receiptId,reason="Synthetic drawer and receipt checked"
    assert.deepEqual(await call(review,manager),[200,{review:null}])
    assert.equal((await call("/cash/confirm",manager,{checkoutId,receiptId,reason}))[0],201)
    const record=(await call(review,manager))[1].review
    assert.equal(record.checkoutId,checkoutId)
    assert.equal(record.receiptId,receiptId)
    assert.equal(record.manager,"staff-manager-a")
    assert.ok(typeof record.resolvedAt==="string" && Number.isFinite(Date.parse(record.resolvedAt)))
    assert.equal(record.reason,reason)
    assert.equal((await call("/cash/confirm",manager,{checkoutId,receiptId,reason:"Contradictory review"}))[0],409)
    assert.deepEqual((await call(review,manager))[1].review,record)
    assert.equal(record.installationId,site.site)
    assert.equal((await call(review,cashier,undefined,null))[0],403)
    // The first site's lifecycle rehearsal has already rotated its manager.
    const otherVersion=Number(other.query("SELECT session_version FROM staff WHERE id='staff-manager-a'"))
    const otherManager=token(other.jwt,other.site,"staff-manager-a",otherVersion)
    assert.equal((await call(review,otherManager,undefined,null))[0],401)
    const opposite=await fetch("http://127.0.0.1:"+other.apiPort+"/api/v1"+review,{
      headers:{Authorization:"Bearer "+otherManager},signal:timeout()})
    assert.equal(opposite.status,200)
    assert.deepEqual(await opposite.json(),{review:reviews.get(other.site)??null})
    if(reviews.has(other.site))assert.notEqual(record.receiptId,reviews.get(other.site).receiptId)
    reviews.set(site.site,record)
  }
  if(i===12){
    const stale={...sale,checkoutId:randomUUID()}, staleKey=randomUUID()
    const done={...sale,checkoutId:randomUUID()}, doneKey=randomUUID()
    assert.equal((await call(base,cashier,stale,staleKey))[0],201)
    assert.equal((await call(base,cashier,done,doneKey))[0],201)
    const racing={...sale,checkoutId:randomUUID()}, racingKey=randomUUID()
    site.query("INSERT INTO installations SELECT 'retired-site',merchant_id,outlet_id,'retired.invalid',false FROM installations WHERE installation_id='"+site.site+"'")
    const receipt=await site.authorityRace(done.checkoutId,racing.checkoutId,async()=>{
      const next=token(site.jwt,site.site,"staff-cashier-a",3)
      assert.equal((await call(base,next,racing,racingKey))[0],201)
    })
    assert.equal(site.query("SELECT installation_id FROM kitchen_tickets WHERE order_id='"+receipt.orderId+"'"),site.site)
    site.query(`BEGIN;
      UPDATE outbox_events SET status='publishing',claimed_by='routing-test',claimed_at=now() WHERE order_id='${receipt.orderId}';
      UPDATE installations SET active=false WHERE installation_id='${site.site}';
      UPDATE installations SET active=true WHERE installation_id='retired-site';
      DO $$ DECLARE eid uuid; BEGIN
        SELECT id INTO STRICT eid FROM outbox_events WHERE order_id='${receipt.orderId}';
        IF worker_complete_event(eid,'routing-test') OR worker_fail_event(eid,'routing-test','held') THEN
          RAISE EXCEPTION 'Historical event consumed';
        END IF;
        UPDATE outbox_events SET claimed_at=now()-interval '10 minutes' WHERE id=eid;
        IF EXISTS(SELECT FROM worker_claim_events('retired-site','other-worker',100) WHERE id=eid) THEN
          RAISE EXCEPTION 'Historical event rerouted';
        END IF;
      END $$;
    ROLLBACK;`)
    const snapshot=ledger(), seq=numbers()
    const refreshed=token(site.jwt,site.site,"staff-cashier-a",4)
    assert.equal((await call("/sales",cashier,stale,staleKey))[0],401)
    assert.equal((await call("/sales",refreshed,stale,staleKey))[0],409)
    assert.equal((await call(base,refreshed,stale,staleKey))[0],409)
    assert.deepEqual((await call("/sales",refreshed,done,doneKey))[1],receipt)
    assert.deepEqual(ledger(),snapshot)
    assert.equal(numbers(),seq)
    assert.equal((await call("/sales",refreshed,racing,racingKey))[0],409)
    // Invalid bindings must not change the live site or invalidate its receipts.
    site.query(`DO $$ BEGIN
      BEGIN
        UPDATE installations SET active=true WHERE installation_id='retired-site';
        RAISE EXCEPTION 'Duplicate binding accepted';
      EXCEPTION WHEN unique_violation THEN NULL; END;
      BEGIN
        DELETE FROM installations WHERE installation_id='retired-site';
        RAISE EXCEPTION 'Identity reuse allowed';
      EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF SQLERRM <> 'RETIRE_IDENTITY_IN_PLACE' THEN RAISE; END IF;
      END;
    END $$;`)
    site.query("UPDATE staff SET active=false WHERE id='staff-cashier-a'; UPDATE staff SET active=true WHERE id='staff-cashier-a'")
    assert.equal((await call("/sales",refreshed,done,doneKey))[0],401)
    let version=6
    for(const table of ["installations","outlets","merchants"]){
      const where=table==="installations"?"installation_id='"+site.site+"'":table==="outlets"?"id='outlet-synthetic'":"id='merchant-synthetic'"
      site.query("UPDATE "+table+" SET active=false WHERE "+where)
      const ready=()=>fetch("http://127.0.0.1:"+site.apiPort+"/api/v1/health/ready")
      assert.equal((await ready()).status,503)
      site.query("UPDATE "+table+" SET active=true WHERE "+where)
      assert.equal((await ready()).status,200)
      const old=token(site.jwt,site.site,"staff-cashier-a",version)
      assert.equal((await call("/sales",old,done,doneKey))[0],401)
      version+=2
      assert.deepEqual((await call("/sales",token(site.jwt,site.site,"staff-cashier-a",version),done,doneKey))[1],receipt)
    }
    assert.deepEqual(ledger(),snapshot)
    assert.equal(numbers(),seq)
    site.query("UPDATE installations SET allowed_host='invalid.example' WHERE installation_id='"+site.site+"'")
    const health="http://127.0.0.1:"+site.apiPort+"/api/v1/health/ready"
    assert.equal((await fetch(health)).status,503)
    site.query("UPDATE installations SET allowed_host='127.0.0.1:"+site.apiPort+"' WHERE installation_id='"+site.site+"'")
    assert.equal((await fetch(health)).status,200)
    assert.equal((await call("/sales",token(site.jwt,site.site,"staff-cashier-a",version),done,doneKey))[0],401)
    console.log(site.site,"both blocked authority races, historical routing and lifecycle passed")
    console.log(site.site,"revocation held stale intent and preserved committed receipt")
    continue
  }
  const settledNumbers=numbers()
  const state=(await call(path,cashier))[1].state
  assert.equal(state,(await call(path,manager,undefined,null))[1].state)
  if(state==="released"){
    assert.equal((await release())[0],201)
    assert.equal((await release(manager,{...decision,reason:"Different evidence"}))[0],409)
    assert.equal((await pay())[0],409)
    assert.equal((await call("/sales",cashier,sale,randomUUID()))[0],409)
    assert.equal((await call("/checkouts/"+checkoutId,cashier))[0],404)
  }else{
    assert.equal(state,"committed")
    assert.equal((await release())[0],409)
    assert.deepEqual((await pay())[1],(await call("/checkouts/"+checkoutId,cashier))[1])
  }
  assert.equal(numbers(),settledNumbers)
  if(state==="released")assert.equal(settledNumbers,original)
  assert.deepEqual(ledger(),before.map(n=>state==="released"?n:n+1))
  assert.equal(site.query("SELECT count(*) FROM no_cash_releases WHERE checkout_id='"+checkoutId+"' AND manager='staff-manager-a' AND evidence='Synthetic drawer and customer checked'"),state==="released"?"1":"0")
  assert.equal((await call(path,cashier))[1].audit,undefined)
  if(state==="released")assert.equal((await call(path,manager))[1].audit.reason,decision.reason)
}
console.log(site.site,"Intent audit, both orderings, ten races and seven ledger counts passed")
}
}
