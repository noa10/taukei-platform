import assert from "node:assert/strict"
import {chromium} from "playwright-core"

const urlA=process.env.TAUKEI_E2E_URL??"http://127.0.0.1:5173"
const urlB=process.env.TAUKEI_E2E_URL_B??"http://127.0.0.1:5174"
const tokenA=process.env.TAUKEI_E2E_TOKEN_A
const tokenB=process.env.TAUKEI_E2E_TOKEN_B
if(!tokenA||!tokenB)throw new Error("Set TAUKEI_E2E_TOKEN_A and TAUKEI_E2E_TOKEN_B to disposable cashier tokens")

const browser=await chromium.launch({channel:"msedge",headless:true})
const context=await browser.newContext({viewport:{width:1440,height:1050}})
context.on("dialog",dialog=>dialog.message().startsWith("Checkout verified.")?dialog.accept():dialog.dismiss())
const page=await context.newPage()
const pageErrors=[]
page.on("pageerror",error=>pageErrors.push(error.message))

let dropNextSaleResponse=false
let lostReceipt=null
let siteBReceipt=null
const salePosts=[]
const lookups=[]

await page.route("**/api/v1/sales",async route=>{
  const origin=new URL(route.request().url()).origin
  salePosts.push(origin)
  const response=await route.fetch()
  const body=await response.text()
  if(response.status()===201){
    const parsed=JSON.parse(body)
    if(origin===new URL(urlA).origin&&dropNextSaleResponse)lostReceipt=parsed
    if(origin===new URL(urlB).origin)siteBReceipt=parsed
    if(origin===new URL(urlA).origin&&dropNextSaleResponse){
      dropNextSaleResponse=false
      await route.abort("failed")
      return
    }
  }
  await route.fulfill({status:response.status(),headers:response.headers(),body})
})
page.on("request",request=>{
  if(request.method()==="GET"&&request.url().includes("/api/v1/checkouts/")
    &&!request.url().includes("/auth-probe-"))lookups.push(request.url())
})

async function text(selector) {
  return (await page.locator(selector).innerText()).trim()
}

async function waitForText(selector,value,timeout=15000) {
  await page.waitForFunction(({selector,value})=>document.querySelector(selector)?.textContent?.includes(value),{selector,value},{timeout})
}

async function savedState() {
  return await page.evaluate(()=>{
    const installationId=document.querySelector("#connection")?.dataset.installation??""
    const key=`taukei.cashier.v3:${encodeURIComponent(JSON.stringify([location.origin,installationId]))}`
    return JSON.parse(localStorage.getItem(key)??"null")
  })
}

async function keys() {
  return await page.evaluate(()=>Object.keys(localStorage).sort())
}

try {
  await page.goto(urlA,{waitUntil:"networkidle"})
  await waitForText("#connection-label","API ready")
  const installationA=await page.locator("#connection").getAttribute("data-installation")
  assert.equal(installationA,"a")
  await page.fill("#token-input",tokenA)
  await page.click("#connect-btn")
  await waitForText("#session-status","Staff session verified")
  assert.equal(await page.locator("#pay-btn").isEnabled(),true)

  dropNextSaleResponse=true
  await page.click("#pay-btn")
  await waitForText("#pending-heading","Checking payment")
  await page.locator("#failure-callout").waitFor({state:"visible"})
  assert.ok(lostReceipt)
  const stateA=await savedState()
  assert.equal(stateA.target,new URL(urlA).origin)
  assert.equal(stateA.installationId,"a")
  assert.equal(stateA.pending.checkoutId.length>0,true)
  assert.equal(stateA.pending.phase,"checking")
  assert.equal(stateA.pending.originalReply,null)
  const checkoutA=stateA.pending.checkoutId

  await page.goto(urlB,{waitUntil:"networkidle"})
  await waitForText("#connection-label","API ready")
  const installationB=await page.locator("#connection").getAttribute("data-installation")
  assert.equal(installationB,"b")
  assert.equal(await page.locator("#receipt-stage").isVisible(),false)
  assert.equal(await page.locator("#pending-stage").isVisible(),false)
  assert.equal(await page.locator("#cash-stage").isVisible(),true)
  assert.equal(await page.locator("#pay-btn").isEnabled(),false)
  await waitForText("#session-status","No staff session saved for installation b")
  assert.deepEqual(await keys(),[`taukei.cashier.pin.v3:${encodeURIComponent(new URL(urlB).origin)}`])
  assert.equal(lookups.length,0)

  await page.fill("#token-input",tokenB)
  await page.click("#connect-btn")
  await waitForText("#session-status","Staff session verified")
  await page.click("#pay-btn")
  await page.locator("#receipt-stage").waitFor({state:"visible"})
  assert.equal(await page.locator("#receipt-heading").evaluate(element=>element.textContent?.trim()),"Original receipt")
  assert.ok(siteBReceipt)
  assert.equal(await text("#receipt-id"),siteBReceipt.receiptId)
  assert.notEqual(siteBReceipt.receiptId,lostReceipt.receiptId)
  assert.equal(await page.evaluate(()=>document.activeElement?.id),"receipt-heading")
  assert.equal((await savedState()).installationId,"b")
  assert.equal((await savedState()).target,new URL(urlB).origin)
  assert.equal((await savedState()).receipt.receiptId,siteBReceipt.receiptId)

  await page.goto(urlA,{waitUntil:"networkidle"})
  await page.locator("#receipt-stage").waitFor({state:"visible",timeout:15000})
  assert.equal(await page.locator("#receipt-heading").evaluate(element=>element.textContent?.trim()),"Original receipt")
  assert.equal(await text("#receipt-id"),lostReceipt.receiptId)
  assert.equal(await text("#receipt-total"),"RM15.00")
  assert.equal(await text("#receipt-change"),"RM5.00")
  assert.equal(await page.locator("#connection").getAttribute("data-installation"),"a")
  const recoveredA=await savedState()
  assert.equal(recoveredA.receipt.receiptId,lostReceipt.receiptId)
  assert.equal(recoveredA.pending,null)
  assert.ok(recoveredA.receiptBrandName)
  assert.equal(await page.evaluate(()=>document.activeElement?.id),"receipt-heading")
  assert.equal(await page.locator("#pay-btn").isDisabled(),true)
  assert.equal(await page.locator("#cash-stage").isVisible(),false)
  assert.equal(salePosts.filter(origin=>origin===new URL(urlA).origin).length,1)
  assert.equal(salePosts.filter(origin=>origin===new URL(urlB).origin).length,1)
  assert.equal(lookups.some(url=>url.startsWith(new URL(urlB).origin)&&url.includes(checkoutA)),false)
  assert.equal(lookups.some(url=>url.startsWith(new URL(urlA).origin)&&url.includes(checkoutA)),true)
  assert.deepEqual(pageErrors,[])

  console.log(JSON.stringify({
    origins:[new URL(urlA).origin,new URL(urlB).origin],
    installations:[installationA,installationB],
    siteAOrder:lostReceipt.orderNumber,
    siteBOrder:siteBReceipt.orderNumber,
    siteAOriginalReceiptRecoveredAfterRoundTrip:true,
    siteBReceiptWasIndependent:true,
    pendingStateIsScopedNotSharedAcrossInstallations:true,
    salePostsBySite:{A:1,B:1},
    lookupOrigins:lookups.map(url=>new URL(url).origin),
  }))
}finally{
  await browser.close()
}
