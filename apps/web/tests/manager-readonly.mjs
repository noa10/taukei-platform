// Read-only manager browser contract check. No API calls leave the browser.
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {chromium} from 'playwright-core'
import {createServer} from 'vite'

process.env.TAUKEI_API_TARGET='http://127.0.0.1:3101'
process.env.VITE_TAUKEI_INSTALLATION_ID='a'
process.env.VITE_TAUKEI_MANAGER_MODE='read-only'
const server=await createServer({server:{port:0,host:'127.0.0.1'}})
let browser
try{
  await server.listen()
  browser=await chromium.launch({channel:'chrome'})
  const page=await browser.newPage({viewport:{width:360,height:760}})
  page.setDefaultTimeout(5000)
  const pageErrors=[]
  page.on('pageerror',error=>pageErrors.push(error.message))
  const requests=[]
  page.on('request',request=>{
    const url=new URL(request.url())
    if(url.pathname.startsWith('/api/'))requests.push({method:request.method(),path:url.pathname,search:url.search})
  })
  const money={totalSen:2000,tenderedSen:3000,changeSen:1000}
  const checkoutId='checkout-known'
  const receiptId='receipt-one'
  let reportedDate
  const expectManager=request=>assert.equal(request.headers().authorization,'Bearer manager-token')
  await page.route('**/api/**',route=>route.fulfill({status:404,json:{code:'NOT_FOUND',message:'Unexpected API request',statusCode:404}}))
  await page.route(/\/api\/v1\/health\/ready$/,route=>route.fulfill({json:{service:'api',status:'ready',installationId:'a',brandName:'Synthetic a'}}))
  await page.route(/\/api\/v1\/reports\/sales\?/,route=>{
    expectManager(route.request())
    const params=new URL(route.request().url()).searchParams
    assert.equal(params.get('include'),'transactions')
    reportedDate=params.get('businessDate')
    return route.fulfill({json:{businessDate:reportedDate,saleCount:2,...money,transactions:[
      {receiptId:'receipt-one',orderNumber:'10',cashierId:'cashier',paidAt:'2026-12-24T01:00:00Z',totalSen:1500,tenderedSen:2000,changeSen:500},
      {receiptId:'receipt-two',orderNumber:'11',cashierId:'cashier',paidAt:'2026-12-24T02:00:00Z',totalSen:500,tenderedSen:1000,changeSen:500},
    ]}})
  })
  await page.route(/\/api\/v1\/reports\/sales\.csv\?/,route=>{
    expectManager(route.request())
    const date=new URL(route.request().url()).searchParams.get('businessDate')
    return route.fulfill({
      headers:{'content-type':'text/csv; charset=utf-8','content-disposition':`attachment; filename="sales-a-${date}.csv"`},
      body:`order_id,receipt_id,order_number,business_date,payment_method,total_sen,tendered_sen,change_sen,status,paid_at,cashier_id\norder-1,receipt-one,10,${date},cash,1500,2000,500,paid,2026-12-24T01:00:00Z,cashier\n`,
    })
  })
  await page.route(/\/api\/v1\/checkouts\/([^/]+)$/,route=>{
    expectManager(route.request())
    const id=decodeURIComponent(new URL(route.request().url()).pathname.split('/').pop())
    if(id!==checkoutId)return route.fulfill({status:404,json:{code:'CHECKOUT_NOT_FOUND',message:'No committed checkout exists for this caller.',statusCode:404}})
    return route.fulfill({json:{status:'paid',saleId:'sale-1',receiptId,orderId:'order-1',orderNumber:'10',
      businessDate:reportedDate,totalSen:1500,tenderedSen:2000,changeSen:500,
      lines:[{lineNumber:1,productId:'product-1',name:'Coffee',quantity:1,unitPriceSen:1500,lineTotalSen:1500,modifiers:[]}]}})
  })
  await page.goto(server.resolvedUrls.local[0]+'manager.html')
  assert(await page.isVisible('#access'))
  assert.equal(await page.textContent('#expected-label'),'Expected receipt ID (optional comparison)')
  assert(await page.locator('#drawer').evaluate(element=>element.hidden))
  assert(await page.locator('#balance').evaluate(element=>element.hidden))
  assert(await page.locator('#uncertain').evaluate(element=>element.hidden))
  await page.fill('#token','manager-token')
  await page.click('#login button')
  await page.waitForSelector('#workspace')
  await page.waitForSelector('#totals dd')
  const date=await page.inputValue('#day')
  assert.match(date,/^\d{4}-\d{2}-\d{2}$/)
  assert.equal(reportedDate,date)
  assert.deepEqual(await page.locator('#totals dd').allTextContents(),['RM20.00','2','RM30.00','RM10.00'])
  assert.deepEqual(await page.evaluate(()=>({local:Object.keys(localStorage),session:Object.keys(sessionStorage)})),{local:[],session:[]})
  for(const id of ['#drawer','#load-drawer','#drawer-event','#reconcile-drawer','#balance','#uncertain'])
    assert.equal(await page.isVisible(id),false,`${id} should be hidden in read-only mode`)
  assert.equal(await page.locator('#history details').count(),2)
  assert.match(await page.textContent('#history'),/receipt-one/)
  await page.fill('#filter','receipt-one')
  assert.equal(await page.locator('#history details').count(),1)
  await page.fill('#filter','missing')
  assert.equal(await page.locator('#history details').count(),0)
  await page.fill('#filter','')
  assert.equal(await page.locator('#history details').count(),2)

  const downloadPromise=page.waitForEvent('download')
  await page.click('#export')
  const download=await downloadPromise
  assert.equal(download.suggestedFilename(),`sales-a-${date}.csv`)
  const csv=await readFile(await download.path(),'utf8')
  assert.match(csv,/^order_id,receipt_id,/m)
  assert.match(csv,new RegExp(`order-1,receipt-one,10,${date},cash,1500,2000,500,paid`))

  const lookup=async(checkout,expected='')=>{
    await page.fill('#checkout',checkout)
    await page.fill('#expected',expected)
    await page.click('#search button')
  }
  await lookup('missing-checkout')
  await page.getByText('Unresolved. No matching receipt is available to this account.').waitFor()
  assert.equal(await page.locator('#result form').count(),0)
  await lookup(checkoutId,'receipt-two')
  await page.getByText('Unresolved. The receipt ID differs from the saved reference.').waitFor()
  assert.equal(await page.locator('#result form').count(),0)
  await lookup(checkoutId,receiptId)
  await page.getByText('Recorded receipt only. This lookup does not clear a hold.').waitFor()
  assert.match(await page.textContent('#result'),/receipt-one/)
  assert.equal(await page.locator('#result form').count(),0)
  await lookup(checkoutId)
  await page.getByText('Recorded receipt only. This lookup does not clear a hold.').waitFor()
  assert.match(await page.textContent('#result'),/Cash receivedRM20\.00/)
  assert.equal(await page.locator('#result form').count(),0)

  const apiRequests=requests.filter(request=>request.path.startsWith('/api/'))
  assert(apiRequests.length>0)
  assert.deepEqual(apiRequests.filter(request=>request.method!=='GET'),[])
  const allowed=new Set(['/api/v1/health/ready','/api/v1/reports/sales','/api/v1/reports/sales.csv',
    '/api/v1/checkouts/checkout-known','/api/v1/checkouts/missing-checkout'])
  assert.deepEqual(apiRequests.filter(request=>!allowed.has(request.path)),[])
  assert.equal(apiRequests.some(request=>request.path.startsWith('/api/v1/cash/')),false)
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))

  await page.click('#lock')
  assert.equal(await page.isVisible('#workspace'),false)
  assert(await page.isVisible('#access'))
  assert.equal(await page.textContent('#history'),'')
  assert.equal(await page.textContent('#result'),'')
  assert.deepEqual(pageErrors,[])
  console.log('manager-readonly: ok')
} finally {
  await browser?.close()
  await server.close()
}
