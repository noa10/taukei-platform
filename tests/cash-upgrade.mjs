// Native disposable fixtures only. Model an old application sending its
// original requests before and after a database-only cutover.
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import {randomUUID} from "node:crypto"
import {makeSaleBody} from "../scripts/auth-checks.mjs"
import {token} from "../scripts/token.mjs"

export async function cutover(site){
  const manager=token(site.jwt,site.site,"staff-manager-a")
  const request=()=>{
    const body=makeSaleBody(randomUUID(),"shift-synthetic-001")
    const key=randomUUID()
    async function send(path,status,data=body,auth=site.token){
      const response=await fetch("http://127.0.0.1:"+site.apiPort+"/api/v1/"+path,{
        method:"POST",headers:{"Content-Type":"application/json",Authorization:"Bearer "+auth,
          "Idempotency-Key":key},body:JSON.stringify(data)})
      assert.equal(response.status,status)
      return response.json()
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
  const snapshot=()=>site.query(["cash_intents","no_cash_releases","checkout_requests","receipts","payments"]
    .map(t=>"SELECT md5(string_agg(r::text,',' ORDER BY r::text)) FROM "+t+" r;").join("\n"))
  const before=snapshot()
  const migration=readFileSync("db/migrations/0007_strict_cash.sql","utf8")
  assert.match(migration,/COMMIT;\s*$/)
  site.query(migration.replace(/COMMIT;\s*$/,"ROLLBACK;"))
  assert.equal(site.query("SELECT to_regprocedure('require_register_quote()') IS NULL"),"t")
  await released.pay(409)
  assert.equal(snapshot(),before)
  site.query(migration)
  assert.deepEqual(await paid.pay(201),receipt)
  assert.deepEqual(await released.release(revision),audit)
  const allocation=()=>site.query("SELECT last_value,is_called FROM order_number_seq UNION ALL SELECT last_value,is_called FROM receipt_number_seq")
  const original=allocation()
  await released.pay(409)
  assert.equal(allocation(),original)
  await request().pay(409)
  assert.equal(allocation(),original)
  assert.equal(snapshot(),before)
  assert.equal((await pending.pay(201)).totalSen,1500)
  console.log(site.site,"legacy replay, release, old-client rejection and pending payment passed")
}
