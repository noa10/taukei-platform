import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {chromium} from 'playwright-core'
import {request} from 'node:http'

const sessionLine=/^X-Table-Session: ([0-9a-f]{64})$/.exec(
  readFileSync(process.argv[2],'utf8').trim(),
)
assert.ok(sessionLine,'Expected one X-Table-Session fixture line with a 64-character lowercase hex token')
const token=sessionLine[1]
const browser=await chromium.launch({channel:'chrome',headless:true})
try {
  const page=await browser.newPage({viewport:{width:390,height:844}})
  let requests=0
  // Substitute only the HTTPS edge. Forward the browser request to the real loopback service.
  await page.route('**/*',async route=>{
    const r=route.request()
    const url=new URL(r.url())
    if(url.origin!=='https://guest.example.org'||url.href.includes(token))return route.abort()
    const headers={host:url.host}
    for(const name of ['content-length','transfer-encoding']){
      const value=r.headers()[name]
      if(value!==undefined)headers[name]=value
    }
    if(url.pathname==='/menu'){
      assert.equal(r.headers()['x-table-session'],token)
      assert.equal(r.headers().cookie,undefined)
      requests++
      headers['x-table-session']=token
    }
    const result=await new Promise((resolve,reject)=>{
      request({hostname:'127.0.0.1',port:14352,path:url.pathname,method:r.method(),headers},res=>{
        const chunks=[]
        res.on('data',chunk=>chunks.push(chunk))
        res.on('end',()=>resolve({status:res.statusCode,headers:res.headers,body:Buffer.concat(chunks)}))
      }).on('error',reject).end(r.postDataBuffer()??undefined)
    })
    if(url.pathname==='/menu')assert.equal(result.status,200)
    await route.fulfill(result)
  })
  await page.goto('https://guest.example.org/#'+token)
  await page.getByText('RM 6.00').waitFor({timeout:4000})
  assert.equal(page.url(),'https://guest.example.org/')
  assert.equal(await page.locator('article').count(),1)
  assert.equal(await page.evaluate(()=>localStorage.length+sessionStorage.length),0)
  await page.reload()
  await page.getByText(/Scan the current/).waitFor({timeout:3000})
  assert.equal(requests,1)
  console.log('Guest Chrome: table menu, fragment removal, no storage, reload locked')
} finally {await browser.close()}
