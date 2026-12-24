import assert from "node:assert/strict"
import {mkdirSync} from "node:fs"
import {tmpdir} from "node:os"
import {join} from "node:path"
import {chromium} from "playwright-core"

const baseUrl=process.env.TAUKEI_E2E_URL??"http://127.0.0.1:5173"
const staffToken=process.env.TAUKEI_E2E_TOKEN
const site=process.env.TAUKEI_E2E_SITE??"A"
const artifactDir=process.env.TAUKEI_E2E_ARTIFACTS??join(tmpdir(),"taukei-cashier-e2e")

if(!staffToken){
  throw new Error("Set TAUKEI_E2E_TOKEN to a disposable one-hour cashier token")
}
mkdirSync(artifactDir,{recursive:true})

const browser=await chromium.launch({channel:"msedge",headless:true})
const context=await browser.newContext({viewport:{width:1440,height:1050},deviceScaleFactor:1})
context.on("dialog",dialog=>dialog.message().startsWith("Checkout verified.")?dialog.accept():dialog.dismiss())
const page=await context.newPage()
const pageErrors=[]
page.on("pageerror",error=>pageErrors.push(error.message))

let postAttempts=0
let lookupAttempts=0
let probeAttempts=0
page.on("request",request=>{
  if(request.url().includes("/cash/shift/"))probeAttempts+=1
  if(request.method()==="POST"&&request.url().includes("/api/v1/sales"))postAttempts+=1
  if(request.method()==="GET"&&request.url().includes("/api/v1/checkouts/")){
    lookupAttempts+=1
  }
})

async function waitForText(selector,text,timeout=15000) {
  await page.waitForFunction(({selector,text})=>document.querySelector(selector)?.textContent?.includes(text),{selector,text},{timeout})
}

async function waitForVisible(selector,timeout=15000) {
  await page.locator(selector).waitFor({state:"visible",timeout})
}

async function savedState() {
  return await page.evaluate(()=>{
    const installationId=document.querySelector("#connection")?.dataset.installation??""
    const key=`${"taukei.cashier.v3:"}${encodeURIComponent(JSON.stringify([location.origin,installationId]))}`
    return JSON.parse(localStorage.getItem(key)??"null")
  })
}

try {
  await page.goto(baseUrl,{waitUntil:"networkidle"})
  await waitForText("#connection-label","API ready")
  assert.equal(await page.locator("#connection").getAttribute("data-installation"),process.env.TAUKEI_E2E_INSTALLATION??"a")
  assert.equal((await page.locator("#order-total-value").innerText()).trim(),"RM15.00")
  assert.equal(await page.locator("#pay-btn").isDisabled(),true)
  await page.screenshot({path:join(artifactDir,`${site}-01-ready.png`),fullPage:true})

  await page.fill("#token-input",staffToken)
  await page.click("#connect-btn")
  await waitForText("#session-status","Staff session verified")
  assert.equal(await page.locator("#pay-btn").isEnabled(),true)
  assert.ok(probeAttempts>=1)

  let lostResponseReceipt=null
  let lostResponseKey=null
  let lostResponseBody=null
  let persistedBeforeSend=null
  await page.route("**/api/v1/sales",async route=>{
    const request=route.request()
    lostResponseKey=(await request.allHeaders())["idempotency-key"]??null
    lostResponseBody=request.postDataJSON()
    persistedBeforeSend=await savedState()
    const response=await route.fetch()
    assert.equal(response.status(),201)
    lostResponseReceipt=await response.json()
    await route.abort("failed")
  })

  await page.click("#pay-btn")
  await waitForText("#pending-heading","Checking payment")
  await waitForVisible("#failure-callout")
  assert.equal(await page.locator("#cash-form").isVisible(),false)
  assert.equal(await page.locator("#check-payment-btn").isEnabled(),true)
  assert.equal(persistedBeforeSend.pending.phase,"sending")
  assert.equal(persistedBeforeSend.pending.originalReply,null)
  assert.equal(persistedBeforeSend.pending.installationId,await page.locator("#connection").getAttribute("data-installation"))
  assert.equal(persistedBeforeSend.pending.target,await page.evaluate(()=>location.origin))
  assert.deepEqual(persistedBeforeSend.pending.request,lostResponseBody)
  assert.equal(persistedBeforeSend.pending.idempotencyKey,lostResponseKey)
  assert.equal(postAttempts,1)
  await page.screenshot({path:join(artifactDir,`${site}-02-checking.png`),fullPage:true})

  await page.reload({waitUntil:"networkidle"})
  await waitForVisible("#receipt-stage")
  await waitForText("#receipt-change","RM5.00")
  assert.equal(await page.locator("#receipt-heading").isVisible(),true)
  assert.equal(await page.evaluate(()=>document.activeElement?.id),"receipt-heading")
  assert.equal((await page.locator("#receipt-total").innerText()).trim(),"RM15.00")
  assert.equal((await page.locator("#receipt-tendered").innerText()).trim(),"RM20.00")
  assert.equal((await page.locator("#receipt-id").innerText()).trim(),lostResponseReceipt.receiptId)
  assert.equal((await page.locator("#receipt-sale-id").innerText()).trim(),lostResponseReceipt.saleId)
  assert.equal(postAttempts,1)
  assert.equal(lookupAttempts,1)
  const recoveredState=await savedState()
  assert.equal(recoveredState.version,3)
  assert.equal(recoveredState.pending,null)
  assert.equal(recoveredState.receipt.receiptId,lostResponseReceipt.receiptId)
  assert.equal(recoveredState.receiptBrandName,recoveredState.receiptBrandName.trim())
  assert.ok(recoveredState.receiptBrandName.length>0)
  assert.equal((await page.locator("#receipt-recovery-actions").isVisible()),false)
  await page.screenshot({path:join(artifactDir,`${site}-03-recovered-receipt.png`),fullPage:true})

  await page.reload({waitUntil:"networkidle"})
  await waitForVisible("#receipt-stage")
  assert.equal(await page.evaluate(()=>document.activeElement?.id),"receipt-heading")
  assert.equal(postAttempts,1)
  assert.equal(lookupAttempts,1)

  await page.click("#new-sale-btn")
  await waitForVisible("#cash-stage")
  await page.locator("#new-sale-btn").waitFor({state:"hidden"})

  let doubleSubmitRequests=0
  let releaseDoubleSubmit
  const doubleSubmitGate=new Promise(resolve=>{releaseDoubleSubmit=resolve})
  await page.unroute("**/api/v1/sales")
  await page.route("**/api/v1/sales",async route=>{
    doubleSubmitRequests+=1
    await doubleSubmitGate
    const response=await route.fetch()
    await route.fulfill({response})
  })
  await page.evaluate(()=>{
    const form=document.querySelector("#cash-form")
    form.requestSubmit()
    form.requestSubmit()
  })
  await waitForText("#pending-heading","Checking payment")
  // The pending view can appear before the session probe completes.
  // Keep the response gated until interception, then check the final POST total too.
  for(let i=0;i<150 && doubleSubmitRequests===0;i++) await page.waitForTimeout(100)
  assert.equal(doubleSubmitRequests,1)
  releaseDoubleSubmit()
  await waitForVisible("#receipt-stage")
  assert.equal((await page.locator("#receipt-change").innerText()).trim(),"RM5.00")
  assert.equal(postAttempts,2)
  assert.equal(lookupAttempts,2)

  await page.click("#new-sale-btn")
  await waitForVisible("#cash-stage")
  await page.locator("#new-sale-btn").waitFor({state:"hidden"})

  let timeoutReceipt=null
  await page.unroute("**/api/v1/sales")
  await page.route("**/api/v1/sales",async route=>{
    const response=await route.fetch()
    assert.equal(response.status(),201)
    timeoutReceipt=await response.json()
    await new Promise(resolve=>setTimeout(resolve,8500))
    await route.fulfill({response}).catch(()=>{})
  })
  await page.click("#pay-btn")
  await waitForText("#failure-title","No reply in time",12000)
  assert.equal((await page.locator("#pending-heading").innerText()).trim(),"Checking payment")
  assert.equal(await page.locator("#cash-form").isVisible(),false)
  assert.equal(postAttempts,3)
  await page.screenshot({path:join(artifactDir,`${site}-04-timeout-checking.png`),fullPage:true})

  await page.reload({waitUntil:"networkidle"})
  await waitForVisible("#receipt-stage")
  assert.equal((await page.locator("#receipt-change").innerText()).trim(),"RM5.00")
  assert.equal((await page.locator("#receipt-id").innerText()).trim(),timeoutReceipt.receiptId)
  assert.equal(postAttempts,3)
  assert.equal(lookupAttempts,3)
  await page.screenshot({path:join(artifactDir,`${site}-05-timeout-recovered.png`),fullPage:true})
  await page.setViewportSize({width:390,height:844})
  await page.screenshot({path:join(artifactDir,`${site}-06-mobile-receipt.png`),fullPage:true})
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth+1),true)
  await page.setViewportSize({width:1440,height:1050})

  assert.deepEqual(pageErrors,[])
  console.log(JSON.stringify({
    site,
    totalSen:lostResponseReceipt.totalSen,
    changeSen:lostResponseReceipt.changeSen,
    orderNumber:lostResponseReceipt.orderNumber,
    lostResponsePersistedBeforeSend:true,
    identityCheckedAgainstAuthenticatedLookup:true,
    originalReceiptRecovered:true,
    duplicateSubmitRequests:doubleSubmitRequests,
    timeoutRecovered:true,
    postAttempts,
    lookupAttempts,
    probeAttempts,
    artifacts:artifactDir,
  }))
}finally{
  await browser.close()
}
