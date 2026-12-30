// B only, following the three-sale recovery test on a fresh fixture.
import {chromium} from 'playwright-core'
import assert from 'node:assert/strict'
const base='http://127.0.0.1:45174'
const health=await (await fetch(base+'/api/v1/health/ready')).json()
assert.equal(health.installationId,'b')
assert.equal(health.brandName,'Synthetic b')
const browser=await chromium.launch({channel:'chrome'})
try {
  const page=await browser.newPage({viewport:{width:390,height:844}})
  const errors=[]
  page.on('pageerror',e=>errors.push(e.name))
  page.setDefaultTimeout(10000)
  await page.goto(base+'/shift.html')
  await page.locator('#shift-guide').waitFor()
  await page.click('a[href="/kitchen.html"]')
  await page.fill('#token',process.env.RC_KITCHEN)
  await page.click('#signin button')
  await page.locator('#queued button').first().waitFor()
  assert.equal(await page.locator('#queued button').count(),3)
  await page.locator('#queued button').first().click()
  await page.click('#preparing button')
  await page.waitForFunction(()=>document.querySelector('#ready-count').textContent.includes('1'))
  assert.equal(await page.locator('.shift-nav a[href]').count(),0)
  await page.click('#signout')
  await page.locator('#signin').waitFor()
  await page.click('a[href="/manager.html"]')
  await page.fill('#token',process.env.RC_MANAGER)
  await page.click('#login button')
  await page.waitForFunction(()=>document.querySelector('#totals').textContent.includes('45.00'))
  console.log('B: 3 tickets, one advanced to ready;',await page.innerText('#totals'))
  assert.equal(await page.locator('.shift-nav a[href]').count(),0)
  await page.click('#lock')
  await page.locator('#login').waitFor()
  assert.deepEqual(errors,[])
} finally {await browser.close()}
