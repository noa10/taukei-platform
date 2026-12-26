// Native disposable fixtures only. Model an old application sending its
// original requests before and after a database-only cutover.
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import {createHash,randomUUID} from "node:crypto"
import {makeSaleBody} from "../scripts/auth-checks.mjs"
import {token} from "../scripts/token.mjs"


const lit=value=>"'"+String(value).replaceAll("'","''")+"'"
const ledgerTables=["checkouts","orders","payments","payment_allocations","receipts","checkout_requests","outbox_events"]
const auditTables=["cash_intents","no_cash_releases","cash_resolutions","retired_idempotency_keys","checkout_requests","receipts","payments","orders","checkouts","payment_allocations"]
const allocation=site=>site.query("SELECT last_value,is_called FROM order_number_seq; SELECT last_value,is_called FROM receipt_number_seq")
function reviewSnapshot(site){
  return [
    site.query("SELECT "+ledgerTables.map(t=>"(SELECT count(*) FROM "+t+")").join(",")),
    site.query(auditTables.map(t=>"SELECT count(*),md5(string_agg(row_to_json(t)::text,',' ORDER BY row_to_json(t)::text)) FROM "+t+" t;").join("\n")),
    allocation(site),
  ]
}

// Seed through the original 0006 routine, before any current API is started.
// This represents unsupported but previously bound requests that already exist
// when 0008 is installed; the current preparation endpoint cannot create them.
export function installPopulatedCashReview(site,deferReview=false){
  const cases=[false,true].map(retired=>{
    const body=makeSaleBody(randomUUID(),"shift-synthetic-001")
    body.items[0].quantity=2
    body.payment.tenderedSen=3000
    const key=randomUUID()
    const fingerprint=createHash("sha256").update(JSON.stringify({
      staffId:"staff-cashier-a",checkoutId:body.checkoutId,shiftId:body.shiftId,
      items:body.items.map(i=>({productId:i.productId,quantity:i.quantity,modifierIds:[...i.modifierIds].sort()})),
      payment:{method:body.payment.method,tenderedSen:body.payment.tenderedSen},
    }),"utf8").digest("hex")
    const result=JSON.parse(site.query("SELECT api_cash_intent("+
      [site.site,"127.0.0.1:"+site.apiPort,"staff-cashier-a"].map(lit).join(",")+
      ",1,NULL,clock_timestamp(),'prepare',"+[body.checkoutId,body.shiftId,key,fingerprint].map(lit).join(",")+
      ","+body.payment.tenderedSen+",NULL,NULL)"))
    assert.equal(result.state,"prepared")
    assert.equal(result.checkoutId,body.checkoutId)
    assert.equal(result.tenderedSen,3000)
    if(retired)site.query("SELECT api_retire_idempotency_key("+lit(key)+")")
    return {body,key,revision:result.revision,retired}
  })
  if(!deferReview)stageReview(site)()
  return {cases}
}

function stageReview(site){
  // Abort the populated migration transaction, not a database downgrade.
  const before=reviewSnapshot(site)
  const routines=()=>site.query("SELECT proname,pg_get_functiondef(oid),proacl FROM pg_proc WHERE pronamespace='public'::regnamespace AND prokind='f' ORDER BY oid")
  const original=routines()
  const migration=readFileSync("db/migrations/0008_cash_review.sql","utf8")
  assert.match(migration,/COMMIT;\s*$/)
  site.query(migration.replace(/COMMIT;\s*$/,"ROLLBACK;"))
  assert.equal(site.query("SELECT to_regprocedure('cash_intent_v6(text,text,text,integer,text,timestamp with time zone,text,text,text,text,text,integer,text,text)') IS NULL"),"t")
  assert.deepEqual(reviewSnapshot(site),before)
  assert.equal(routines(),original,"aborted migration changed routines or grants")
  return ()=>{
    assert.deepEqual(reviewSnapshot(site),before)
    site.query(migration)
    assert.deepEqual(reviewSnapshot(site),before)
  }
}

function assertReviewGrants(site){
  const scoped="api_create_sale_scoped(text,text,text,integer,text,text,text,text,text,jsonb,text,integer,timestamptz)"
  const raw="(text,text,text,text,text,jsonb,text,integer,timestamptz)"
  const intent="(text,text,text,integer,text,timestamptz,text,text,text,text,text,integer,text,text)"
  for(const [signature,expected] of [
    [scoped,"t"],["api_create_sale"+raw,"f"],["create_sale_v6"+raw,"f"],
    ["api_cash_intent"+intent,"t"],["cash_intent_v6"+intent,"f"],
    ["api_paid_review(text,text,text,integer,text,timestamptz,text)","t"],
  ]){
    assert.equal(site.query("SELECT has_function_privilege('taukei_app',"+lit(signature)+",'EXECUTE')"),expected,site.site+" "+signature)
  }
}

export async function checkPreReviewCases(site,mode,signal){
  const seeded=site.preReviewCases
  assert.ok(seeded,"Missing populated pre-0008 fixture for "+site.site)
  assertReviewGrants(site)
  const manager=token(site.jwt,site.site,"staff-manager-a",2)
  async function call(path,key,auth,body){
    const response=await fetch("http://127.0.0.1:"+site.apiPort+"/api/v1/"+path,{
      method:body?"POST":"GET",
      headers:{"Content-Type":"application/json",Authorization:"Bearer "+auth,...(key?{"Idempotency-Key":key}:{})},
      body:body?JSON.stringify(body):undefined,
      signal:signal?AbortSignal.any([signal,AbortSignal.timeout(12000)]):AbortSignal.timeout(12000),
    })
    return [response.status,await response.json()]
  }
  const before=reviewSnapshot(site)
  for(const fixture of seeded.cases){
    const {body,key,revision,retired}=fixture
    const [status,audit]=await call("cash/intents/"+body.checkoutId,null,manager)
    assert.equal(status,200)
    assert.equal(audit.state,"prepared")
    assert.equal(audit.revision,revision)
    assert.equal(audit.tenderedSen,3000)
    const [paid,error]=await call("sales",key,site.token,body)
    assert.equal(paid,409)
    assert.equal(error.code,retired?"IDEMPOTENCY_KEY_RETIRED":"IDEMPOTENCY_CONFLICT")
    assert.deepEqual(reviewSnapshot(site),before,site.site+" "+mode+" legacy denial mutated rows or sequences")
  }
  // Prove the authenticated scoped runtime path still settles supported
  // requests after the migration (no direct unscoped runtime grant).
  const body=makeSaleBody(randomUUID(),"shift-synthetic-001")
  const key=randomUUID()
  const [prepared,intent]=await call("cash/intents",key,site.token,body)
  assert.equal(prepared,201)
  assert.equal(intent.state,"prepared")
  const [status,receipt]=await call("sales",key,site.token,body)
  assert.equal(status,201)
  assert.equal(receipt.totalSen,1500)
  assert.ok(receipt.receiptId)
  assert.deepEqual(await call("checkouts/"+body.checkoutId,null,site.token),[200,receipt])
  console.log(site.site,mode,"populated unsupported and retired bindings held without allocation; scoped runtime sale passed")
}

export async function cutover(site,signal,installedStrict=false){
  let manager=token(site.jwt,site.site,"staff-manager-a",installedStrict?1:2)
  const request=()=>{
    const body=makeSaleBody(randomUUID(),"shift-synthetic-001")
    const key=randomUUID()
    async function send(path,status,data=body,auth=site.token){
      const response=await fetch("http://127.0.0.1:"+site.apiPort+"/api/v1/"+path,{
        method:"POST",headers:{"Content-Type":"application/json",Authorization:"Bearer "+auth,
          "Idempotency-Key":key},body:JSON.stringify(data),
        signal:signal?AbortSignal.any([signal,AbortSignal.timeout(12000)]):AbortSignal.timeout(12000)})
      assert.equal(response.status,status)
      const reply=await response.json()
      if(status===409)assert.equal(reply.code,"IDEMPOTENCY_CONFLICT")
      return reply
    }
    return {pay:status=>send("sales",status),prepare:()=>send("cash/intents",201),
      release:revision=>send("cash/intents/"+body.checkoutId+"/release",201,{
        installationId:site.site,revision,cashCollected:false,reason:"Verified empty synthetic drawer"
      },manager)}
  }
  const paid=request(),released=request(),pending=request()
  const receipt=await paid.pay(201)
  const {revision}=await released.prepare()
  const audit=await released.release(revision)
  await pending.prepare()
  const snapshot=()=>reviewSnapshot(site)
  let before=snapshot()
  const migration=readFileSync("db/migrations/0007_strict_cash.sql","utf8")
  assert.match(migration,/COMMIT;\s*$/)
  site.query(migration.replace(/COMMIT;\s*$/,"ROLLBACK;"))
  assert.equal(site.query("SELECT to_regprocedure('require_register_quote()') IS NULL"),"t")
  // Before 0008 the compatibility writer rejects releases after allocation.
  // Check replay here and exercise rejection once strict guards are installed.
  if(installedStrict)assert.deepEqual(await paid.pay(201),receipt)
  else await released.pay(409)
  assert.deepEqual(snapshot(),before)
  signal?.throwIfAborted()
  site.query(migration)
  if(installedStrict){
    const strict=()=>site.query(`SELECT count(*)=3 FROM pg_trigger
      WHERE tgfoid='require_register_quote()'::regprocedure
      AND tgenabled IN ('O','A') AND tgtype=7 AND tgqual IS NULL
      AND (tgrelid,tgname) IN (('checkouts'::regclass,'register_checkout'),
        ('cash_intents'::regclass,'register_quote'),
        ('checkout_requests'::regclass,'register_settlement'))`)
    assert.equal(strict(),"t")
    // Exercise the running API before upgrading the strict database.
    await request().pay(409)
    assert.deepEqual(snapshot(),before)
    const strictPaid=request()
    await strictPaid.prepare()
    const strictReceipt=await strictPaid.pay(201)
    before=snapshot()
    const commit=stageReview(site)
    // An aborted upgrade must leave the strict writer and its replay path usable.
    assert.equal(strict(),"t")
    assert.deepEqual(await strictPaid.pay(201),strictReceipt)
    await request().pay(409)
    signal?.throwIfAborted()
    await site.upgradeRuntime(commit)
    manager=token(site.jwt,site.site,"staff-manager-a",2)
    assert.equal(strict(),"t")
    assert.deepEqual(await strictPaid.pay(201),strictReceipt)
    assertReviewGrants(site)
    console.log(site.site,"installed 0007 to 0008 abort and reapply preserved records, sequences and grants")
  }
  assert.deepEqual(await paid.pay(201),receipt)
  assert.deepEqual(await released.release(revision),audit)
  const original=allocation(site)
  await released.pay(409)
  assert.equal(allocation(site),original)
  await request().pay(409)
  assert.equal(allocation(site),original)
  assert.deepEqual(snapshot(),before)
  if(installedStrict){
    await pending.pay(409)
    assert.deepEqual(snapshot(),before)
    console.log(site.site,"unversioned pending intent held without allocation")
    return
  }
  const settled=await pending.pay(201)
  assert.equal(settled.totalSen,1500)
  const after=snapshot()
  assert.deepEqual(await pending.pay(201),settled)
  assert.deepEqual(snapshot(),after)
  console.log(site.site,"legacy replay, release, old-client rejection and pending payment passed")
}
