import assert from "node:assert/strict"
import {chromium} from "playwright-core"

const baseUrl=process.env.TAUKEI_E2E_URL??"http://127.0.0.1:5173"
const staffToken=process.env.TAUKEI_E2E_TOKEN
if(!staffToken)throw new Error("Set TAUKEI_E2E_TOKEN to a disposable one-hour cashier token")

const browser=await chromium.launch({channel:"msedge",headless:true})
const context=await browser.newContext({viewport:{width:1440,height:1050}})
context.on("dialog",dialog=>dialog.message().startsWith("Checkout verified.")?dialog.accept():dialog.dismiss())
let createRequests=0
let receiptBody=null

await context.route("**/api/v1/sales",async route=>{
  createRequests+=1
  await new Promise(resolve=>setTimeout(resolve,350))
  const response=await route.fetch()
  const body=await response.text()
  if(response.status()===201)receiptBody=JSON.parse(body)
  await route.fulfill({status:response.status(),headers:response.headers(),body})
})

const pageErrors=[]

async function openTill() {
  const page=await context.newPage()
  page.on("pageerror",error=>pageErrors.push(error.message))
  await page.goto(baseUrl,{waitUntil:"networkidle"})
  await page.locator("#connection-label").filter({hasText:"API ready"}).waitFor({timeout:15000})
  return page
}

async function waitForText(page,selector,text,timeout=15000) {
  await page.waitForFunction(({selector,text})=>document.querySelector(selector)?.textContent?.includes(text),{selector,text},{timeout})
}

try {
  const first=await openTill()
  await first.fill("#token-input",staffToken)
  await first.click("#connect-btn")
  await waitForText(first,"#session-status","Staff session verified")
  await waitForText(first,"#connection-label","API ready")
  const installationId=await first.locator("#connection").getAttribute("data-installation")

  const second=await openTill()
  await waitForText(second,"#session-status","Staff session verified")
  assert.equal(await first.locator("#pay-btn").isEnabled(),true)
  assert.equal(await second.locator("#pay-btn").isEnabled(),true)

  await Promise.all([
    first.evaluate(()=>new Promise(resolve=>setTimeout(()=>{
      document.querySelector("#cash-form")?.requestSubmit()
      resolve()
    },150))),
    second.evaluate(()=>new Promise(resolve=>setTimeout(()=>{
      document.querySelector("#cash-form")?.requestSubmit()
      resolve()
    },150))),
  ])

  await first.locator("#receipt-stage").waitFor({state:"visible",timeout:15000})
  await second.locator("#receipt-stage").waitFor({state:"visible",timeout:15000})
  assert.ok(receiptBody)
  assert.equal(createRequests,1)
  assert.equal((await first.locator("#receipt-id").innerText()).trim(),receiptBody.receiptId)
  assert.equal((await second.locator("#receipt-id").innerText()).trim(),receiptBody.receiptId)
  assert.equal((await first.locator("#receipt-total").innerText()).trim(),"RM15.00")
  assert.equal(await first.evaluate(()=>document.activeElement?.id),"receipt-heading")
  assert.equal(await second.evaluate(()=>document.activeElement?.id),"receipt-heading")
  assert.deepEqual(pageErrors,[])

  const unsupported=await browser.newContext({viewport:{width:1440,height:1050}})
  await unsupported.addInitScript(()=>{
    Object.defineProperty(navigator,"locks",{value:undefined,configurable:true})
  })
  const noLocks=await unsupported.newPage()
  const noLockErrors=[]
  noLocks.on("pageerror",error=>noLockErrors.push(error.message))
  noLocks.on("request",request=>{
    if(request.method()==="POST")createRequests+=1
  })
  await noLocks.goto(baseUrl,{waitUntil:"networkidle"})
  await waitForText(noLocks,"#session-status","could not open its shared browser lock")
  await noLocks.fill("#token-input",staffToken)
  await noLocks.click("#connect-btn")
  await waitForText(noLocks,"#session-status","could not open its shared browser lock")
  assert.equal(await noLocks.locator("#pay-btn").isDisabled(),true)
  assert.equal(await noLocks.evaluate(()=>document.querySelector("#connection")?.dataset.installation),"")
  assert.equal(await noLocks.locator("#connection-label").innerText(),"Checking API…")
  assert.equal(await noLocks.evaluate(()=>localStorage.length),0)
  assert.equal(createRequests,1)
  assert.deepEqual(noLockErrors,[])
  await unsupported.close()

  console.log(JSON.stringify({
    installationId,
    tabs:2,
    coordination:"web-locks",
    createRequests,
    sharedReceiptId:receiptBody.receiptId,
    orderNumber:receiptBody.orderNumber,
    bothTabsShowReceipt:true,
    missingLocksFailClosed:true,
  }))
}finally{
  await browser.close()
}
