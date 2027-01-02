import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {readFileSync,realpathSync} from 'node:fs'
import {join} from 'node:path'
import {userInfo} from 'node:os'
import {X509Certificate} from 'node:crypto'
import {chromium} from 'playwright-core'
import {build} from 'vite'
import {createUpstreamRelay} from '../../../scripts/station-upstream.mjs'
import {closeBrowserServerWithin} from '../../../scripts/close-bounded.mjs'
import {combineHarnessFailures} from '../../../scripts/station-harness.mjs'
import {token} from '../../../scripts/token.mjs'

const dir=realpathSync(process.argv[2])
assert.match(dir,/^\/(?:private\/)?tmp\/m1-web-opening\.[A-Za-z0-9]+$/)
const dbEnv={...process.env,PGHOST:dir,PGPORT:'5432',PGDATABASE:'postgres',PGUSER:userInfo().username,
  PGCONNECT_TIMEOUT:'3',PGOPTIONS:'-c statement_timeout=3000 -c lock_timeout=1000'}
for(const key of ['PGHOSTADDR','PGSERVICE','PGSERVICEFILE','PGTARGETSESSIONATTRS','PGPASSWORD','PGPASSFILE','PGSSLMODE'])delete dbEnv[key]
const sql=statement=>execFileSync('psql',['-XAt','-v','ON_ERROR_STOP=1','-c',statement],{encoding:'utf8',env:dbEnv,timeout:5000,killSignal:'SIGKILL'}).trim()
assert.equal(realpathSync(sql('SHOW data_directory')),realpathSync(join(dir,'db')))
assert.equal(sql('SELECT installation_id FROM installations'),'central')
const read=name=>readFileSync(join(dir,name))
const port=Number(process.env.OPENING_BROWSER_PORT)
assert.ok(Number.isInteger(port)&&port>1024&&port<=65535)
const fingerprint=process.env.OPENING_BROWSER_TILL_PIN
assert.match(fingerprint,/^(?:[0-9A-F]{2}:){31}[0-9A-F]{2}$/)
const originalVersion=Number(sql("SELECT session_version FROM staff WHERE id='clerk'"))
const bearer=version=>token(process.env.OPENING_BROWSER_SECRET,'central','clerk',version)
const oldBearer=bearer(originalVersion)
const key='taukei.opening.central'
const requestOf=r=>({intentId:r.intentId,shiftId:r.shiftId,openingSen:r.openingSen,expectedScope:{
  installationId:r.installationId,outletId:r.outletId,staffId:r.staffId,sessionVersion:r.sessionVersion,deviceFingerprint:r.deviceFingerprint,
}})
const financial=()=>sql(`SELECT jsonb_build_object('orders',(SELECT count(*) FROM orders),'payments',(SELECT count(*) FROM payments),'receipts',(SELECT count(*) FROM receipts),'checkouts',(SELECT count(*) FROM checkouts),'items',(SELECT count(*) FROM order_items),'allocations',(SELECT count(*) FROM payment_allocations),'outbox',(SELECT count(*) FROM outbox_events),'orderSeq',(SELECT jsonb_build_object('last_value',last_value,'is_called',is_called) FROM order_number_seq),'receiptSeq',(SELECT jsonb_build_object('last_value',last_value,'is_called',is_called) FROM receipt_number_seq))`)
const initialFinancial=financial()
const openingState=()=>sql(`SELECT jsonb_build_object('intents',(SELECT jsonb_agg(to_jsonb(i) ORDER BY i.intent_id) FROM practice_opening_intents i),'shifts',(SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id) FROM shifts s),'quotes',(SELECT jsonb_agg(to_jsonb(q) ORDER BY to_jsonb(q)) FROM station_quotes q))`)
const sameAuthority=(record,decision)=>{
  assert.match(record.intentId,/^[0-9a-f-]{36}$/)
  assert.match(record.shiftId,/^[A-Za-z0-9_-]{1,100}$/)
  const row=JSON.parse(sql(`SELECT to_jsonb(i) FROM practice_opening_intents i WHERE intent_id='${record.intentId}'`))
  assert.equal(row.site_id,record.installationId)
  assert.equal(row.outlet_id,record.outletId)
  assert.equal(row.staff_id,record.staffId)
  assert.equal(row.session_version,record.sessionVersion)
  assert.equal(row.device_fingerprint,record.deviceFingerprint)
  assert.equal(row.shift_id,record.shiftId)
  assert.equal(row.opening_sen,record.openingSen)
  assert.equal(row.decision,decision)
  assert.equal(row.committed_shift_id,decision==='COMMITTED'?record.shiftId:null)
  if(decision==='COMMITTED')assert.equal(sql(`SELECT count(*) FROM shifts WHERE id='${record.shiftId}' AND staff_id='clerk' AND outlet_id='outlet-central' AND opening_float_sen=${record.openingSen} AND opened_at=(SELECT opened_at FROM practice_opening_intents WHERE intent_id='${record.intentId}')`),'1')
  else assert.equal(sql(`SELECT count(*) FROM shifts WHERE id='${record.shiftId}'`),'0')
}
process.env.VITE_TAUKEI_INSTALLATION_ID='central'
process.env.VITE_TAUKEI_STAFF_HOST='pos.example.org'
process.env.VITE_TAUKEI_CASH_LAB='synthetic'
const {output}=await build({logLevel:'error',build:{write:false,rollupOptions:{input:'station.html'}}})
let server,failure,cleanupFailure,routeFailure
const till=createUpstreamRelay({ca:read('ca.crt'),cert:read('till.crt'),key:read('till.key'),port})
const other=createUpstreamRelay({ca:read('ca.crt'),cert:read('other.crt'),key:read('other.key'),port})
const requests=[]
let dropBefore=false,holdCommitted,committed,relay=till,swapBeforeOpening=false,swapped
try{
  server=await chromium.launchServer({channel:'chrome',headless:true})
  const browser=await chromium.connect(server.wsEndpoint())
  const context=await browser.newContext()
  await context.route('**/*',async route=>{
    try{
      const r=route.request(),url=new URL(r.url())
      assert.equal(url.origin,'https://pos.example.org')
      const asset=output.find(f=>'/'+f.fileName===url.pathname)
      if(asset)return route.fulfill({body:asset.code??asset.source,contentType:asset.code?'text/javascript':url.pathname.endsWith('.css')?'text/css':'text/html'})
      if(!url.pathname.startsWith('/api/v1/catalog'))return await route.abort()
      const path=url.pathname.replace('/api/v1/catalog','')
      assert.ok(['','/opening/scope','/opening','/opening/lookup','/opening/reconcile','/quote'].includes(path),`Unexpected API route ${path}`)
      const body=r.method()==='POST'?r.postDataJSON():undefined
      requests.push({path,body})
      if(['/opening','/opening/lookup','/opening/reconcile'].includes(path)){
        const raw=await r.frame().page().evaluate(k=>localStorage.getItem(k),key)
        assert.deepEqual(requestOf(JSON.parse(raw)),body,'exact persisted scope on every typed POST')
      }
      if(path==='/opening'){
        const raw=await r.frame().page().evaluate(k=>localStorage.getItem(k),key)
        const record=JSON.parse(raw)
        assert.equal(record.deviceFingerprint,fingerprint)
        assert.equal(record.sessionVersion,originalVersion)
        if(swapBeforeOpening){
          swapBeforeOpening=false
          // Only this POST crosses to the other enrolled mTLS identity.
          // The preceding scope and saved request remain bound to till.
          assert.equal(relay,till)
          const result=await other.forward({method:r.method(),pathname:url.pathname,targetHost:url.hostname,authorization:r.headers().authorization,body:r.postData()})
          swapped={record,raw,status:result.status,code:JSON.parse(result.body).code}
          return await route.fulfill(result)
        }
        if(dropBefore){dropBefore=false;return await route.abort()}
        if(holdCommitted){
          const held=holdCommitted
          holdCommitted=undefined
          const result=await till.forward({method:r.method(),pathname:url.pathname,targetHost:url.hostname,authorization:r.headers().authorization,body:r.postData()})
          assert.equal(result.status,200)
          committed.resolve({record,raw,result})
          await held.promise
          return await route.abort()
        }
      }
      return await route.fulfill(await relay.forward({method:r.method(),pathname:url.pathname,targetHost:url.hostname,authorization:r.headers().authorization,body:r.postData()}))
    }catch(error){routeFailure??=error;await route.abort().catch(()=>{})}
  })
  const newTab=async()=>{const p=await context.newPage();p.setDefaultTimeout(5000);await p.goto('https://pos.example.org/station.html');return p}
  const raw=p=>p.evaluate(k=>localStorage.getItem(k),key)
  const submit=async(p,auth=oldBearer)=>{
    await p.fill('#token',auth);await p.click('#connect')
    await p.waitForFunction(()=>!document.querySelector('#connect').disabled||document.querySelector('#login').hidden)
    await p.waitForFunction(async()=>!(await navigator.locks.query()).held.some(l=>l.name==='taukei.station.central'))
  }
  const start=async(p,id,amount)=>{await p.fill('#shift',id);await p.check('#openShift');await p.fill('#opening',amount);await submit(p)}
  const opens=()=>requests.filter(r=>r.path==='/opening').length
  const lookups=()=>requests.filter(r=>r.path==='/opening/lookup').length
  const reconciles=()=>requests.filter(r=>r.path==='/opening/reconcile').length
  const page=await newTab()
  committed=Promise.withResolvers();holdCommitted=Promise.withResolvers();const release=holdCommitted
  await page.fill('#shift','browser-one');await page.check('#openShift');await page.fill('#opening','200.00');await page.fill('#token',oldBearer);await page.click('#connect')
  let saved
  try{
    let timer
    try{saved=await Promise.race([committed.promise,new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('Opening response did not commit before deadline')),10000)})])}
    finally{clearTimeout(timer)}
    sameAuthority(saved.record,'COMMITTED')
    assert.equal(JSON.parse(saved.result.body).status,'open')
    const contender=await newTab();await contender.fill('#token',oldBearer);await contender.click('#connect')
    await contender.waitForFunction(()=>document.querySelector('#notice').textContent.includes('busy'))
    assert.equal(opens(),1);assert.equal(lookups(),0);await contender.close()
  }finally{release.resolve()}
  await page.waitForFunction(()=>document.querySelector('#notice').textContent.includes('unconfirmed'))
  assert.equal(await raw(page),saved.raw)
  const cold=await newTab();await submit(cold);await cold.waitForSelector('#workspace')
  assert.equal(await raw(cold),null);assert.equal(opens(),1);assert.equal(lookups(),1)
  assert.equal(financial(),initialFinancial)
  await cold.getByRole('button',{name:'Add to ticket · Rice'}).click();await cold.click('#quote');await cold.getByText(/Quoted total/).waitFor()
  assert.equal(sql("SELECT count(*) FROM station_quotes WHERE shift_key='browser-one'"),'1')
  await page.close();await cold.click('#lock')
  // Historical closure is an administrator-controlled disposable fixture only.
  sql("UPDATE shifts SET closed_at=clock_timestamp() WHERE id='browser-one'")
  await cold.evaluate(({key,saved})=>{localStorage.setItem(key,saved);sessionStorage.clear()},{key,saved:saved.raw})
  await cold.reload();await submit(cold);await cold.getByText(/shift is closed/).waitFor()
  assert.equal(await raw(cold),null);assert.equal(await cold.isVisible('#workspace'),false);sameAuthority(saved.record,'COMMITTED')
  assert.equal(opens(),1)
  // The second enrolled certificate is independently authorized for the
  // same cashier. Change peer after actual scope GET but before first POST.
  const otherScope=await other.forward({method:'GET',pathname:'/api/v1/catalog/opening/scope',targetHost:'pos.example.org',authorization:'Bearer '+oldBearer})
  assert.equal(otherScope.status,200)
  assert.deepEqual(JSON.parse(otherScope.body),{schemaVersion:1,installationId:'central',outletId:'outlet-central',staffId:'clerk',
    sessionVersion:originalVersion,deviceFingerprint:new X509Certificate(read('other.crt')).fingerprint256,openingEvidenceEligible:true})
  assert.notEqual(JSON.parse(otherScope.body).deviceFingerprint,fingerprint)
  const beforeSwap=openingState(),beforeSwapFinance=financial(),beforeSwapLookup=lookups(),beforeSwapReconcile=reconciles()
  swapBeforeOpening=true
  await start(cold,'browser-scope-swap','4.00')
  assert.equal(swapped.status,403)
  assert.equal(swapped.code,'STAFF_FORBIDDEN')
  assert.equal(await raw(cold),swapped.raw)
  assert.equal(await cold.isVisible('#workspace'),false)
  assert.equal(await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).isVisible(),false)
  assert.equal(openingState(),beforeSwap)
  assert.equal(financial(),beforeSwapFinance)
  assert.equal(lookups(),beforeSwapLookup);assert.equal(reconciles(),beforeSwapReconcile)
  assert.equal(opens(),2)
  // Wrong fresh scope cannot rebind the saved request or query its decision.
  relay=other;await submit(cold)
  assert.equal(await raw(cold),swapped.raw)
  assert.equal(lookups(),beforeSwapLookup);assert.equal(reconciles(),beforeSwapReconcile)
  assert.equal(openingState(),beforeSwap)
  assert.equal(financial(),beforeSwapFinance)
  // Original scope can check, but cannot automatically replay or fence.
  relay=till;await submit(cold)
  await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).waitFor()
  assert.equal(await raw(cold),swapped.raw)
  assert.equal(lookups(),beforeSwapLookup+1);assert.equal(reconciles(),beforeSwapReconcile)
  assert.equal(openingState(),beforeSwap);assert.equal(financial(),beforeSwapFinance)
  assert.equal(await cold.isVisible('#workspace'),false)
  await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).click();await submit(cold)
  await cold.getByText(/no shift opened/).waitFor()
  assert.equal(await raw(cold),null)
  assert.equal(await cold.isVisible('#workspace'),false)
  assert.equal(reconciles(),beforeSwapReconcile+1);assert.equal(opens(),2)
  sameAuthority(swapped.record,'FENCED_NO_OPENING');assert.equal(financial(),beforeSwapFinance)
  console.log('Real scope A -> first opening POST B: authorized device mismatch 403, original journal retained and DB unchanged; only exact scope A explicit reconciliation creates fence')
  // Client-side loss before transport: lookup is incomplete, only the operator's
  // explicit second action records a real fence. No shift/financial rows are added.
  dropBefore=true;await start(cold,'browser-fence','5.00')
  await cold.waitForFunction(()=>document.querySelector('#notice').textContent.includes('unconfirmed'))
  const fencedRaw=await raw(cold),fenced=JSON.parse(fencedRaw)
  assert.equal(sql(`SELECT count(*) FROM practice_opening_intents WHERE intent_id='${fenced.intentId}'`),'0')
  await submit(cold);await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).waitFor()
  assert.equal(await raw(cold),fencedRaw);assert.equal(reconciles(),1)
  await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).click();await submit(cold);await cold.getByText(/no shift opened/).waitFor()
  assert.equal(await raw(cold),null);assert.equal(await cold.isVisible('#workspace'),false);assert.equal(reconciles(),2)
  sameAuthority(fenced,'FENCED_NO_OPENING')
  const delayed=await till.forward({method:'POST',pathname:'/api/v1/catalog/opening',targetHost:'pos.example.org',authorization:'Bearer '+oldBearer,body:JSON.stringify(requestOf(fenced))})
  assert.equal(delayed.status,409);sameAuthority(fenced,'FENCED_NO_OPENING');assert.equal(financial(),initialFinancial)
  // Same authenticated staff on a different enrolled certificate, then a
  // rotated staff token: both must keep the old journal without sending lookup/fence.
  dropBefore=true;await start(cold,'browser-rotated','7.00')
  const rotatedRaw=await raw(cold),rotated=JSON.parse(rotatedRaw)
  const before=lookups()
  relay=other;await submit(cold);assert.equal(await raw(cold),rotatedRaw);assert.equal(lookups(),before)
  relay=till
  sql("UPDATE staff SET session_version=session_version+1 WHERE id='clerk'")
  const version=Number(sql("SELECT session_version FROM staff WHERE id='clerk'"));assert.ok(version>originalVersion)
  await submit(cold);assert.equal(await raw(cold),rotatedRaw);assert.equal(lookups(),before)
  await submit(cold,bearer(version));assert.equal(await raw(cold),rotatedRaw);assert.equal(lookups(),before)
  assert.equal(sql(`SELECT count(*) FROM practice_opening_intents WHERE intent_id='${rotated.intentId}'`),'0')
  assert.equal(sql("SELECT count(*) FROM shifts WHERE id='browser-rotated'"),'0')
  assert.equal(sql('SELECT count(*) FROM practice_opening_intents'),'3')
  assert.equal(sql('SELECT count(*) FROM shifts'),'1')
  assert.equal(financial(),initialFinancial)
  assert.equal(reconciles(),2);assert.equal(opens(),4)
  assert.equal(await cold.isVisible('#workspace'),false)
  if(routeFailure)throw routeFailure
  console.log('Real mTLS Chromium opening: commit/reply loss, cross-tab exclusion, cold lookup, closed history, explicit fence, wrong device and rotated session held; independent DB one shift/two fences/zero finance')
  await context.close()
}catch(error){failure=error}
finally{
  holdCommitted?.resolve();till.stop();other.stop()
  if(server)try{await closeBrowserServerWithin(server,5000,2000)}catch(error){cleanupFailure=error}
}
const combined=combineHarnessFailures(combineHarnessFailures(failure,routeFailure===failure?undefined:routeFailure),cleanupFailure)
if(combined)throw combined
