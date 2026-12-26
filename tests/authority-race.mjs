// Owner connections exist only in the local disposable native harness.
import { createRequire } from "node:module"
import { setTimeout as delay } from "node:timers/promises"
import assert from "node:assert/strict"
const {Client}=createRequire(new URL("../apps/api/package.json",import.meta.url))("pg")

export async function authorityRace(config, site, first, second, prepare) {
  const a=new Client(config), b=new Client(config)
  const revoke="UPDATE staff SET session_version=session_version+1 WHERE id='staff-cashier-a'"
  const pay=(client,id,version)=>client.query(`
    SELECT api_create_sale_scoped($1,$2,cashier,$3,NULL,checkout_id,shift_id,request_key,fingerprint,
      '[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}]'::jsonb,
      'cash',tendered_sen,now()) AS receipt FROM cash_intents WHERE checkout_id=$4`,
    [site.site,"127.0.0.1:"+site.apiPort,version,id])
  const waitBlocked=async()=>{
    for(let n=0;n<100;n++){
      if((await a.query("SELECT pg_backend_pid()=ANY(pg_blocking_pids($1)) AS waiting",[b.processID])).rows[0].waiting)return
      await delay(25)
    }
    assert.fail("Expected a blocked concurrent writer")
  }
  try {
    await a.connect()
    await b.connect()
    await b.query("SET statement_timeout='8s'")
    await a.query("BEGIN")
    const {rows:[{receipt}]}=await pay(a,first,2)
    const rotation=b.query(revoke).catch(e=>e)
    await waitBlocked()
    await a.query("COMMIT")
    assert.equal((await rotation).rowCount,1)
    await prepare()
    // Force an additional revocation
    // before allowing its caller to read the staff generation.
    await a.query("BEGIN")
    await a.query(revoke)
    const denied=pay(b,second,3).catch(e=>e)
    await waitBlocked()
    await a.query("COMMIT")
    assert.match((await denied).message,/SESSION_REVOKED/)
    return receipt
  } finally {
    await Promise.allSettled([a.end(),b.end()])
  }
}
