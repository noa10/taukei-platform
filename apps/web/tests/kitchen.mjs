// Run against a fresh local Vite proxy for a synthetic A or B installation.
import assert from "node:assert/strict"
import {randomUUID} from "node:crypto"
import {mkdirSync, readFileSync} from "node:fs"
import {chromium} from "playwright-core"

const path = process.env.TAUKEI_TEST_SITE_DIR
if (!path) throw new Error("Provide the current disposable installation directory in TAUKEI_TEST_SITE_DIR")
const kitchen = readFileSync(path + "/kitchen.token", "utf8").trim()
const cashier = readFileSync(path + "/cashier.token", "utf8").trim()
const base = "http://127.0.0.1:5173"
const screenshots = process.env.TAUKEI_TEST_SCREENSHOTS
const browser = await chromium.launch({ executablePath: process.env.CHROMIUM_BIN })
const context = await browser.newContext({ viewport: {width: 1280, height: 900} })
const page = await context.newPage()
const errors = []
const writes = []
const leaked = []
let prints = 0
async function shot(name) {
  if (!screenshots) return
  mkdirSync(screenshots, {recursive:true})
  await page.screenshot({path: screenshots + "/" + name + ".png"})
}
try {
  page.setDefaultTimeout(12000)
  page.on("pageerror", e => errors.push(e.message))
  page.on("request", req => {
    if (req.url().includes(kitchen) || req.url().includes(cashier)) leaked.push(req.method())
    if (req.method() !== "GET") writes.push(new URL(req.url()).pathname)
  })
  await page.exposeFunction("recordPrint", () => { prints++ })
  await page.addInitScript(() => { window.print = () => window.recordPrint() })
  await page.goto(base + "/kitchen.html")
  await page.locator("#signin").waitFor()
  await shot("signin")
  await page.fill("#token", kitchen)
  await page.click("#signin button")
  const live = page.locator("#connection[data-live]")
  await live.waitFor()
  await shot("board")
  const checkout = randomUUID()
  const cashierContext = await browser.newContext()
  const payload = {
    headers: { Authorization: "Bearer " + cashier, "Idempotency-Key": randomUUID() },
    data: { checkoutId:checkout, shiftId:"shift-synthetic-001",
      items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
      payment:{method:"cash",tenderedSen:2000} },
  }
  assert.equal((await cashierContext.request.post(base + "/api/v1/cash/intents",payload)).status(),201)
  const sale = await cashierContext.request.post(base + "/api/v1/sales",payload)
  assert.equal(sale.status(),201)
  const {orderId,orderNumber} = await sale.json()
  await cashierContext.close()
  const ticket = 'article[data-order="'+orderId+'"]'
  await page.locator("#queued "+ticket).waitFor()
  assert.match(await page.locator(ticket).innerText(),/Extra Ayam/)
  await page.locator(ticket+" button").click()
  await page.locator("#preparing "+ticket).waitFor()
  await page.reload()
  await live.waitFor()
  await page.locator("#preparing "+ticket).waitFor()
  assert.equal(await page.locator(ticket).count(),1)
  await page.locator(ticket+" button").click()
  await page.locator("#ready "+ticket).waitFor()
  await page.click("#refresh")
  await live.waitFor()
  assert.equal(await page.locator(ticket).count(),1)
  await shot("served")
  await page.setViewportSize({width:375,height:812})
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),true)
  await shot("phone")
  const state = await context.storageState()
  assert.ok(!JSON.stringify(state).includes(kitchen))
  assert.ok(state.cookies.some(c => c.httpOnly && c.name.startsWith("taukei_session_")))
  // Revoke the cookie in another client, without the board initiating a request.
  const identity = await (await context.request.get(base + "/api/v1/auth/session")).json()
  const revoked = await context.request.delete(base + "/api/v1/auth/session", {headers:{"X-CSRF-Token":identity.csrfToken}})
  assert.equal(revoked.status(),204)
  await page.locator("#signin").waitFor({timeout:5000})
  assert.equal(await page.locator("article").count(),0)
  assert.deepEqual(errors,[])
  assert.deepEqual(leaked,[])
  assert.equal(prints,0)
  assert.deepEqual(writes, ["/api/v1/auth/session", ...Array(2).fill("/api/v1/kitchen/tickets/"+orderId+"/advance")])
  console.log("Kitchen browser passed", {orderNumber,prints,stageChanges:2,sessionCleared:true})
} catch (error) {
  if (screenshots) {
    await page.locator("#token").fill("",{timeout:500}).catch(()=>{})
    await shot("failure")
  }
  console.error("Page errors", errors)
  throw error
} finally {
  await browser.close()
}
