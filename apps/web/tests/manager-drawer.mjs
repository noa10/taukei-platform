// Synthetic browser contract check. No API calls leave the browser.
import assert from 'node:assert/strict'
import {chromium} from 'playwright-core'
import {createServer} from 'vite'

process.env.TAUKEI_API_TARGET='http://127.0.0.1:3101'
process.env.VITE_TAUKEI_INSTALLATION_ID='a'
const server=await createServer({server:{port:0,host:'127.0.0.1'}})
let browser
try{
  await server.listen()
  browser=await chromium.launch({channel:'chrome'})
  const page=await browser.newPage({viewport:{width:360,height:760}})
  page.setDefaultTimeout(5000)
  await page.route('**/api/**',route=>route.abort())
  await page.route('**/health/ready',route=>route.fulfill({json:{service:'api',status:'ready',installationId:'a',brandName:'Synthetic a'}}))
  const money={totalSen:1500,tenderedSen:2000,changeSen:500}
  await page.route('**/reports/sales?*',route=>{
    const params=new URL(route.request().url()).searchParams
    assert.equal(params.get('include'),'transactions')
    return route.fulfill({json:{businessDate:params.get('businessDate'),saleCount:1,...money,
      transactions:[{...money,receiptId:'receipt-one',orderNumber:'10',paidAt:new Date().toISOString(),cashierId:'cashier'}]}})
  })
  let drawer={installationId:'a',shiftId:'shift-synthetic-001',state:'open',openingSen:1000,counterSen:1500,webSen:0,cashSalesSen:1500,movementSen:0,expectedSen:2500,observed:'1:0'}
  const writes=[]
  let postAttempts=0
  page.on('request',request=>{
    if(request.method()==='POST'&&new URL(request.url()).pathname.endsWith('/cash/drawer/shift-synthetic-001'))postAttempts++
  })
  await page.route('**/cash/drawer/shift-synthetic-001',route=>{
    const request=route.request()
    assert.equal(request.headers().authorization,'Bearer synthetic')
    if(request.method()==='GET')return route.fulfill({json:drawer})
    const event=request.postDataJSON()
    assert.equal(event.observed,drawer.observed)
    writes.push(event)
    if(event.kind==='movement'){
      const receipt={...drawer,movementSen:event.amountSen,expectedSen:2500+event.amountSen,eventId:event.eventId}
      drawer={...receipt,observed:'1:1'}
      return route.fulfill({status:201,json:receipt})
    }
    drawer={...drawer,eventId:event.eventId,state:'hold',countedSen:event.amountSen,varianceSen:event.amountSen-drawer.expectedSen}
    return route.fulfill({status:201,json:drawer})
  })
  await page.goto(server.resolvedUrls.local[0]+'manager.html')
  await page.fill('#token','synthetic')
  await page.click('#login button')
  await page.click('#history summary')
  assert.match(await page.textContent('#history'),/receipt-one/)
  await page.fill('#filter','missing')
  assert.equal(await page.locator('#history details').count(),0)
  await page.click('#load-drawer button')
  await page.fill('#float','9')
  await page.selectOption('#kind','out')
  await page.fill('#amount','1')
  await page.fill('#note','Verified transfer')
  await page.click('#drawer-event button')
  assert.match(await page.textContent('#preview'),/differs/)
  assert.equal(writes.length,0)
  await page.fill('#float','10')
  page.on('dialog',dialog=>dialog.accept())
  await page.click('#drawer-event button')
  await page.getByText(/Movement recorded/).waitFor()
  assert.equal(writes[0].amountSen,-100)
  await page.fill('#float','10')
  await page.selectOption('#kind','count')
  await page.fill('#amount','23.99')
  await page.fill('#note','Independent count')
  assert.match(await page.textContent('#preview'),/-RM0.01/)
  await page.click('#drawer-event button')
  await page.getByText(/variance on hold/).waitFor()
  assert.equal(writes.length,2)
  assert(await page.isHidden('#drawer-event'))
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
  await page.click('#lock')
  assert.equal(await page.textContent('#drawer-values'),'')
  assert.equal(await page.textContent('#history'),'')

  // Interrupt a submitted movement before the receipt reaches the browser.
  const login=async()=>{
    await page.fill('#token','synthetic')
    await page.click('#login button')
    await page.waitForSelector('#workspace')
  }
  await login()
  drawer={...drawer,state:'open',countedSen:undefined,varianceSen:undefined,eventId:undefined}
  const prepareMovement=async()=>{
    await page.fill('#float','10')
    await page.selectOption('#kind','out')
    await page.fill('#amount','1')
    await page.fill('#note','Verified transfer')
  }
  // Storage failure is before network dispatch, not an uncertain drawer write.
  await page.click('#load-drawer button')
  await prepareMovement()
  const beforeStorageFailure=postAttempts
  await page.evaluate(()=>{
    const setItem=Storage.prototype.setItem
    Storage.prototype.setItem=function(key,value){
      if(this===localStorage&&key==='drawer-pending:a')throw new DOMException('Injected storage failure','QuotaExceededError')
      return setItem.call(this,key,value)
    }
  })
  await page.click('#drawer-event button')
  await page.getByText(/Drawer event not sent.*Browser storage unavailable/).waitFor()
  assert.equal(postAttempts,beforeStorageFailure)
  assert.equal(writes.length,2)
  assert.equal(await page.evaluate(()=>localStorage.getItem('drawer-pending:a')),null)
  assert.equal(await page.isVisible('#workspace'),false)
  await page.reload()
  await login()
  await page.click('#load-drawer button')
  await prepareMovement()
  await page.fill('#note','Private transfer note')
  const submitted=new Promise(resolve=>page.route('**/cash/drawer/shift-synthetic-001',resolve,{times:1}))
  await page.click('#drawer-event button')
  const pending=await submitted
  const {eventId}=pending.request().postDataJSON()
  await page.evaluate(()=>window.dispatchEvent(new Event('pagehide')))
  await pending.abort()
  assert(await page.isHidden('#workspace'))
  const warning=page.getByText(eventId)
  assert(await warning.isVisible())
  const storage=await page.evaluate(()=>Object.values(sessionStorage).concat(Object.values(localStorage)))
  assert.deepEqual(storage.filter(value=>value.includes(eventId)).map(JSON.parse),[{shiftId:drawer.shiftId,eventId}])
  await page.reload()
  await warning.waitFor()
  await login()
  await page.click('#load-drawer button')
  await page.waitForSelector('#drawer-values')
  assert(await warning.isVisible())
  assert(await page.isHidden('#drawer-event'))
  await page.click('#reconcile-drawer')
  await page.waitForSelector('#drawer-event')
  assert(await warning.isHidden())
  assert.equal(writes.length,2)

  await prepareMovement()
  await page.route('**/cash/drawer/shift-synthetic-001',route=>
    route.request().method()==='POST'?route.fulfill({status:409}):route.fallback(),{times:1})
  await page.click('#drawer-event button')
  await page.getByText(/Drawer conflict/).waitFor()
  assert.equal(await page.evaluate(()=>Object.values(localStorage).some(value=>value.includes('eventId'))),false)

  await page.click('#load-drawer button')
  await prepareMovement()
  let posted=false
  await page.route('**/cash/drawer/shift-synthetic-001',route=>{
    if(route.request().method()==='POST'){
      posted=true
      const event=route.request().postDataJSON()
      const receipt={...drawer,movementSen:drawer.movementSen+event.amountSen,expectedSen:drawer.expectedSen+event.amountSen,eventId:event.eventId}
      drawer={...receipt,observed:'1:2'}
      return route.fulfill({status:201,json:receipt})
    }
    return posted?route.abort():route.fallback()
  })
  await page.click('#drawer-event button')
  await page.getByText(/Drawer event recorded, but the latest drawer could not be loaded/).waitFor()
  assert.equal(await page.evaluate(()=>Object.values(localStorage).some(value=>value.includes('eventId'))),false)
}finally{
  await browser?.close()
  await server.close()
}
