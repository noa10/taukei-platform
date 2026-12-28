import {createRequire} from 'node:module'
import assert from 'node:assert/strict'
import {start} from './server.mjs'
const {chromium} = createRequire(new URL('../../apps/web/package.json', import.meta.url))('playwright-core')
const app = await start()
let browser
try {
  browser = await chromium.launch({channel:'chrome'})
  const [a,b] = await Promise.all([browser.newPage(), browser.newPage()])
  const button = (p,name) => p.getByRole('button',{name,exact:true})
  for (const page of [a,b]) {
    page.setDefaultTimeout(5000)
    await page.goto(app.origin)
    await button(page,'Reserve B').waitFor()
    assert.equal(await page.locator('#slots article').count(),2)
  }
  const state = p => p.evaluate(async () => (await fetch('/pickup',{headers:{'X-Scope':document.querySelector('[name=scope]').content}})).json())
  assert.equal((await fetch(app.origin+'/pickup')).status,401)
  const race = p => Promise.all([
    p.waitForResponse(r => r.url().endsWith('/pickup/book/B')),
    button(p,'Reserve B').click()
  ]).then(([r]) => r.status())
  const results = await Promise.all([race(a),race(b)])
  assert.deepEqual([...results].sort(),[200,409])
  const [owner,other] = results[0] === 200 ? [a,b] : [b,a]
  const {history} = await state(owner)
  assert.equal(history.length,1)
  assert.deepEqual((await state(other)).history,[])
  assert.equal(await other.evaluate(async id => (await fetch('/pickup/cancel/'+id,{
    method:'POST',headers:{'X-Scope':document.querySelector('[name=scope]').content,'Idempotency-Key':crypto.randomUUID()}
  })).status,history[0].id),404)
  assert.equal((await state(owner)).history[0].cancelled,false)
  await button(owner,'Cancel').click()
  await owner.getByText(/Cancelled/).waitFor()
  assert.equal((await state(other)).slots[1].remaining,1)

  await other.route('**/pickup/book/A',async route => {
    const result = await route.fetch()
    assert.equal(result.status(),200)
    await route.abort()
  },{times:1})
  await button(other,'Reserve A').click()
  await button(other,'Check again').waitFor()
  const original = await state(other)
  assert.equal(original.history.length,1)
  await other.reload()
  await button(other,'Check again').click()
  await button(other,'Cancel').waitFor()
  assert.deepEqual(await state(other),original)
  assert.equal(original.slots[0].remaining,1)
  await other.route('**/pickup/book/B', async route => {
    await route.fetch()
    await route.abort()
  }, {times:1})
  await button(other,'Reserve B').click()
  await button(other,'Check again').waitFor()
  assert.equal((await state(other)).history.length,2)
  await other.context().clearCookies()
  await other.reload()
  await other.getByText(/Guest session changed/).waitFor()
  assert.equal(await other.getByRole('button').count(),0)
  assert.deepEqual((await state(other)).history,[])
  console.log('PASS', browser.version(), 'capacity, guest isolation, cancellation and lost-response recovery')
} finally {
  await browser?.close()
  await app.stop()
}
