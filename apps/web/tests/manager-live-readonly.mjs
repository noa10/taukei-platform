// Disposable live-API manager read-only journey. The browser speaks only HTTPS
// to the exact synthetic test authority; this test forwards those requests to
// the real loopback API with the harness client certificate.
import assert from 'node:assert/strict'
import {readFile} from 'node:fs/promises'
import {extname, join, resolve, sep} from 'node:path'
import https from 'node:https'
import {chromium} from 'playwright-core'
import {build} from 'vite'

const [scratch,portRaw,checkoutId,receiptId,orderNumber,businessDate,outDir]=process.argv.slice(2)
assert.ok(scratch&&portRaw&&checkoutId&&receiptId&&orderNumber&&businessDate&&outDir,'Expected scratch, port, sale identity and build output directory')
const port=Number(portRaw)
const site='bakaris-synthetic'
const host='pos.bakaris-synthetic.test'
const origin='https://'+host
const managerToken=(await readFile(join(scratch,'manager-token'),'utf8')).trim()
const cashierToken=(await readFile(join(scratch,'cashier-token'),'utf8')).trim()
const ca=await readFile(join(scratch,'ca.crt'))
const clientCert=await readFile(join(scratch,'client.crt'))
const clientKey=await readFile(join(scratch,'client.key'))

await build({mode:'synthetic-test',logLevel:'error',build:{outDir,emptyOutDir:true}})
const managerHtml=await readFile(join(outDir,'manager.html'),'utf8')
assert.match(managerHtml,/src="\/assets\/manager-[^"]+\.js"/)
assert.doesNotMatch(managerHtml,/\/src\/manager\.ts/)

const contentTypes={
  '.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8',
  '.css':'text/css; charset=utf-8','.svg':'image/svg+xml','.woff2':'font/woff2',
  '.png':'image/png','.json':'application/json; charset=utf-8',
}
const apiRequests=[]
const externalRequests=[]
const forwardToApi=request=>new Promise((resolvePromise,reject)=>{
  const url=new URL(request.url())
  const headers={host}
  for(const name of ['authorization','content-type','accept','content-length']){
    const value=request.headers()[name]
    if(value!==undefined)headers[name]=value
  }
  const client=https.request({
    hostname:'127.0.0.1',port,servername:host,path:url.pathname+url.search,method:request.method(),headers,
    ca,cert:clientCert,key:clientKey,rejectUnauthorized:true,minVersion:'TLSv1.3',
  },response=>{
    const chunks=[]
    response.on('data',chunk=>chunks.push(chunk))
    response.on('end',()=>resolvePromise({status:response.statusCode,headers:response.headers,body:Buffer.concat(chunks)}))
  })
  client.on('error',reject)
  const body=request.postDataBuffer()
  if(body)client.write(body)
  client.end()
})

const browser=await chromium.launch({channel:'chrome',headless:true})
try{
  const context=await browser.newContext({viewport:{width:390,height:844},acceptDownloads:true})
  const page=await context.newPage()
  page.setDefaultTimeout(10000)
  const recoveryKey=`drawer-pending:${site}`
  const legacyRecovery=JSON.stringify({shiftId:'legacy-shift',eventId:'legacy-event'})
  await page.addInitScript(({key,value,origin})=>{
    if(location.origin===origin)localStorage.setItem(key,value)
  },{key:recoveryKey,value:legacyRecovery,origin})
  const pageErrors=[]
  page.on('pageerror',error=>pageErrors.push(error.message))
  await page.route('**/*',async route=>{
    const request=route.request()
    const url=new URL(request.url())
    if(url.origin!==origin){
      externalRequests.push(request.url())
      return route.abort()
    }
    if(url.pathname.startsWith('/api/')){
      const entry={method:request.method(),path:url.pathname,search:url.search,
        authorization:request.headers().authorization??'',status:null,cacheControl:''}
      apiRequests.push(entry)
      try{
        const result=await forwardToApi(request)
        entry.status=result.status
        entry.cacheControl=String(result.headers['cache-control']??'')
        const headers={}
        for(const name of ['content-type','content-disposition','cache-control','pragma']){
          if(result.headers[name]!==undefined)headers[name]=result.headers[name]
        }
        await route.fulfill({status:result.status,headers,body:result.body})
      }catch(error){
        await route.abort()
        throw error
      }
      return
    }
    const relative=decodeURIComponent(url.pathname).replace(/^\/+/,'')
    const file=resolve(outDir,relative||'manager.html')
    if(file!==resolve(outDir)&&!file.startsWith(resolve(outDir)+sep))return route.abort()
    try{
      const body=await readFile(file)
      return route.fulfill({status:200,headers:{'content-type':contentTypes[extname(file)]??'application/octet-stream'},body})
    }catch{
      return route.fulfill({status:404,body:'Not found'})
    }
  })

  await page.goto(origin+'/manager.html')
  assert(await page.isVisible('#access'))
  assert.equal(await page.textContent('#expected-label'),'Expected receipt ID (optional comparison)')
  for(const id of ['#drawer','#drawer-event','#load-drawer','#reconcile-drawer','#balance','#uncertain','#counter-note'])
    assert.equal(await page.isVisible(id),false,`${id} should be hidden before sign-in`)

  await page.fill('#token',managerToken)
  await page.click('#login button')
  await page.waitForSelector('#workspace')
  await page.waitForSelector('#totals dd')
  if(await page.inputValue('#day')!==businessDate){
    await page.fill('#day',businessDate)
    await page.dispatchEvent('#day','change')
    await page.waitForFunction(date=>document.querySelector('#updated')?.textContent?.includes(date),businessDate)
    await page.waitForSelector('#totals dd')
  }
  assert.equal(await page.inputValue('#day'),businessDate)
  assert.match(await page.textContent('#scope'),/Synthetic Restaurant · BAKARIS-SYNTHETIC/)
  assert.deepEqual(await page.locator('#totals dd').allTextContents(),['RM10.00','1','RM20.00','RM10.00'])
  assert.match(await page.textContent('#history'),new RegExp(receiptId))
  assert.match(await page.textContent('#history'),new RegExp('#'+orderNumber))
  for(const id of ['#drawer','#drawer-event','#load-drawer','#reconcile-drawer','#balance','#uncertain','#counter-note'])
    assert.equal(await page.isVisible(id),false,`${id} should be hidden in read-only mode`)
  assert.equal(await page.locator('#drawer').evaluate(element=>element.hidden),true)
  assert.deepEqual(await page.evaluate(()=>({local:Object.keys(localStorage),session:Object.keys(sessionStorage)})),{local:[recoveryKey],session:[]})
  assert.equal(await page.evaluate(key=>localStorage.getItem(key),recoveryKey),legacyRecovery)
  assert.equal(await page.isVisible('#uncertain'),false)

  const downloadPromise=page.waitForEvent('download')
  await page.click('#export')
  const download=await downloadPromise
  assert.equal(download.suggestedFilename(),`sales-${site}-${businessDate}.csv`)
  const csv=await readFile(await download.path(),'utf8')
  const rows=csv.trim().split('\n')
  assert.equal(rows[0],'order_id,receipt_id,order_number,business_date,payment_method,total_sen,tendered_sen,change_sen,status,paid_at,cashier_id')
  const row=rows[1].split(',')
  assert.equal(row[1],receiptId)
  assert.equal(row[2],orderNumber)
  assert.equal(row[3],businessDate)
  assert.equal(row[4],'cash')
  assert.equal(row[5],'1000')
  assert.equal(row[6],'2000')
  assert.equal(row[7],'1000')
  assert.equal(row[8],'settled')
  assert.equal(row[10],'manager-bakaris-synthetic')

  const lookup=async(id,expected='')=>{
    await page.fill('#checkout',id)
    await page.fill('#expected',expected)
    await page.click('#search button')
  }
  await lookup(checkoutId,receiptId)
  await page.getByText('Recorded receipt only. This lookup does not clear a hold.').waitFor()
  assert.match(await page.textContent('#result'),new RegExp(receiptId))
  assert.match(await page.textContent('#result'),new RegExp(orderNumber))
  assert.match(await page.textContent('#result'),/Cash receivedRM20\.00/)
  assert.equal(await page.locator('#result form').count(),0)
  await lookup(checkoutId,'different-receipt')
  await page.getByText('Unresolved. The receipt ID differs from the saved reference.').waitFor()
  assert.equal(await page.locator('#result form').count(),0)
  await lookup('missing-checkout')
  await page.getByText('Unresolved. No matching receipt is available to this account.').waitFor()
  assert.equal(await page.locator('#result form').count(),0)
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))

  await page.click('#lock')
  assert.equal(await page.isVisible('#workspace'),false)
  assert(await page.isVisible('#access'))
  assert.equal(await page.textContent('#history'),'')
  assert.equal(await page.textContent('#result'),'')
  assert.equal(await page.evaluate(key=>localStorage.getItem(key),recoveryKey),legacyRecovery)

  await page.fill('#token',cashierToken)
  await page.click('#login button')
  await page.getByText('Unable to verify this report. Check the installation, connection and manager or owner access.').waitFor()
  assert.equal(await page.isVisible('#workspace'),false)
  assert(await page.isVisible('#access'))
  assert.deepEqual(pageErrors,[])
  assert.deepEqual(externalRequests,[])

  const allowed=new Set(['/api/v1/health/ready','/api/v1/reports/sales','/api/v1/reports/sales.csv',
    `/api/v1/checkouts/${checkoutId}`,'/api/v1/checkouts/missing-checkout'])
  assert(apiRequests.length>0)
  assert.deepEqual(apiRequests.filter(request=>request.method!=='GET'),[])
  assert.deepEqual(apiRequests.filter(request=>!allowed.has(request.path)),[])
  assert.equal(apiRequests.some(request=>request.path.startsWith('/api/v1/cash/')),false)
  const managerReport=apiRequests.find(request=>request.path==='/api/v1/reports/sales'&&request.authorization==='Bearer '+managerToken)
  assert.equal(managerReport?.status,200)
  assert.equal(managerReport?.cacheControl,'no-store')
  const managerCsv=apiRequests.find(request=>request.path==='/api/v1/reports/sales.csv'&&request.authorization==='Bearer '+managerToken)
  assert.equal(managerCsv?.status,200)
  assert.equal(managerCsv?.cacheControl,'no-store')
  const managerReceipt=apiRequests.find(request=>request.path===`/api/v1/checkouts/${checkoutId}`&&request.authorization==='Bearer '+managerToken)
  assert.equal(managerReceipt?.status,200)
  assert.equal(managerReceipt?.cacheControl,'no-store')
  const cashierReport=apiRequests.find(request=>request.path==='/api/v1/reports/sales'&&request.authorization==='Bearer '+cashierToken)
  assert.equal(cashierReport?.status,403)
  console.log('manager-live-readonly: ok (real mTLS API report, CSV, receipt, cashier denial, no legacy requests)')
}finally{
  await browser.close()
}
