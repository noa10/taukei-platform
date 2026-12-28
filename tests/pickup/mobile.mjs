import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {readFile} from 'node:fs/promises'
import {createRequire} from 'node:module'
import assert from 'node:assert/strict'
import {start} from './server.mjs'
const {chromium}=createRequire(new URL('../../apps/web/package.json',import.meta.url))('playwright-core')
const app=await start()
const journal=process.env.PGHOST+'/guest.json'
async function run(...args) {
  const {stdout}=await promisify(execFile)('dart',['bin/request.dart',app.origin,journal,...args],
    {cwd:new URL('./flutter/',import.meta.url),timeout:15000})
  return JSON.parse(stdout)
}
let browser
try {
  assert.deepEqual((await run()).history,[])
  assert.equal((await run('/cancel/999')).outcome,'denied')
  assert.deepEqual((await run()).history,[])
  await assert.rejects(run('/book/B','drop'),/Lost reply/)
  await assert.rejects(run('/book/A'),/Pending request requires recovery/)
  const recovered=await run()
  assert.equal(recovered.history.length,1)
  const booking=recovered.history[0]
  assert.equal(booking.slot,'B')
  assert.deepEqual(await run(),{slots:recovered.slots,history:recovered.history})
  browser=await chromium.launch({channel:'chrome'})
  const page=await browser.newPage()
  page.setDefaultTimeout(5000)
  // Test-only identity transfer. Never expose guest credentials in output.
  const [name,value]=JSON.parse(await readFile(journal,'utf8')).cookie.split('=')
  await page.context().addCookies([{name,value,url:app.origin,httpOnly:true}])
  await page.goto(app.origin)
  await page.getByText('Slot B · #'+booking.id+' · Reserved').waitFor()
  await assert.rejects(run('/cancel/'+booking.id,'drop'),/Lost reply/)
  assert.equal((await run()).outcome,'recovered')
  await page.reload()
  await page.getByText('Slot B · #'+booking.id+' · Cancelled').waitFor()
  assert.equal((await run('/cancel/'+booking.id)).outcome,'repeat')
  assert.equal((await run()).slots.find(s=>s.id==='B').remaining,1)
  console.log('PASS Dart restart, Chrome parity, one release')
} finally {
  await browser?.close()
  await app.stop()
}
