// Run against a preview of the synthetic site A build. No staff credentials needed.
import {chromium} from 'playwright-core'
import assert from 'node:assert/strict'

const browser = await chromium.launch({channel:'chrome', headless:true})
try {
  const page = await browser.newPage()
  const errors = []
  page.on('pageerror', error => errors.push(error.stack ?? error.message))
  const base = 'http://127.0.0.1:4173'
  page.setDefaultTimeout(4000)
  await page.route('**/api/**', route => route.abort())
  await page.route('**/health/ready', route => route.fulfill({json:{service:'api',status:'ready',installationId:'a',brandName:'Synthetic a'}}))
  await page.route('**/auth/session', route => route.fulfill({status:401}))
  const noHandoff = async () => assert.equal(await page.locator('.shift-nav a[href], .topbar a[href]').count(),0)
  await page.goto(base+'/')
  await page.route('**/cash/shift/*', route => route.fulfill({json:{installationId:'a',role:'cashier',staffId:'staff-cashier-a',merchantId:'merchant-synthetic',outletId:'outlet-synthetic',shiftId:'shift-synthetic-001'}}))
  await page.fill('#token-input','practice')
  await page.click('#connect-btn')
  await page.locator('#disconnect-btn').waitFor()
  await noHandoff()
  await page.click('#disconnect-btn')
  await page.getByRole('link',{name:'Manager sales'}).waitFor()
  let logoutStatus=403
  let releaseLogout
  const delayed = new Promise(resolve => { releaseLogout=resolve })
  const kitchenSession = async route => route.request().method()==='DELETE'
    ? delayed.then(() => logoutStatus ? route.fulfill({status:logoutStatus}) : route.abort())
    : route.fulfill({json:{installationId:'a',outletId:'outlet-synthetic',csrfToken:'practice',staffId:'kitchen'}})
  await page.route('**/auth/session', kitchenSession)
  await page.goto(base+'/kitchen.html')
  await page.click('#signout')
  await page.getByText('Signing out…').waitFor()
  await noHandoff()
  releaseLogout()
  await page.getByText(/Sign-out could not be confirmed/).waitFor()
  assert.equal(await page.locator('#connection').textContent(),'Access unconfirmed')
  await noHandoff()
  for (const [code, label] of [[500,'Access unconfirmed'],[0,'Offline']]) {
    logoutStatus=code
    const request = page.waitForRequest(req => req.method()==='DELETE')
    await page.click('#signout')
    await request
    await page.locator('#signout:enabled').waitFor()
    assert.equal(await page.locator('#connection').textContent(),label)
    await noHandoff()
  }
  logoutStatus=204
  await page.click('#signout')
  await page.locator('#signin').waitFor()
  await page.getByRole('link',{name:'Shift guide'}).waitFor()
  await page.addInitScript(() => {
    window.EventSource = class extends EventTarget {
      constructor(){ super(); window.source=this }
      close(){}
    }
  })
  const scope={installationId:'a',outletId:'outlet-synthetic'}
  const ticket={schemaVersion:1,type:'order.updated',stage:'queued',revision:1,orderNumber:'42',
    createdAt:'2026-01-01T10:00:00Z',items:[{name:'Meal',quantity:1,modifiers:[]}],
    eventId:'00000000-0000-4000-8000-000000000001',orderId:'00000000-0000-4000-8000-000000000002'}
  await page.route('**/kitchen/tickets',route=>route.fulfill({json:{...scope,serverTime:new Date().toISOString(),tickets:[ticket]}}))
  await page.route('**/advance',route=>route.fulfill({status:403}))
  await page.reload()
  await page.locator('#signout').waitFor()
  await page.evaluate(scope=>{
    const send=type=>window.source.dispatchEvent(new MessageEvent(type,{data:JSON.stringify(scope)}))
    send('ready')
    window.pulse=setInterval(()=>send('heartbeat'),50)
  },scope)
  await page.click('article button')
  await page.locator('#workspace').waitFor({state:'hidden'})
  await noHandoff()
  await page.reload()
  await page.locator('#signout').waitFor()
  await page.unroute('**/auth/session', kitchenSession)
  await page.evaluate(()=>window.dispatchEvent(new PageTransitionEvent('pageshow',{persisted:true})))
  await page.getByText(/Kitchen access ended/).waitFor()
  await page.getByRole('link',{name:'Shift guide'}).waitFor()
  await page.reload()
  await page.locator('#signin').waitFor()
  assert.equal(await page.locator('#message').textContent(),'')
  const rejected = route=>route.fulfill({status:403})
  for (const path of ['**/kitchen/tickets','**/auth/session']) {
    await page.route(path,rejected)
    await page.fill('#token','denied')
    await page.click('#signin button')
    await page.getByText(/does not grant kitchen access/).waitFor()
    await page.getByRole('link',{name:'Shift guide'}).waitFor()
    await page.unroute(path,rejected)
  }
  const rejectRetry = async () => {
    await page.route('**/kitchen/tickets',rejected)
    await page.fill('#token','denied')
    await page.click('#signin button')
    await page.getByText(/does not grant kitchen access/).waitFor()
    await noHandoff()
    await page.unroute('**/kitchen/tickets',rejected)
    await page.reload()
    await page.getByRole('link',{name:'Shift guide'}).waitFor()
  }
  const uncertain = route=>route.abort()
  await page.route('**/auth/session',uncertain)
  await page.fill('#token','practice')
  await page.click('#signin button')
  await page.getByText(/Could not reach the kitchen/).waitFor()
  await noHandoff()
  await page.unroute('**/auth/session',uncertain)
  await rejectRetry()
  for (const json of [{}, {...scope,installationId:'b',staffId:'kitchen',csrfToken:'practice'}]) {
    const invalid = route=>route.fulfill({json})
    await page.route('**/auth/session',invalid)
    await page.fill('#token','practice')
    await page.click('#signin button')
    await page.locator('#signin button:enabled').waitFor()
    await page.getByText(/Could not verify the kitchen session/).waitFor()
    await noHandoff()
    await page.unroute('**/auth/session',invalid)
    await rejectRetry()
  }
  const swapped = route=>route.fulfill({json:{...scope,csrfToken:'practice',
    staffId:route.request().method()==='POST' ? 'first' : 'second'}})
  await page.route('**/auth/session',swapped)
  await page.fill('#token','practice')
  await page.click('#signin button')
  await page.getByText(/Kitchen access ended/).waitFor()
  assert(await page.locator('#workspace').isHidden())
  await noHandoff()
  await page.unroute('**/auth/session',swapped)
  await page.goto(base+'/manager.html')
  await page.route('**/reports/sales?*',route=>route.fulfill({json:{
    businessDate:new URL(route.request().url()).searchParams.get('businessDate'),
    saleCount:0,totalSen:0,tenderedSen:0,changeSen:0,
  }}))
  await page.fill('#token','practice')
  await page.click('#login button')
  await page.locator('#balance').waitFor()
  await noHandoff()
  await page.click('#lock')
  await page.getByRole('link',{name:'Shift guide'}).waitFor()
  for (const width of [320, 768, 1366]) {
    await page.setViewportSize({width, height:800})
    await page.goto(base+'/shift.html')
    await page.getByRole('heading',{name:'Run a practice shift'}).waitFor({timeout:3000})
    assert.equal(await page.getByRole('navigation',{name:'Practice shift'}).count(),0)
    assert(await page.getByText('Synthetic · Site A',{exact:true}).isVisible())
    assert.deepEqual(await page.locator('main a').evaluateAll(links => links.map(a => a.pathname)),
      ['/', '/kitchen.html', '/manager.html'])
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
    for (const [path,role,target] of [
      ['/', '01 · Cashier', '#checkout-card'],
      ['/kitchen.html', '02 · Kitchen', 'main'],
      ['/manager.html', '03 · Manager', 'main'],
    ]) {
      await page.locator(`main a[href="${path}"]`).click()
      await page.waitForURL(base+path)
      await page.evaluate(() => document.fonts.ready)
      const nav = page.getByRole('navigation',{name:'Practice shift'})
      assert.deepEqual(await nav.locator('[aria-current="step"]').allTextContents(),[role])
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${role} overflows at ${width}`)
      await page.getByRole('link',{name:'Shift guide'}).waitFor()
      if(width === 320){
        const bar = await nav.boundingBox()
        const lastLink = await nav.getByRole('link').last().boundingBox()
        assert(bar && lastLink && Math.abs(bar.x + bar.width/2 - lastLink.x - lastLink.width/2) < 1,
          `${role} last navigation link should be centered across the navigation bar`)
        const action = page.locator(path === '/' ? '#checkout-card' : 'form button').first()
        const bounds = await action.boundingBox()
        assert(bounds && bounds.y < 800, `${role} first action starts below viewport at ${bounds?.y}`)
      }
      await page.keyboard.press('Tab')
      assert.match(await page.evaluate(() => document.activeElement.textContent.trim()), /^Skip to/, role)
      await page.keyboard.press('Enter')
      assert(await page.locator(target+':focus').count(), `Skip link failed for ${role}`)
      await page.getByRole('link',{name:'Shift guide'}).click()
      await page.waitForURL(base+'/shift.html')
    }
  }
  await page.setViewportSize({width:320,height:700})
  await page.locator('main a[href="/"]').click()
  for (const path of ['/kitchen.html','/manager.html']) {
    await page.locator(`.shift-nav a[href="${path}"]`).click()
    await page.waitForURL(base+path)
  }
  await page.goto(base+'/')
  await page.fill('#token-input','practice')
  await page.click('#connect-btn')
  await page.click('#pay-btn')
  await page.locator('#pending-stage').waitFor()
  await page.click('#disconnect-btn')
  await page.locator('#disconnect-btn').waitFor({state:'hidden'})
  await page.locator('#pending-stage').waitFor()
  await noHandoff()
  assert.deepEqual(errors,[], 'Unexpected browser page errors')
} finally {
  await browser.close()
}
