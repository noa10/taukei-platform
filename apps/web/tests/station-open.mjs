// Actual Chromium exercises the typed opening UI against deterministic route
// fixtures. The legacy /open transport is deliberately never a fallback:
// tests/opening-evidence.sh separately verifies the default-off server contract.
import assert from 'node:assert/strict'
import {chromium} from 'playwright-core'
import {build} from 'vite'
import {randomUUID} from 'node:crypto'

const key='taukei.opening.demo',saleKey='taukei.quote.demo'
const scope={schemaVersion:1,installationId:'demo',outletId:'outlet-demo',staffId:'clerk',sessionVersion:3,
  deviceFingerprint:Array(32).fill('AB').join(':'),openingEvidenceEligible:true}
const menu={installationId:scope.installationId,outletId:scope.outletId,products:[{id:'rice',name:'Rice',priceSen:500,modifiers:[]}]}
const intent=(shiftId,openingSen=100)=>({version:1,schemaVersion:1,intentId:randomUUID(),installationId:scope.installationId,
  outletId:scope.outletId,staffId:scope.staffId,sessionVersion:scope.sessionVersion,deviceFingerprint:scope.deviceFingerprint,
  shiftId,openingSen,createdAt:new Date().toISOString()})
const requestOf=r=>({intentId:r.intentId,shiftId:r.shiftId,openingSen:r.openingSen,expectedScope:{
  installationId:r.installationId,outletId:r.outletId,staffId:r.staffId,sessionVersion:r.sessionVersion,deviceFingerprint:r.deviceFingerprint,
}})
const disposition=(r,fields={})=>({...r.expectedScope,intentId:r.intentId,shiftId:r.shiftId,openingSen:r.openingSen,
  openedAt:'2027-01-01T09:00:00.123456+00:00',practice:true,decision:'COMMITTED',status:'open',...fields})
const browser=await chromium.launch({channel:'chrome'})
try{
  for(const lab of ['', 'synthetic']){
    process.env.VITE_TAUKEI_INSTALLATION_ID='demo'
    process.env.VITE_TAUKEI_STAFF_HOST='pos.example.org'
    process.env.VITE_TAUKEI_CASH_LAB=lab
    const {output}=await build({logLevel:'error',build:{write:false,rollupOptions:{input:'station.html'}}})
    const context=await browser.newContext()
    const requests=[]
    let scopeStatus=200,scopeChange={},openingStatus=200,lookupStatus=200,lookupCode='REQUEST_INCOMPLETE',
      lookupChange={},reconcileChange={decision:'FENCED_NO_OPENING',status:'FENCED_NO_OPENING'},beforeOpen
    await context.route('**/*',async route=>{
      const r=route.request(),url=new URL(r.url())
      assert.equal(url.origin,'https://pos.example.org')
      const asset=output.find(file=>'/'+file.fileName===url.pathname)
      if(asset)return route.fulfill({body:asset.code??asset.source,contentType:asset.code?'text/javascript':url.pathname.endsWith('.css')?'text/css':'text/html'})
      const path=url.pathname.replace('/api/v1/catalog','')
      if(!url.pathname.startsWith('/api/v1/catalog'))return route.abort()
      assert.equal(r.headers().authorization,'Bearer staff')
      const body=r.method()==='POST'?r.postDataJSON():undefined
      requests.push({path,method:r.method(),body})
      const refused=(status,code='REQUEST_INCOMPLETE')=>route.fulfill({status,json:{statusCode:status,code,message:'refused'}})
      if(path==='')return route.fulfill({json:menu})
      if(path==='/opening/scope'){
        assert.equal(r.method(),'GET')
        return scopeStatus===200?route.fulfill({json:{...scope,...scopeChange}}):refused(scopeStatus,'DISABLED')
      }
      if(['/opening','/opening/lookup','/opening/reconcile'].includes(path)){
        assert.equal(r.method(),'POST')
        assert.deepEqual(Object.keys(body).sort(),['expectedScope','intentId','openingSen','shiftId'])
        assert.deepEqual(Object.keys(body.expectedScope).sort(),['deviceFingerprint','installationId','outletId','sessionVersion','staffId'])
        const saved=JSON.parse(await r.frame().page().evaluate(k=>localStorage.getItem(k),key))
        assert.deepEqual(requestOf(saved),body,'exact persisted intent and expectedScope on every typed POST')
      }
      if(path==='/opening'){
        if(beforeOpen){const action=beforeOpen;beforeOpen=undefined;return action(route,body)}
        return openingStatus===200?route.fulfill({json:disposition(body)}):refused(openingStatus)
      }
      if(path==='/opening/lookup')return [200,201].includes(lookupStatus)?route.fulfill({status:lookupStatus,json:disposition(body,lookupChange)}):refused(lookupStatus,lookupCode)
      if(path==='/opening/reconcile')return route.fulfill({json:disposition(body,reconcileChange)})
      if(path==='/open')assert.fail('legacy opening POST must not be used')
      if(path==='/receipt')return refused(409)
      return route.abort()
    })
    const newPage=async()=>{
      const page=await context.newPage()
      page.setDefaultTimeout(5000)
      await page.goto('https://pos.example.org/station.html')
      return page
    }
    const read=page=>page.evaluate(k=>localStorage.getItem(k),key)
    const seed=async(page,value)=>{
      await page.evaluate(({key,value})=>localStorage.setItem(key,value),{key,value})
      await page.reload()
    }
    const clearFixture=async page=>{
      await page.evaluate(k=>localStorage.removeItem(k),key)
      await page.reload()
    }
    const paths=path=>requests.filter(r=>r.path===path)
    const submit=async page=>{
      await page.fill('#token','staff');await page.click('#connect')
      await page.waitForFunction(()=>document.querySelector('#connect').disabled===false||document.querySelector('#login').hidden||document.querySelector('#notice').textContent.includes('unavailable')||document.querySelector('#notice').textContent.includes('unresolved'))
      await page.waitForFunction(async()=>!(await navigator.locks.query()).held.some(lock=>lock.name==='taukei.station.demo'))
    }
    const start=async(page,shift,amount='1')=>{
      await page.fill('#shift',shift);await page.check('#openShift');await page.fill('#opening',amount)
      await submit(page)
    }
    const page=await newPage()
    assert.equal(await page.isVisible('#openShift'),!!lab)
    // Default non-practice build and ordinary Connect stay distinct from the opening flow.
    await page.fill('#shift','existing');await submit(page);await page.waitForSelector('#workspace')
    assert.equal(paths('/opening/scope').length,0)
    if(!lab){
      await seed(page,JSON.stringify(intent('pending')))
      assert.equal(await page.locator('#connect').isDisabled(),true)
      assert.equal(await page.isVisible('#workspace'),false)
      assert.equal(paths('/opening').length,0)
      await context.close();continue
    }
    await page.click('#lock')
    // A default-off/mismatched server refuses scope: no silent legacy POST.
    scopeStatus=404
    await start(page,'disabled')
    assert.equal(paths('/opening').length,0)
    assert.equal(await read(page),null)
    assert.equal(await page.isVisible('#workspace'),false)
    scopeStatus=200
    scopeChange={deviceFingerprint:scope.deviceFingerprint.toLowerCase()}
    await start(page,'malformed-scope')
    assert.equal(paths('/opening').length,0);assert.equal(await read(page),null)
    assert.equal(await page.isVisible('#workspace'),false)
    scopeChange={}
    for(const value of ['-1','0.001','1000000']){
      await page.fill('#shift','invalid');await page.check('#openShift');await page.fill('#opening',value);await submit(page)
      assert.equal(await page.isVisible('#workspace'),false)
    }
    assert.equal(paths('/opening').length,0)

    // Typed contract intentionally replaces legacy first-refusal release.
    // A status by itself never proves the captured intent can be discarded.
    for(const refusal of [400,403,409]){
      openingStatus=refusal
      const before=paths('/opening').length
      await start(page,`typed-first-${refusal}`)
      const retained=await read(page)
      assert.ok(retained)
      assert.equal(paths('/opening').length,before+1)
      assert.equal(await page.isVisible('#workspace'),false)
      assert.equal(await page.getByRole('button',{name:'Reconcile unconfirmed opening'}).isVisible(),false)
      lookupStatus=refusal
      await submit(page)
      assert.equal(await read(page),retained)
      assert.equal(paths('/opening').length,before+1)
      assert.equal(await page.isVisible('#workspace'),false)
      // Isolated fixture cleanup only; no operator action clears a status-only hold.
      await clearFixture(page)
    }
    openingStatus=lookupStatus=200
    requests.length=0

    const other=await newPage()
    await other.fill('#shift','existing');await submit(other);await other.waitForSelector('#workspace')
    await other.getByRole('button',{name:'Add to ticket · Rice'}).click()
    const started=Promise.withResolvers(),release=Promise.withResolvers()
    beforeOpen=async(route,body)=>{started.resolve(body);await release.promise;return route.abort()}
    await page.fill('#shift','morning');await page.check('#openShift');await page.fill('#opening','999999.99')
    await page.fill('#token','staff');await page.click('#connect')
    try{
      const posted=await started.promise
      assert.equal(posted.openingSen,99999999)
      assert.equal(posted.shiftId,'morning')
      assert.deepEqual(requestOf(JSON.parse(await read(page))),posted)
      await other.waitForFunction(()=>document.querySelector('#notice').textContent.includes('pending'))
      assert.equal(await other.locator('#quote').isDisabled(),true)
      const contender=await newPage()
      await contender.fill('#token','staff');await contender.click('#connect')
      await contender.waitForFunction(()=>document.querySelector('#notice').textContent.includes('busy'))
      assert.equal(paths('/opening').length,1)
      assert.equal(paths('/opening/lookup').length,0)
      await contender.close()
    }finally{release.resolve()}
    await page.waitForFunction(()=>document.querySelector('#notice').textContent.includes('unconfirmed'))
    const original=await read(page)
    assert.equal(await page.isVisible('#workspace'),false)
    // Cold tab recovers by read-only lookup; neither tampered controls nor stale
    // authority may change the saved request or result in a second opening POST.
    const cold=await newPage()
    assert.equal(await cold.locator('#opening').inputValue(),'999999.99')
    assert.equal(await cold.locator('#shift').inputValue(),'morning')
    assert.equal(await cold.locator('#openShift').isDisabled(),true)
    await cold.evaluate(()=>{document.querySelector('#shift').value='other';document.querySelector('#opening').value='0';document.querySelector('#openShift').checked=false})
    scopeStatus=401;await submit(cold);assert.equal(paths('/opening/lookup').length,0)
    scopeStatus=200;scopeChange={sessionVersion:4};await submit(cold);assert.equal(paths('/opening/lookup').length,0)
    scopeChange={deviceFingerprint:Array(32).fill('CD').join(':')};await submit(cold);assert.equal(paths('/opening/lookup').length,0)
    scopeChange={}
    lookupStatus=403;await submit(cold);assert.equal(await read(cold),original)
    assert.equal(await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).isVisible(),false)
    lookupStatus=409;lookupCode='IDEMPOTENCY_CONFLICT';await submit(cold)
    assert.equal(await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).isVisible(),false)
    lookupCode='REQUEST_INCOMPLETE';await submit(cold);assert.equal(await read(cold),original)
    assert.equal(await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).isVisible(),true)
    assert.equal(paths('/opening/reconcile').length,0)
    assert.deepEqual(paths('/opening/lookup').at(-1).body,requestOf(JSON.parse(original)))
    await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).click()
    scopeChange={sessionVersion:4};await submit(cold)
    assert.equal(paths('/opening/reconcile').length,0);assert.equal(await read(cold),original)
    scopeChange={};lookupStatus=201;await submit(cold)
    assert.equal(await read(cold),original);assert.equal(await cold.isVisible('#workspace'),false)
    lookupStatus=200
    for(const changed of [{practice:false},{status:'unknown'},{shiftId:'other'},{openingSen:0},{outletId:'other'},
      {sessionVersion:4},{staffId:'other'},{intentId:randomUUID()},{openedAt:null},{extra:true}]){
      lookupChange=changed;await submit(cold)
      assert.equal(await read(cold),original)
      assert.equal(await cold.isVisible('#workspace'),false)
    }
    lookupChange={};await submit(cold);await cold.waitForSelector('#workspace')
    assert.equal(await read(cold),null)
    assert.equal(paths('/opening').length,1)
    assert.equal(paths('/opening/reconcile').length,0)
    // Another tab never silently resumes its old bearer after a cross-tab disposition.
    await other.waitForSelector('#login');assert.equal(await other.isVisible('#workspace'),false)
    await page.close();await other.close()

    // Typed first refusals deliberately hold rather than applying the old
    // status-only clearance rule. Resolve each only through explicit reconciliation.
    for(const refusal of [400,403,409]){
      if(await cold.isVisible('#workspace'))await cold.click('#lock')
      openingStatus=refusal;lookupStatus=409;lookupCode='REQUEST_INCOMPLETE'
      const openings=paths('/opening').length,reconciles=paths('/opening/reconcile').length
      await start(cold,'refused-'+refusal)
      const held=await read(cold);assert.ok(held)
      assert.equal(paths('/opening').length,openings+1)
      assert.equal(await cold.isVisible('#workspace'),false)
      assert.equal(await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).isVisible(),false)
      await submit(cold)
      assert.equal(await read(cold),held)
      assert.equal(paths('/opening/reconcile').length,reconciles)
      await cold.getByRole('button',{name:'Reconcile unconfirmed opening'}).click()
      await submit(cold)
      await cold.getByText(/no shift opened/).waitFor()
      assert.equal(paths('/opening/reconcile').length,reconciles+1)
      assert.deepEqual(paths('/opening/reconcile').at(-1).body,requestOf(JSON.parse(held)))
      assert.equal(await read(cold),null)
      assert.equal(await cold.isVisible('#workspace'),false)
    }
    openingStatus=200;lookupStatus=200
    await seed(cold,JSON.stringify(intent('closed')))
    lookupChange={status:'closed'};await submit(cold)
    await cold.getByText(/shift is closed/).waitFor()
    assert.equal(await read(cold),null);assert.equal(await cold.isVisible('#workspace'),false)
    lookupChange={}

    // Explicit recovery of an opening must not clear or submit the old sale.
    const pendingSale={quote:'saved-ticket',pending:'saved-ticket',amounts:'["saved-ticket",500,1000]'}
    await cold.evaluate(({key,record,saleKey,pendingSale})=>{
      localStorage.setItem(key,record);sessionStorage.setItem(saleKey,pendingSale.quote)
      sessionStorage.setItem(saleKey+'.pending',pendingSale.pending);sessionStorage.setItem(saleKey+'.pending.amounts',pendingSale.amounts)
    },{key,record:JSON.stringify(intent('new-open')),saleKey,pendingSale})
    await cold.reload();await submit(cold)
    await cold.getByText(/original shift/).waitFor()
    assert.equal(await read(cold),null);assert.equal(await cold.isVisible('#workspace'),false)
    assert.deepEqual(await cold.evaluate(k=>({quote:sessionStorage.getItem(k),pending:sessionStorage.getItem(k+'.pending'),amounts:sessionStorage.getItem(k+'.pending.amounts')}),saleKey),pendingSale)
    assert.equal(paths('/practice').length,0)
    await cold.fill('#shift','original');await submit(cold);await cold.waitForSelector('#confirmation')
    assert.equal(await cold.textContent('#shiftLabel'),'SHIFT · original')
    assert.equal(paths('/receipt').at(-1).body.shiftId,'original')
    await cold.evaluate(()=>sessionStorage.clear())
    await cold.click('#lock')

    // Presence, not truthiness, is the recovery boundary: even an empty
    // quote/pending/amounts key may be incomplete sale evidence. Each key
    // independently blocks both the initial form and a previously visible form.
    for(const suffix of ['', '.pending', '.pending.amounts']){
      const saleEvidenceKey=saleKey+suffix
      const before={scope:paths('/opening/scope').length,open:paths('/opening').length}
      await cold.evaluate(k=>sessionStorage.setItem(k,''),saleEvidenceKey)
      await cold.reload()
      assert.equal(await cold.isVisible('#openShift'),false,saleEvidenceKey)
      assert.equal(await cold.locator('#openShift').isDisabled(),true,saleEvidenceKey)
      assert.equal(await cold.isVisible('#workspace'),false)
      assert.equal(await cold.evaluate(k=>sessionStorage.getItem(k),saleEvidenceKey),'')
      assert.deepEqual({scope:paths('/opening/scope').length,open:paths('/opening').length},before)
      assert.equal(await read(cold),null)
      await cold.evaluate(k=>sessionStorage.removeItem(k),saleEvidenceKey)
      await cold.reload()
      await cold.fill('#shift','pending-sale')
      await cold.check('#openShift');await cold.fill('#opening','1')
      // Evidence appears after choosing Open, before clicking Connect.
      await cold.evaluate(k=>sessionStorage.setItem(k,''),saleEvidenceKey)
      await submit(cold)
      assert.match(await cold.textContent('#notice'),/opening not sent/i)
      assert.deepEqual({scope:paths('/opening/scope').length,open:paths('/opening').length},before)
      assert.equal(await read(cold),null)
      assert.equal(await cold.isVisible('#workspace'),false)
      assert.equal(await cold.evaluate(k=>sessionStorage.getItem(k),saleEvidenceKey),'')
      await cold.evaluate(k=>sessionStorage.removeItem(k),saleEvidenceKey)
      await cold.reload()
    }
    const beforeSaleRead={scope:paths('/opening/scope').length,open:paths('/opening').length}
    await cold.fill('#shift','unreadable-sale')
    await cold.check('#openShift');await cold.fill('#opening','1')
    await cold.evaluate(k=>{
      const get=Storage.prototype.getItem
      Storage.prototype.getItem=function(key){if(this===sessionStorage&&key===k)throw new DOMException('blocked','SecurityError');return get.call(this,key)}
    },saleKey+'.pending')
    await submit(cold)
    assert.match(await cold.textContent('#notice'),/opening not sent/i)
    assert.deepEqual({scope:paths('/opening/scope').length,open:paths('/opening').length},beforeSaleRead)
    assert.equal(await read(cold),null)
    assert.equal(await cold.isVisible('#workspace'),false)
    await cold.reload()

    // A post-commit response delivered to a stale page cannot erase its pending intent.
    beforeOpen=async(route,body)=>{
      await route.request().frame().page().evaluate(()=>window.dispatchEvent(new Event('pagehide')))
      return route.fulfill({json:disposition(body)})
    }
    await start(cold,'stale')
    assert.ok(await read(cold));assert.equal(await cold.isVisible('#workspace'),false)
    await clearFixture(cold)
    // Exact raw CAS: a different byte sequence is deliberately kept, even if
    // the old response otherwise matches the structured identity.
    beforeOpen=async(route,body)=>{
      await route.request().frame().page().evaluate(k=>localStorage.setItem(k,localStorage.getItem(k)+' '),key)
      return route.fulfill({json:disposition(body)})
    }
    await start(cold,'changed')
    assert.match(await read(cold),/ $/);assert.equal(await cold.isVisible('#workspace'),false)
    await clearFixture(cold)
    const beforeStorage=paths('/opening').length
    await cold.evaluate(k=>{
      const set=Storage.prototype.setItem
      Storage.prototype.setItem=function(key,value){if(this===localStorage&&key===k)throw new DOMException('quota','QuotaExceededError');return set.call(this,key,value)}
    },key)
    await start(cold,'no-storage')
    assert.equal(paths('/opening').length,beforeStorage)
    assert.equal(await read(cold),null);assert.equal(await cold.isVisible('#workspace'),false)
    await cold.reload()
    for(const raw of [JSON.stringify({shiftId:'legacy',openingSen:0}),'invalid',JSON.stringify({...intent('future'),version:2}),
      JSON.stringify({...intent('lowercase-scope'),deviceFingerprint:scope.deviceFingerprint.toLowerCase()})]){
      await seed(cold,raw)
      assert.equal(await cold.locator('#connect').isDisabled(),true)
      assert.equal(await read(cold),raw)
      assert.equal(await cold.isVisible('#workspace'),false)
    }
    await clearFixture(cold)
    const unreadable=await context.newPage()
    await unreadable.addInitScript(k=>{
      const get=Storage.prototype.getItem
      Storage.prototype.getItem=function(key){if(this===localStorage&&key===k)throw new DOMException('blocked','SecurityError');return get.call(this,key)}
    },key)
    await unreadable.goto('https://pos.example.org/station.html')
    assert.equal(await unreadable.locator('#connect').isDisabled(),true)
    assert.equal(await unreadable.isVisible('#workspace'),false)
    await unreadable.close()
    const unsupported=await context.newPage()
    await unsupported.addInitScript(()=>Object.defineProperty(navigator,'locks',{value:undefined}))
    await unsupported.goto('https://pos.example.org/station.html')
    await unsupported.fill('#shift','morning');await unsupported.check('#openShift');await unsupported.fill('#opening','1')
    await unsupported.fill('#token','staff');await unsupported.click('#connect')
    assert.match(await unsupported.textContent('#notice'),/coordination unavailable/i)
    assert.equal(await unsupported.isVisible('#workspace'),false)
    assert.equal(await read(unsupported),null)
    assert.equal(paths('/opening').length,beforeStorage)
    assert.equal(paths('/open').length,0)
    await context.close()
  }
  console.log('Typed station opening, scope, durable recovery, explicit fence, sale preservation and cross-tab hold passed')
}finally{await browser.close()}
