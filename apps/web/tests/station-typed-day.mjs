// Synthetic-only disposable integrated profile. Real browser requests use a
// local mTLS upstream relay and real PostgreSQL, never an external gateway.
import assert from 'node:assert/strict'
import {readFileSync,realpathSync,writeFileSync} from 'node:fs'
import {join} from 'node:path'
import {execFileSync} from 'node:child_process'
import {userInfo} from 'node:os'
import {chromium} from 'playwright-core'
import {build} from 'vite'
import {createUpstreamRelay} from '../../../scripts/station-upstream.mjs'
import {closeBrowserServerWithin} from '../../../scripts/close-bounded.mjs'
import {combineHarnessFailures} from '../../../scripts/station-harness.mjs'

const dir=realpathSync(process.argv[2])
assert.match(dir,/^\/(?:private\/)?tmp\/bakaris-http\.[A-Za-z0-9]+$/)
const port=Number(process.argv[3])
assert.ok(Number.isInteger(port)&&port>1024&&port<=65535)
const site='bakaris-synthetic',host='pos.bakaris-synthetic.test',shift='typed-day',key='taukei.opening.'+site
const dbEnv={PATH:process.env.PATH,HOME:process.env.HOME,PGHOST:dir,PGPORT:'5432',PGUSER:userInfo().username,
  PGDATABASE:'postgres',PGCONNECT_TIMEOUT:'3',PGOPTIONS:'-c statement_timeout=3000 -c lock_timeout=1000'}
const sql=statement=>execFileSync('psql',['-XAt','-v','ON_ERROR_STOP=1','-c',statement],{env:dbEnv,encoding:'utf8',timeout:5000}).trim()
assert.equal(realpathSync(sql('SHOW data_directory')),realpathSync(join(dir,'db')))
assert.equal(sql('SELECT installation_id FROM installations'),site)
assert.equal(sql('SELECT count(*) FROM shifts'),'0')
const read=name=>readFileSync(join(dir,name))
const bearer=read('cashier').toString().trim().split(' ').at(-1)
const upstream=createUpstreamRelay({ca:read('ca.crt'),cert:read('client.crt'),key:read('client.key'),port})
Object.assign(process.env,{VITE_TAUKEI_INSTALLATION_ID:site,VITE_TAUKEI_STAFF_HOST:host,VITE_TAUKEI_CASH_LAB:'synthetic',
  TAUKEI_TEST_SYNTHETIC_STAFF:'enabled',VITE_TAUKEI_MANAGER_MODE:'read-only'})
const {output}=await build({mode:'synthetic-test',logLevel:'error',build:{write:false,rollupOptions:{input:'station.html'}}})
let server,failure,cleanupFailure,routeFailure,dropOpening=true,dropSale=true
let opening,openingReply
const sales=[],requests=[],receipts=[]
const accounting=()=>sql(`SELECT jsonb_build_object('orders',(SELECT jsonb_agg(to_jsonb(o) ORDER BY o.id) FROM orders o),
 'payments',(SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM payments p),
 'receipts',(SELECT jsonb_agg(to_jsonb(r) ORDER BY r.id) FROM receipts r),
 'allocations',(SELECT jsonb_agg(to_jsonb(a) ORDER BY to_jsonb(a)) FROM payment_allocations a),
 'orderSeq',(SELECT jsonb_build_object('last_value',last_value,'is_called',is_called) FROM order_number_seq),'receiptSeq',(SELECT jsonb_build_object('last_value',last_value,'is_called',is_called) FROM receipt_number_seq))`)
try{
  server=await chromium.launchServer({channel:'chrome',headless:true})
  const browser=await chromium.connect(server.wsEndpoint())
  const context=await browser.newContext()
  await context.route('**/*',async route=>{
    try{
      const req=route.request(),url=new URL(req.url())
      assert.equal(url.origin,'https://'+host)
      const asset=output.find(f=>'/'+f.fileName===url.pathname)
      if(asset)return await route.fulfill({body:asset.code??asset.source,contentType:asset.code?'text/javascript':url.pathname.endsWith('.css')?'text/css':'text/html'})
      const prefix='/api/v1/catalog'
      if(!url.pathname.startsWith(prefix))return await route.abort()
      const path=url.pathname.slice(prefix.length)
      assert.ok(['','/opening/scope','/opening','/opening/lookup','/quote','/practice','/receipt'].includes(path),`Unexpected route ${path}`)
      const body=req.method()==='POST'?req.postDataJSON():undefined
      requests.push({path,body})
      const page=req.frame().page()
      if(path==='/opening'||path==='/opening/lookup'){
        const raw=await page.evaluate(k=>localStorage.getItem(k),key)
        const saved=JSON.parse(raw)
        assert.deepEqual(body,{intentId:saved.intentId,shiftId:saved.shiftId,openingSen:saved.openingSen,expectedScope:{
          installationId:saved.installationId,outletId:saved.outletId,staffId:saved.staffId,sessionVersion:saved.sessionVersion,deviceFingerprint:saved.deviceFingerprint}})
        if(path==='/opening')opening={saved,raw}
        else assert.equal(raw,opening.raw)
      }
      if(path==='/practice'){
        const pending=await page.evaluate(s=>({id:sessionStorage.getItem(`taukei.quote.${s}.pending`),
          amounts:sessionStorage.getItem(`taukei.quote.${s}.pending.amounts`)}),site)
        assert.equal(pending.id,body.requestId)
        assert.equal(JSON.parse(pending.amounts)[2],body.tenderedSen)
      }
      const result=await upstream.forward({method:req.method(),pathname:url.pathname,targetHost:url.hostname,
        authorization:req.headers().authorization,body:req.postData()})
      assert.equal(result.status,200)
      if(path==='/opening'&&dropOpening){dropOpening=false;openingReply=JSON.parse(result.body);return await route.abort()}
      if(path==='/opening/lookup')assert.deepEqual(JSON.parse(result.body),openingReply)
      if(path==='/practice'){
        sales.push(JSON.parse(result.body))
        if(dropSale){dropSale=false;return await route.abort()}
      }
      if(path==='/receipt'){
        const receipt=JSON.parse(result.body);receipts.push(receipt)
        assert.deepEqual(receipt,sales.find(s=>s.requestId===body.requestId))
      }
      return await route.fulfill(result)
    }catch(error){routeFailure??=error;await route.abort().catch(()=>{})}
  })
  const page=await context.newPage();page.setDefaultTimeout(5000)
  const login=async()=>{await page.fill('#token',bearer);await page.click('#connect')}
  const lockReleased=()=>page.waitForFunction(async s=>(await navigator.locks.query()).held.every(l=>l.name!=='taukei.station.'+s),site)
  await page.goto('https://'+host+'/station.html')
  await page.fill('#shift',shift);await page.check('#openShift');await page.fill('#opening','200.00');await login()
  await page.getByText(/Practice opening unconfirmed/).waitFor();await lockReleased()
  assert.equal(await page.evaluate(k=>localStorage.getItem(k),key),opening.raw)
  assert.equal(sql(`SELECT count(*) FROM practice_opening_intents i JOIN shifts s ON s.id=i.committed_shift_id WHERE i.intent_id='${opening.saved.intentId}' AND s.id='typed-day' AND s.opening_float_sen=20000 AND i.decision='COMMITTED'`),'1')
  await page.reload();await login();await page.waitForSelector('#workspace');await lockReleased()
  assert.equal(await page.evaluate(k=>localStorage.getItem(k),key),null)
  assert.equal(requests.filter(r=>r.path==='/opening').length,1)
  assert.equal(requests.filter(r=>r.path==='/opening/lookup').length,1)
  for(let index=0;index<3;index++){
    // 2× Rice+Egg, 2× Rice+Egg, 1× Rice+Egg + 1× Rice.
    await page.getByRole('checkbox').check()
    await page.getByRole('button',{name:'Add to ticket · Rice'}).click()
    if(index===2)await page.getByRole('checkbox').uncheck()
    await page.getByRole('button',{name:'Add to ticket · Rice'}).click()
    await page.click('#quote')
    const amount=index===2?'11.50':'13.00'
    await page.getByText('Quoted total · RM'+amount).waitFor()
    await page.getByText('RM20',{exact:true}).click();await page.click('#practice')
    if(index===0){
      await page.getByText('Practice sale unconfirmed').waitFor();await lockReleased()
      const before=accounting(),pending=await page.evaluate(s=>sessionStorage.getItem(`taukei.quote.${s}.pending`),site)
      assert.equal(pending,sales[0].requestId);assert.equal(await page.isVisible('#next'),false)
      await page.reload();await page.fill('#shift',shift);await login()
      await page.getByText('Practice receipt · '+sales[0].receiptId.slice(-12)).waitFor()
      assert.equal(accounting(),before);assert.equal(sales.length,1);assert.equal(receipts.length,1)
    }else {
      await page.getByText(/^Practice receipt · /).waitFor()
      assert.equal(await page.textContent('#result'),'Practice receipt · '+sales[index].receiptId.slice(-12))
    }
    await lockReleased()
    assert.match(await page.textContent('#summary'),new RegExp(`Total RM${amount.replace('.','\\.')} · Tender RM20\\.00`))
    await page.click('#next')
    assert.equal(await page.evaluate(()=>sessionStorage.length),0)
  }
  assert.equal(sales.length,3);assert.deepEqual(sales.map(s=>s.totalSen),[1300,1300,1150])
  assert.equal(requests.filter(r=>r.path==='/practice').length,3)
  assert.equal(new Set(sales.map(s=>s.receiptId)).size,3)
  await page.click('#lock');assert.equal(await page.evaluate(()=>localStorage.length+sessionStorage.length),0)
  if(routeFailure)throw routeFailure
  writeFileSync(join(dir,'typed-day-sales.json'),JSON.stringify(sales))
  writeFileSync(join(dir,'typed-day-opening.json'),JSON.stringify(opening.saved))
  console.log('Typed Chromium: committed opening response lost and recovered once; three practice sales RM37.50; committed payment reply lost and receipt recovered without ledger changes; journals cleared only on authoritative outcomes')
  await context.close()
}catch(error){failure=error}
finally{
  upstream.stop()
  if(server)try{await closeBrowserServerWithin(server,5000,2000)}catch(error){cleanupFailure=error}
}
const combined=combineHarnessFailures(combineHarnessFailures(failure,routeFailure===failure?undefined:routeFailure),cleanupFailure)
if(combined)throw combined
