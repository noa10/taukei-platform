import {chromium} from 'playwright-core'
import assert from 'node:assert/strict'
import {createUpstreamRelay} from '../../../scripts/station-upstream.mjs'
import {closeBrowserServerWithin} from '../../../scripts/close-bounded.mjs'
import {combineHarnessFailures,readStationFixtures} from '../../../scripts/station-harness.mjs'

// Read every credential before starting a child process. A missing or busy
// fixture therefore cannot strand a browser outside the protected cleanup.
const fixtures=readStationFixtures(process.argv[2])
const fixture=name=>fixtures[name]
const fault=process.env.STATION_HARNESS_FAULT
const practiceSale=process.env.PRACTICE_SALE==='yes'
if(practiceSale)assert.equal(process.env.STATION_OPENING_PROFILE,'legacy-preopened',
  'The legacy cash fixture opens morning through its independently tested server API')
const reconciliationDropped=Promise.withResolvers()
reconciliationDropped.promise.catch(()=>{})
let browser,server,upstream,failure,cleanupFailure,forwardedPractice=0
try {
  upstream=createUpstreamRelay({ca:fixture('ca.crt'),cert:fixture('till.crt'),key:fixture('till.key'),port:14351})
  // Retain the owning server for graceful close and its bounded kill fallback.
  server=await chromium.launchServer({channel:'chrome',headless:true})
  browser=await chromium.connect(server.wsEndpoint())
  const context=await browser.newContext({viewport:{width:1100,height:760}})
  const page=await context.newPage()
  page.setDefaultTimeout(5000)
  const waitForStationLockRelease=target=>target.waitForFunction(async()=>
    (await navigator.locks.query()).held.every(lock=>lock.name!=='taukei.station.central'),undefined,{timeout:5000})
  const attempts=[]
  const sales=[]
  const receipts=[]
  const reconciles=[]
  const practiceRequests=[]
  const quoteRequests=[]
  let lookups=0, dropPractice=false, dropReconciliation=true, scopeReads=0
  const routeHandler=async route=>{
    const r=route.request(), url=new URL(r.url())
    try {
      assert.equal(url.origin,'https://pos.example.org')
      if(/^\/(station\.html|tauke-receipt-logo\.svg|assets\/[\w.-]+)$/.test(url.pathname)){
        return await route.fulfill({path:new URL('../dist'+url.pathname,import.meta.url).pathname})
      }
      if(url.pathname==='/api/v1/catalog/opening/scope'){
        assert.ok(practiceSale);assert.equal(r.method(),'GET');scopeReads++
        const result=await upstream.forward({pathname:url.pathname,method:r.method(),targetHost:url.hostname,authorization:r.headers().authorization})
        assert.equal(result.status,404);return await route.fulfill(result)
      }
      assert.ok(!['/api/v1/catalog/open','/api/v1/catalog/opening','/api/v1/catalog/opening/lookup','/api/v1/catalog/opening/reconcile'].includes(url.pathname),
        'Legacy preopened browser must never fall back or submit a typed opening without scope')
      if(!['/api/v1/catalog','/api/v1/catalog/quote','/api/v1/catalog/recover','/api/v1/catalog/practice','/api/v1/catalog/receipt','/api/v1/catalog/reconcile'].includes(url.pathname))return await route.abort()
      if(url.pathname.endsWith('/receipt'))receipts.push(r.postDataJSON())
      if(url.pathname.endsWith('/reconcile'))reconciles.push(r.postDataJSON())
      if(url.pathname.endsWith('/practice'))practiceRequests.push(r.postDataJSON())
      if(url.pathname.endsWith('/quote'))quoteRequests.push(r.postData())
      if(url.pathname.endsWith('/practice')&&dropPractice)return await route.abort()
      if(url.pathname.endsWith('/practice')&&r.postDataJSON().tenderedSen===2000){
        await upstream.waitForRelease()
        if(upstream.isStopped())return await route.abort()
      }
      if(url.pathname.endsWith('/practice'))forwardedPractice++
      const result=await upstream.forward({pathname:url.pathname,method:r.method(),
        targetHost:url.hostname,authorization:r.headers().authorization,body:r.postData()})
      if(url.pathname.endsWith('/practice')&&r.postDataJSON().tenderedSen===3000)
        return await route.fulfill(result)
      if(url.pathname.endsWith('/receipt')&&!sales.length){
        assert.equal(result.status,409)
        return await route.fulfill(result)
      }
      assert.equal(result.status,200)
      if(url.pathname.endsWith('/quote')){
        attempts.push(r.postData())
        if(attempts.length===1)return await route.abort()
      }
      if(url.pathname.endsWith('/practice')){
        sales.push(JSON.parse(result.body))
        return await route.abort()
      }
      if(url.pathname.endsWith('/receipt')&&JSON.parse(result.body).status!=='abandoned'){
        assert.deepEqual(JSON.parse(result.body),sales[0])
        if(++lookups===1)result.body=JSON.stringify({...sales[0],totalSen:1400,changeSen:600})
      }
      if(url.pathname.endsWith('/reconcile')&&dropReconciliation){
        dropReconciliation=false
        assert.equal(JSON.parse(result.body).status,'abandoned')
        await page.getByText('Checking practice receipt…').waitFor()
        await route.abort()
        reconciliationDropped.resolve()
        return
      }
      await route.fulfill(result)
    }catch(error){
      reconciliationDropped.reject(error)
      throw error
    }
  }
  await context.route('**/*',routeHandler)
  await page.goto('https://pos.example.org/station.html')
  const ownerToken=fixture('h').toString().trim().split(' ').at(-1)
  await page.fill('#shift','morning')
  if(practiceSale){
    // Existing legacy fixture has already opened morning through /open. Prove
    // the replacement typed UI refuses the disabled scope without fallback,
    // then explicitly use ordinary Connect for the existing shift.
    await page.check('#openShift')
    await page.fill('#opening','200.00')
    await page.fill('#token',ownerToken)
    await page.click('#connect')
    await page.getByText(/Practice opening not sent/).waitFor()
    await waitForStationLockRelease(page)
    assert.equal(scopeReads,1)
    assert.equal(await page.evaluate(()=>localStorage.getItem('taukei.opening.central')),null)
    assert.equal(await page.isVisible('#workspace'),false)
    await page.uncheck('#openShift')
    await page.fill('#shift','morning')
    console.log('Actual legacy profile disabled typed opening; no opening POST/fallback, ordinary Connect to independently opened shift')
  }
  await page.fill('#token',ownerToken)
  await page.click('#connect')
  await page.fill('#search','none')
  await page.getByText('No matching items.').waitFor()
  await page.fill('#search','rice')
  await page.getByRole('checkbox').check()
  for(let i=0;i<2;i++)await page.getByText('Add to ticket').click()
  await page.getByText('2 × Rice + Egg').waitFor()
  await page.locator('#categories button').nth(1).click()
  assert.equal(await page.locator('#categories button').nth(1).getAttribute('aria-pressed'),'true')
  await page.getByRole('checkbox').uncheck()
  await page.getByText('Add to ticket').click()
  assert.equal(await page.locator('#lines .row').count(),2)
  assert.equal(await page.textContent('#estimate'),'Estimated total · RM18.00')
  await page.getByRole('button',{name:'Remove Rice',exact:true}).click()
  await page.getByRole('button',{name:'Edit Rice + Egg'}).click()
  await page.locator('#products input[type=checkbox]').uncheck()
  await page.getByText('Save changes').click()
  assert.equal(await page.textContent('#estimate'),'Estimated total · RM10.00')
  await page.getByRole('button',{name:'Edit Rice',exact:true}).click()
  await page.locator('#products input[type=checkbox]').check()
  await page.getByText('Save changes').click()
  assert.equal(await page.textContent('#estimate'),'Estimated total · RM13.00')
  await page.click('#quote')
  await page.getByText('Retry price check').click()
  await page.getByText('Quoted total · RM13.00').waitFor()
  assert.equal(attempts.length,2)
  assert.equal(attempts[0],attempts[1])
  assert.deepEqual(await page.evaluate(()=>Object.values(sessionStorage)),[JSON.parse(attempts[0]).requestId])
  await page.reload()
  await page.fill('#shift','morning')
  await page.fill('#token',ownerToken)
  await page.click('#connect')
  await page.click('#recover')
  await page.getByText('Quoted total · RM13.00').waitFor()
  assert.equal(attempts.length,2)
  await page.fill('#tender','5.004')
  assert.equal(await page.textContent('#change'),'Enter a valid amount')
  await page.getByText('RM10',{exact:true}).click()
  assert.equal(await page.textContent('#change'),'Short by RM3.00')
  await page.getByText('RM20',{exact:true}).click()
  assert.equal(await page.textContent('#change'),'Change · RM7.00')
  for(const width of [1100,390]){
    await page.setViewportSize({width,height:844})
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
    if(process.env.STATION_PREVIEW)await page.screenshot({path:process.env.STATION_PREVIEW+width+'.png',fullPage:true})
  }
  if(practiceSale){
    const clone=await context.newPage()
    clone.setDefaultTimeout(5000)
    await clone.goto(page.url())
    await clone.evaluate(entries=>Object.assign(sessionStorage,entries),
      await page.evaluate(()=>({...sessionStorage})))
    await clone.fill('#shift','morning')
    await clone.fill('#token',ownerToken)
    await clone.click('#connect')
    await clone.click('#recover')
    await clone.getByText('Quoted total · RM13.00').waitFor()
    await clone.fill('#tender','30')
    const started=page.waitForRequest('**/catalog/practice')
    await page.click('#practice')
    await started
    if(fault==='while-gated')
      throw new Error('Injected early assertion failure while sale reply is gated')
    // The in-flight sale holds the app's exclusive station lock, so another
    // tab in this browser session cannot start a second operation.
    assert.deepEqual(await page.evaluate(async()=>(await navigator.locks.query()).held.map(lock=>lock.name)),
      ['taukei.station.central'])
    const blocked={practiceRequests:practiceRequests.length,sales:sales.length}
    await clone.click('#practice')
    await clone.getByText('Another station tab is busy. Retry when it finishes.').waitFor()
    assert.equal(practiceRequests.length,blocked.practiceRequests)
    assert.equal(sales.length,blocked.sales)
    assert.equal(await clone.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending')),null)
    assert(await clone.isVisible('#workspace'))
    assert.deepEqual(await page.evaluate(async()=>(await navigator.locks.query()).held.map(lock=>lock.name)),
      ['taukei.station.central'])
    // Synthetic race injection: a separate browser context has its own lock
    // manager. Copying the pending reference into it simulates a reload/client
    // looking up the receipt before the gated POST reaches the database; this
    // injected state does not test Web Lock behavior.
    const raceContext=await browser.newContext({viewport:{width:1100,height:760}})
    let pending
    try {
      await raceContext.route('**/*',routeHandler)
      const racePage=await raceContext.newPage()
      racePage.setDefaultTimeout(5000)
      await racePage.goto(page.url())
      await racePage.evaluate(entries=>Object.assign(sessionStorage,entries),
        await page.evaluate(()=>({...sessionStorage})))
      await racePage.fill('#shift','morning')
      await racePage.fill('#token',ownerToken)
      await racePage.click('#connect')
      await racePage.getByText(/Hold for review/).waitFor()
      assert(await racePage.isHidden('#next'))
      pending=await racePage.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending'))
      console.log('Receipt lookup returned 409 before delayed sale reached server, pending reference held')
    } finally {
      await raceContext.close()
    }
    upstream.release()
    await page.getByText('Practice sale unconfirmed').waitFor()
    assert.equal(sales[0].requestId,pending)
    // The unconfirmed UI appears before stationOperation releases its lock.
    await waitForStationLockRelease(page)
    const conflict=clone.waitForResponse(r=>r.url().endsWith('/practice'))
    await clone.click('#practice')
    assert.equal((await conflict).status(),409)
    await clone.getByText('Hold for review. Check the original receipt before continuing.').waitFor()
    assert.equal(await clone.locator('#notice').textContent(),'')
    assert(await clone.isHidden('#next'))
    assert.equal(await clone.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending')),sales[0].requestId)
    await clone.close()
    // Lock-release check only: a fresh tab without copied session data logs in
    // after the owner finishes. It has no pending reference, so receipt
    // recovery is checked on the original page below.
    await waitForStationLockRelease(page)
    const freshLogin=await context.newPage()
    freshLogin.setDefaultTimeout(5000)
    await freshLogin.goto(page.url())
    await freshLogin.fill('#shift','morning')
    await freshLogin.fill('#token',ownerToken)
    await freshLogin.click('#connect')
    await freshLogin.locator('#workspace').waitFor({state:'visible'})
    assert(await freshLogin.isHidden('#login'))
    assert.equal(await freshLogin.getByText('Another station tab is busy. Retry when it finishes.').count(),0)
    // The workspace appears before that login callback releases its lock.
    await waitForStationLockRelease(freshLogin)
    assert.deepEqual(await freshLogin.evaluate(async()=>(await navigator.locks.query()).held),[])
    await freshLogin.close()
    // Authentic recovery path: the original page still holds the pending
    // reference written by its own sale. A mismatched receipt must hold
    // unresolved without clearing that reference or creating another sale;
    // a second lookup must verify the exact receipt.
    await page.reload()
    await page.fill('#shift','morning')
    await page.fill('#token',fixture('h').toString().trim().split(' ').at(-1))
    await page.click('#connect')
    await page.getByText('Practice sale unconfirmed').waitFor()
    assert(await page.isHidden('#next'))
    assert.equal(await page.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending')),sales[0].requestId)
    assert.equal(sales.length,1)
    await page.click('#lookup')
    await page.getByText('Total RM13.00 · Tender RM20.00 · Change RM7.00').waitFor()
    assert.equal(sales.length,1)
    assert.equal(await page.textContent('#result'),'Practice receipt · '+sales[0].receiptId.slice(-12))
    await page.click('#next')
    assert.equal(await page.evaluate(()=>sessionStorage.length),0)
    console.log('Recovered committed practice receipt after lost response')
    await page.getByRole('checkbox').check()
    await page.getByText('Add to ticket').click()
    await page.click('#quote')
    await page.getByText('RM20',{exact:true}).click()
    dropPractice=true
    await page.click('#practice')
    await page.getByText('Practice sale unconfirmed').waitFor()
    const pendingId=await page.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending'))
    assert(pendingId)
    const replyDeadline=setTimeout(
      ()=>reconciliationDropped.reject(new Error('Timed out waiting to drop the reconciliation reply')),
      5000)
    await Promise.all([
      page.getByRole('button',{name:'Close if unpaid'}).click(),
      reconciliationDropped.promise
    ]).finally(()=>clearTimeout(replyDeadline))
    await page.getByText('Practice sale unconfirmed').waitFor()
    assert(await page.isHidden('#next'))
    assert.equal(await page.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending')),pendingId)
    const beforeReload={receipts:receipts.length,reconciles:reconciles.length,sales:sales.length,
      practiceRequests:structuredClone(practiceRequests),quoteRequests:structuredClone(quoteRequests)}
    assert.equal(beforeReload.reconciles,1)
    assert.equal(reconciles.at(-1).requestId,pendingId)
    assert.equal(reconciles.at(-1).shiftId,'morning')
    assert.equal(beforeReload.practiceRequests.at(-1).requestId,pendingId)
    assert.equal(beforeReload.practiceRequests.at(-1).shiftId,'morning')
    await page.reload()
    await page.fill('#shift','morning')
    await page.fill('#token',ownerToken)
    await page.click('#connect')
    await page.getByText('Unpaid practice ticket closed').waitFor()
    assert.equal(receipts.length,beforeReload.receipts+1)
    assert.equal(receipts.at(-1).requestId,pendingId)
    assert.equal(receipts.at(-1).shiftId,'morning')
    assert.equal(reconciles.length,beforeReload.reconciles)
    assert.equal(sales.length,beforeReload.sales)
    assert.deepEqual(practiceRequests,beforeReload.practiceRequests)
    assert.deepEqual(quoteRequests,beforeReload.quoteRequests)
    assert.equal(await page.evaluate(()=>sessionStorage.getItem('taukei.quote.central.pending')),pendingId)
    assert(await page.isVisible('#next'))
    await page.click('#next')
    assert.equal(await page.evaluate(()=>sessionStorage.length),0)
    console.log('Closed an unpaid practice ticket and cleared its pending reference')
  }else{
    await page.getByRole('button',{name:'Decrease Rice'}).click()
    await page.getByText('1 × Rice + Egg').waitFor()
    assert.equal(await page.textContent('#change'),'')
    assert.equal(await page.inputValue('#tender'),'')
    assert.equal(await page.textContent('#total'),'')
    await page.getByRole('button',{name:'Increase Rice'}).click()
    await page.getByText('2 × Rice + Egg').waitFor()
    await page.getByText('Remove').click()
    assert.equal(await page.textContent('#total'),'')
  }
  await page.click('#lock')
  assert.equal(await page.inputValue('#token'),'')
  assert.equal(await page.textContent('#products'),'')
  assert.ok(!(await page.content()).includes(ownerToken))
  assert.equal(await page.evaluate(()=>localStorage.length+sessionStorage.length),0)
  console.log('Station Chrome passed search, modifier, retry, reload recovery, tender, quantity, price, edit, mobile width and lock')
} catch(error) {
  failure=error
} finally {
  upstream?.stop()
  reconciliationDropped.resolve()
  if(server){
    try {
      await closeBrowserServerWithin(server,5000,2000)
    } catch(error) {
      cleanupFailure=error
    }
  }
}
const harnessFailure=combineHarnessFailures(failure,cleanupFailure)
if(fault==='while-gated'&&!cleanupFailure){
  assert.equal(failure?.message,'Injected early assertion failure while sale reply is gated')
  assert.equal(forwardedPractice,0,'A gated request released during cleanup must never reach the service')
  console.log('Station cleanup cancelled the gated sale without forwarding it')
}else if(harnessFailure){
  throw harnessFailure
}
