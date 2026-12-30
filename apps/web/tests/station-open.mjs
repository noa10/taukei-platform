import assert from 'node:assert/strict'
import {chromium} from 'playwright-core'
import {build} from 'vite'

const browser=await chromium.launch({channel:'chrome'})
try{
  for(const lab of ['', 'synthetic']){
    process.env.VITE_TAUKEI_INSTALLATION_ID='demo'
    process.env.VITE_TAUKEI_STAFF_HOST='pos.example.org'
    process.env.VITE_TAUKEI_CASH_LAB=lab
    const {output}=await build({logLevel:'error',build:{write:false,rollupOptions:{input:'station.html'}}})
    const page=await browser.newPage()
    page.setDefaultTimeout(3000)
    const scope={installationId:'demo',outletId:'outlet-demo'}
    const attempts=[]
    let reply={practice:true,status:'open'}
    await page.route('**/*',route=>{
      const request=route.request(),url=new URL(request.url())
      assert.equal(url.origin,'https://pos.example.org')
      const asset=output.find(file=>'/'+file.fileName===url.pathname)
      if(asset)return route.fulfill({body:asset.code??asset.source,contentType:asset.code?'text/javascript':url.pathname.endsWith('.css')?'text/css':'text/html'})
      if(url.pathname==='/api/v1/catalog')return route.fulfill({json:{...scope,products:[]}})
      if(url.pathname!=='/api/v1/catalog/open')return route.abort()
      assert.equal(request.method(),'POST')
      assert.equal(request.headers().authorization,'Bearer staff')
      const body=request.postDataJSON()
      attempts.push(body)
      if(attempts.length===1)return route.abort()
      if(body.openingSen!==attempts[0].openingSen)return route.fulfill({status:409})
      return route.fulfill({json:{...scope,...body,...reply}})
    })
    await page.goto('https://pos.example.org/station.html')
    const submit=async()=>{
      await page.fill('#token','staff')
      await page.click('#connect')
      await page.waitForSelector('#connect:enabled, #lock:visible',{state:'attached'})
    }
    await page.fill('#shift','morning')
    await page.waitForSelector('#connect:enabled')
    assert.equal(await page.isVisible('#openShift'),!!lab)
    if(lab){
      await page.check('#openShift')
      for(const value of ['-1','0.001','1000000']){
        await page.fill('#opening',value)
        await submit()
        assert.equal(await page.isVisible('#workspace'),false)
      }
      assert.equal(attempts.length,0)
      const expected={shiftId:'morning',openingSen:99999999}
      await page.fill('#opening','999999.99')
      await submit()
      assert.deepEqual(attempts,[expected])
      assert.equal(await page.isVisible('#workspace'),false)
      await page.fill('#opening','0')
      await submit()
      assert.equal(attempts[1].openingSen,0)
      assert.equal(await page.isVisible('#workspace'),false)
      await page.fill('#opening','999999.99')
      for(const invalid of [{practice:false},{status:'closed'},{shiftId:'other'},{openingSen:0},{outletId:'other'}]){
        reply={practice:true,status:'open',...invalid}
        await submit()
        assert.equal(await page.isVisible('#workspace'),false)
      }
      reply={practice:true,status:'open'}
      await submit()
      await page.waitForSelector('#workspace')
      assert.deepEqual(attempts.at(-1),expected)
      await page.click('#lock')
      assert.equal(await page.isChecked('#openShift'),false)
      await page.fill('#shift','morning')
    }
    const count=attempts.length
    await submit()
    await page.waitForSelector('#workspace')
    if(lab){
      await page.evaluate(()=>sessionStorage.setItem('taukei.quote.demo','saved-ticket'))
      await page.click('#lock')
      assert.equal(await page.isVisible('#openShift'),false)
      await page.fill('#shift','morning')
      await submit()
      await page.waitForSelector('#resume')
    }
    assert.equal(attempts.length,count)
    await page.close()
  }
  console.log('Station practice opening, retry and reconnect passed')
}finally{await browser.close()}
