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
    const context=await browser.newContext()
    const page=await context.newPage()
    page.setDefaultTimeout(3000)
    const scope={installationId:'demo',outletId:'outlet-demo'}
    const attempts=[],quotes=[]
    let reply={practice:true,status:'open'}, status=200, catalogStatus=200, abort=true, releaseOpen, startedOpen, beforeOpenResponse
    const openingStarted=new Promise(resolve=>{startedOpen=resolve})
    const openingRelease=new Promise(resolve=>{releaseOpen=resolve})
    await page.context().route('**/*',async route=>{
      const request=route.request(),url=new URL(request.url())
      assert.equal(url.origin,'https://pos.example.org')
      const asset=output.find(file=>'/'+file.fileName===url.pathname)
      if(asset)return route.fulfill({body:asset.code??asset.source,contentType:asset.code?'text/javascript':url.pathname.endsWith('.css')?'text/css':'text/html'})
      if(url.pathname==='/api/v1/catalog')return catalogStatus===200?route.fulfill({json:{...scope,products:[{id:'rice',name:'Rice',priceSen:500,modifiers:[]}]}}):route.fulfill({status:catalogStatus})
      if(url.pathname==='/api/v1/catalog/quote'){
        quotes.push(request.postDataJSON())
        return route.abort()
      }
      if(url.pathname!=='/api/v1/catalog/open')return route.abort()
      assert.equal(request.method(),'POST')
      assert.equal(request.headers().authorization,'Bearer staff')
      const body=request.postDataJSON()
      attempts.push(body)
      if(abort){abort=false;startedOpen();await openingRelease;return route.abort()}
      if(beforeOpenResponse){const action=beforeOpenResponse;beforeOpenResponse=undefined;await action()}
      if(status!==200)return route.fulfill({status})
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
      const other=await page.context().newPage()
      other.setDefaultTimeout(3000)
      await other.goto('https://pos.example.org/station.html')
      await other.fill('#shift','existing')
      await other.fill('#token','staff')
      await other.click('#connect')
      await other.waitForSelector('#workspace')
      await other.getByRole('button',{name:'Add to ticket · Rice'}).click()
      assert.match(await other.locator('#lines').textContent(),/1 × Rice/)
      const expected={shiftId:'morning',openingSen:99999999}
      await page.fill('#opening','999999.99')
      const openingAttempt=submit()
      await openingStarted
      await other.waitForFunction(()=>document.querySelector('#notice').textContent.includes('pending'))
      assert.equal(await other.isVisible('#workspace'),true)
      assert.match(await other.locator('#lines').textContent(),/1 × Rice/)
      await other.click('#quote')
      await other.waitForFunction(()=>document.querySelector('#notice').textContent.includes('busy'))
      assert.deepEqual(attempts,[expected])
      releaseOpen()
      await openingAttempt
      await other.click('#quote')
      await other.waitForFunction(()=>document.querySelector('#notice').textContent.includes('pending'))
      assert.match(await other.locator('#lines').textContent(),/1 × Rice/)
      assert.deepEqual(attempts,[expected])
      assert.equal(await page.isVisible('#workspace'),false)
      assert.equal(await page.locator('#opening').isDisabled(),true)
      assert.equal(await page.locator('#shift').isDisabled(),true)
      await page.reload()
      assert.equal(await page.locator('#opening').inputValue(),'999999.99')
      assert.equal(await page.locator('#shift').inputValue(),'morning')
      assert.equal(await page.locator('#openShift').isDisabled(),true)
      // Even tampering with disabled form controls cannot turn recovery into Connect or change the intent.
      await page.evaluate(()=>{
        document.querySelector('#openShift').checked=false
        document.querySelector('#shift').value='other'
        document.querySelector('#opening').value='0'
      })
      const savedAfterLoss=await page.evaluate(()=>localStorage.getItem('taukei.opening.demo'))
      assert.equal(savedAfterLoss,JSON.stringify(expected))
      for(const refusal of [400,403,409]){
        status=refusal
        await submit()
        assert.deepEqual(attempts.at(-1),expected)
        assert.equal(await page.isVisible('#workspace'),false)
        assert.equal(await page.evaluate(()=>localStorage.getItem('taukei.opening.demo')),savedAfterLoss)
        assert.equal(await page.locator('#shift').isDisabled(),true)
      }
      // A failed catalog GET on a previously uncertain opening is not an opening refusal.
      const beforeGet=attempts.length
      catalogStatus=409
      await submit()
      assert.equal(attempts.length,beforeGet)
      assert.equal(await page.evaluate(()=>localStorage.getItem('taukei.opening.demo')),savedAfterLoss)
      assert.equal(await page.isVisible('#workspace'),false)
      catalogStatus=200
      status=200
      for(const invalid of [{practice:false},{status:'closed'},{shiftId:'other'},{openingSen:0},{outletId:'other'}]){
        reply={practice:true,status:'open',...invalid}
        await submit()
        assert.equal(await page.isVisible('#workspace'),false)
      }
      reply={practice:true,status:'open'}
      await submit()
      await page.waitForSelector('#workspace')
      assert.deepEqual(attempts.at(-1),expected)
      assert.equal(await page.evaluate(()=>localStorage.getItem('taukei.opening.demo')),null)
      assert.equal(await other.isVisible('#workspace'),true)
      assert.match(await other.locator('#lines').textContent(),/1 × Rice/)
      const opener=await context.newPage()
      await opener.goto('https://pos.example.org/station.html')
      await opener.fill('#shift','quick')
      await opener.check('#openShift')
      await opener.fill('#opening','1')
      await opener.fill('#token','staff')
      await opener.click('#connect')
      await opener.waitForSelector('#workspace')
      assert.equal(await other.isVisible('#workspace'),true)
      assert.match(await other.locator('#lines').textContent(),/1 × Rice/)
      await opener.close()
      // The opening tab disappears after a lost response; the active cart can recover it.
      const abandoned=await context.newPage()
      await abandoned.goto('https://pos.example.org/station.html')
      await abandoned.fill('#shift','abandoned')
      await abandoned.check('#openShift')
      await abandoned.fill('#opening','12.34')
      abort=true
      await abandoned.fill('#token','staff')
      await abandoned.click('#connect')
      await abandoned.waitForFunction(()=>document.querySelector('#notice').textContent.includes('unconfirmed'))
      await abandoned.close()
      await other.getByRole('button',{name:'Recover practice opening'}).click()
      assert.equal(await other.locator('#shift').inputValue(),'abandoned')
      await other.fill('#token','staff')
      await other.click('#connect')
      await other.waitForSelector('#workspace')
      assert.deepEqual(attempts.at(-1),{shiftId:'abandoned',openingSen:1234})
      assert.equal(await other.locator('#shiftLabel').textContent(),'SHIFT · existing')
      assert.match(await other.locator('#lines').textContent(),/1 × Rice/)
      await other.click('#quote')
      await other.waitForFunction(()=>document.querySelector('#quote').textContent.includes('Retry'))
      assert.equal(quotes.at(-1).shiftId,'existing')
      assert.deepEqual(quotes.at(-1).items,[{productId:'rice',quantity:1,modifiers:[]}])
      // A separate pending ticket must survive opening recovery, then use its own shift.
      for(const pending of [false,true]){
        await other.evaluate(({expected,pending})=>{
          sessionStorage.setItem('taukei.quote.demo','saved-ticket')
          if(pending){
            sessionStorage.setItem('taukei.quote.demo.pending','saved-ticket')
            sessionStorage.setItem('taukei.quote.demo.pending.amounts','["saved-ticket",500,1000]')
          }
          localStorage.setItem('taukei.opening.demo',JSON.stringify(expected))
        },{expected,pending})
        await other.reload()
        status=409
        await other.fill('#token','staff')
        await other.click('#connect')
        await other.waitForSelector('#connect:enabled')
        assert.equal(await other.isVisible('#workspace'),false)
        assert.equal(await other.evaluate(()=>localStorage.getItem('taukei.opening.demo')),JSON.stringify(expected))
        assert.equal(await other.evaluate(()=>sessionStorage.getItem('taukei.quote.demo')),'saved-ticket')
        if(pending){
          assert.equal(await other.evaluate(()=>sessionStorage.getItem('taukei.quote.demo.pending')),'saved-ticket')
          assert.equal(await other.evaluate(()=>sessionStorage.getItem('taukei.quote.demo.pending.amounts')),'["saved-ticket",500,1000]')
        }
        status=200
        await other.fill('#token','staff')
        await other.click('#connect')
        await other.waitForFunction(()=>document.querySelector('#notice').textContent.includes('original shift'))
        assert.equal(await other.isVisible('#workspace'),false)
        assert.equal(await other.evaluate(()=>sessionStorage.getItem('taukei.quote.demo')),'saved-ticket')
        assert.equal(await other.evaluate(()=>localStorage.getItem('taukei.opening.demo')),null)
        await other.fill('#shift','original')
        await other.fill('#token','staff')
        await other.click('#connect')
        await other.waitForSelector(pending?'#confirmation':'#resume')
        assert.equal(await other.locator('#shiftLabel').textContent(),'SHIFT · original')
        await other.evaluate(()=>{sessionStorage.clear()})
      }
      await other.close()
      await page.click('#lock')
      assert.equal(await page.isChecked('#openShift'),false)
      await page.fill('#shift','rejected')
      await page.check('#openShift')
      await page.fill('#opening','1')
      // First explicit, complete refusals of the POST do not strand a fresh intent.
      for(const refusal of [400,403,409]){
        status=refusal
        const before=attempts.length
        await submit()
        assert.equal(attempts.length,before+1)
        assert.deepEqual(attempts.at(-1),{shiftId:'rejected',openingSen:100})
        assert.equal(await page.evaluate(()=>localStorage.getItem('taukei.opening.demo')),null)
        assert.equal(await page.locator('#opening').isDisabled(),false)
        assert.equal(await page.locator('#shift').isDisabled(),false)
        assert.equal(await page.isVisible('#workspace'),false)
        assert.match(await page.textContent('#notice'),/Practice opening (rejected|refused)/)
      }
      // A 409 can release only the exact raw record written by this first attempt.
      for(const changed of [JSON.stringify({shiftId:'rejected',openingSen:100,extra:true}),'invalid']){
        beforeOpenResponse=()=>page.evaluate(value=>localStorage.setItem('taukei.opening.demo',value),changed)
        await page.fill('#shift','rejected')
        await page.fill('#opening','1')
        await page.fill('#token','staff')
        await page.click('#connect')
        await page.waitForFunction(()=>document.querySelector('#notice').textContent.includes('unconfirmed')||document.querySelector('#notice').textContent.includes('unavailable'))
        assert.equal(await page.evaluate(()=>localStorage.getItem('taukei.opening.demo')),changed)
        assert.equal(await page.isVisible('#workspace'),false)
        // Dispose the deliberately corrupted synthetic fixture before the next test.
        await page.evaluate(()=>localStorage.removeItem('taukei.opening.demo'))
        await page.reload()
        await page.check('#openShift')
      }
      status=200
      await page.uncheck('#openShift')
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
    const unsupported=await context.newPage()
    await unsupported.addInitScript(()=>Object.defineProperty(navigator,'locks',{value:undefined}))
    await unsupported.goto('https://pos.example.org/station.html')
    await unsupported.fill('#shift','morning')
    await unsupported.fill('#token','staff')
    await unsupported.click('#connect')
    assert.match(await unsupported.locator('#notice').textContent(),/coordination unavailable/i)
    assert.equal(await unsupported.isVisible('#workspace'),false)
    await unsupported.close()
    if(lab){
      await page.evaluate(()=>localStorage.setItem('taukei.opening.demo','invalid'))
      await page.reload()
      assert.equal(await page.locator('#connect').isDisabled(),true)
      assert.equal(await page.isVisible('#workspace'),false)
    }
    await context.close()
  }
  console.log('Station practice opening, retry and reconnect passed')
}finally{await browser.close()}
