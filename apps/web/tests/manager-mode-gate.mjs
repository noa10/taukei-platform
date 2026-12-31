// Browser gate check for defined-but-empty and unsupported manager modes.
import assert from 'node:assert/strict'
import {mkdtemp, readFile, rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {extname, join, resolve, sep} from 'node:path'
import {chromium} from 'playwright-core'
import {build} from 'vite'

const contentTypes={'.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8','.svg':'image/svg+xml','.woff2':'font/woff2'}
const temp=await mkdtemp(join(tmpdir(),'taukei-manager-mode-'))
const browser=await chromium.launch({channel:'chrome',headless:true})
try{
  for(const [index,configured] of ['','readonly','READ-ONLY'].entries()){
    process.env.VITE_TAUKEI_INSTALLATION_ID='central'
    process.env.VITE_TAUKEI_STAFF_HOST='pos.example.org'
    process.env.VITE_TAUKEI_MANAGER_MODE=configured
    delete process.env.TAUKEI_TEST_SYNTHETIC_STAFF
    const outDir=join(temp,String(index))
    await build({mode:'production',logLevel:'error',build:{outDir,emptyOutDir:true}})
    const context=await browser.newContext({viewport:{width:390,height:844}})
    const page=await context.newPage()
    page.setDefaultTimeout(5000)
    const pageErrors=[]
    const apiRequests=[]
    const externalRequests=[]
    page.on('pageerror',error=>pageErrors.push(error.message))
    await page.route('**/*',async route=>{
      const request=route.request()
      const url=new URL(request.url())
      if(url.origin!=='https://pos.example.org'){
        externalRequests.push(request.url())
        return route.abort()
      }
      if(url.pathname.startsWith('/api/')){
        apiRequests.push({method:request.method(),path:url.pathname})
        return route.abort()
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
    await page.goto('https://pos.example.org/manager.html')
    await page.waitForFunction(()=>document.body.textContent?.includes('Manager access locked'))
    assert.equal(await page.textContent('body'),'Manager access locked. Check the manager mode configuration.')
    assert.equal(await page.locator('#drawer').count(),0)
    assert.equal(await page.locator('#workspace').count(),0)
    assert.equal(apiRequests.length,0)
    assert.deepEqual(externalRequests,[])
    assert(pageErrors.some(message=>message.includes('Unsupported manager mode')),`Expected unsupported mode error for ${JSON.stringify(configured)}`)
    await context.close()
  }
  console.log('manager-mode-gate: ok (empty and unsupported modes fail closed)')
}finally{
  await browser.close()
  await rm(temp,{recursive:true,force:true})
}
