// Run only against disposable native A/B fixtures. The setup creates synthetic cash sales.
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import {join} from "node:path"
import {randomUUID} from "node:crypto"
import {chromium} from "playwright-core"

const {SITE_A,SITE_B}=process.env
const token=(root,role)=>readFileSync(join(root,role+".token"),"utf8").trim()
const url="http://127.0.0.1:5197"
const id=randomUUID()
const payload={
  method:"POST",headers:{"Content-Type":"application/json",Authorization:"Bearer "+token(SITE_A,"cashier"),"Idempotency-Key":randomUUID()},
  body:JSON.stringify({checkoutId:id,shiftId:"shift-synthetic-001",
    items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
    payment:{method:"cash",tenderedSen:2000}})
}
const root="http://127.0.0.1:3101/api/v1"
assert.equal((await fetch(root+"/cash/intents",payload)).status,201)
const setup=await fetch(root+"/sales",payload)
assert.equal(setup.status,201)
const sale=await setup.json()
const browser=await chromium.launch({channel:process.env.TAUKEI_BROWSER??"chrome"})
try{
  const page=await browser.newPage({viewport:{width:1280,height:900}})
  page.setDefaultTimeout(6000)
  const writes=[]
  page.on("request",req=>{if(req.method()!=="GET")writes.push(req.method())})
  await page.goto(url+"/manager.html")
  const login=async value=>{
    await page.fill("#token",value)
    await page.click("#login button")
    await page.waitForFunction(()=>!document.querySelector("#token").disabled)
  }
  for(const denied of [token(SITE_B,"manager"),token(SITE_A,"cashier")]){
    await login(denied)
    assert.equal(await page.isVisible("#workspace"),false)
    assert.match(await page.textContent("#message"),/Unable/)
  }
  await login(token(SITE_A,"manager"))
  await page.waitForSelector("#totals dd")
  assert.equal(await page.inputValue("#day"),sale.businessDate)
  const download=page.waitForEvent("download")
  await page.click("#export")
  const rows=readFileSync(await (await download).path(),"utf8").trim().split("\n").slice(1).map(row=>row.split(","))
  assert(rows.some(row=>row[1]===sale.receiptId))
  assert(rows.every(row=>row[3]===sale.businessDate))
  const amount=i=>"RM"+(rows.reduce((sum,row)=>sum+Number(row[i]),0)/100).toLocaleString("en-US",{minimumFractionDigits:2,maximumFractionDigits:2})
  assert.deepEqual(await page.locator("#totals dd").allTextContents(),[amount(5),String(rows.length),amount(6),amount(7)])
  await page.fill("#counted",amount(5))
  await page.waitForFunction(()=>document.querySelector("#variance").textContent.includes("matches"))
  await page.fill("#counted","0")
  await page.waitForFunction(()=>document.querySelector("#variance").textContent.includes("Short by"))
  const second={...payload,headers:{...payload.headers,"Idempotency-Key":randomUUID()},
    body:JSON.stringify({...JSON.parse(payload.body),checkoutId:randomUUID()})}
  for(const path of ["/cash/intents","/sales"])assert.equal((await fetch(root+path,second)).status,201)
  await page.fill("#counted","30")
  await page.waitForFunction(()=>document.querySelector("#variance").textContent.includes("Refresh and recount"))
  assert.equal(await page.inputValue("#counted"),"")
  async function lookup(value,expected=""){
    await page.fill("#checkout",value)
    await page.fill("#expected",expected)
    await page.click("#search button")
    await page.waitForFunction(()=>document.querySelector("#result").textContent.length>0)
    return page.textContent("#result")
  }
  assert.match(await lookup(randomUUID()),/Unresolved/)
  assert.match(await lookup(id,randomUUID()),/differs/)
  assert.equal(await page.locator("#result form").count(),0)
  assert((await lookup(id,sale.receiptId)).includes(sale.receiptId))
  if(process.env.PREVIEW)await page.screenshot({path:process.env.PREVIEW,fullPage:true})
  await page.setViewportSize({width:375,height:812})
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
  assert.deepEqual(writes,[])
  await page.fill("#result input","Synthetic drawer verified")
  await page.click("#result button")
  await page.getByText(/Paid confirmation recorded/).waitFor()
  await lookup(id,sale.receiptId)
  await page.getByText("Synthetic drawer verified").waitFor()
  assert.equal(await page.locator("#result form").count(),0)
  const till=await browser.newPage()
  let salePosts=0
  till.on("request",req=>{if(req.url().endsWith("/sales")&&req.method()==="POST")salePosts++})
  await till.goto(url)
  await till.fill("#token-input",token(SITE_A,"cashier"))
  await till.click("#connect-btn")
  const prepared=till.waitForResponse(r=>r.url().endsWith("/cash/intents"))
  till.once("dialog",dialog=>dialog.dismiss())
  await till.click("#pay-btn")
  const held=(await (await prepared).json()).checkoutId
  await till.waitForSelector("#check-payment-btn:enabled")
  await till.click("#check-payment-btn")
  await till.waitForSelector("#check-payment-btn:enabled")
  assert.equal(await till.isVisible("#pay-btn"),false)
  assert.match(await lookup(held),/Pending/)
  await page.fill("#result input","Synthetic no cash verified")
  page.once("dialog",dialog=>dialog.accept())
  await page.click("#result button")
  await page.getByText(/Released. Late payments/).waitFor()
  assert.match(await lookup(held),/No cash release recorded/)
  assert.match(await page.textContent("#result"),/Synthetic no cash verified/)
  await till.click("#check-payment-btn")
  await till.waitForSelector("#check-payment-btn:enabled",{timeout:6000})
  await till.reload()
  await till.waitForSelector("#check-payment-btn:enabled",{timeout:6000})
  assert.equal(await till.isVisible("#pay-btn"),false)
  assert.equal(salePosts,0)
  await till.close()
  await page.fill("#day","2001-01-01")
  await page.locator("#day").dispatchEvent("change")
  await page.waitForFunction(()=>document.querySelector("#updated").textContent.includes("No sales"))
  assert.equal(await page.textContent("#result"),"")
  // Delay a valid report until after sign-out. It must not repopulate the screen.
  let release
  const gate=new Promise(resolve=>{ release=resolve })
  await page.route("**/reports/sales?*",async route=>{
    const response=await route.fetch()
    await gate
    await route.fulfill({response}).catch(()=>{})
  })
  const pending=page.waitForRequest(req=>req.url().includes("/reports/sales?"))
  await page.click("#refresh")
  await pending
  await page.click("#lock")
  release()
  await page.unrouteAll({behavior:"wait"})
  assert.equal(await page.isVisible("#workspace"),false)
  assert.equal(await page.textContent("#totals"),"")
  assert.equal(await page.inputValue("#counted"),"")
  assert.equal(await page.textContent("#variance"),"")
  assert.equal(await page.inputValue("#token"),"")
  assert.deepEqual(writes,["POST","POST"])
  console.log("Manager dashboard passed: access, daily totals, CSV, missing/mismatch/match, mobile width, date change, sign-out, paid confirmation and no-cash release")
} finally {await browser.close()}
