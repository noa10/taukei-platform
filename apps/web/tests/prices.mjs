import {chromium} from 'playwright-core'
import {readFileSync} from 'node:fs'
import {request} from 'node:https'
import assert from 'node:assert/strict'

const device=process.argv[3]==='inspect'?'other':'till'
const fixture=name=>readFileSync(process.argv[2]+'/'+name)
const browser=await chromium.launch({channel:'chrome',headless:true})
try {
  const page=await browser.newPage({viewport:{width:1100,height:760}})
  page.setDefaultTimeout(5000)
  let stale=false,drop=true,wrongPrice=false
  await page.route('**/*',async route=>{
    const r=route.request(), url=new URL(r.url())
    assert.equal(url.origin,'https://pos.example.org')
    if(/^\/(prices\.html|tauke-receipt-logo\.svg|assets\/[\w.-]+)$/.test(url.pathname)){
      return route.fulfill({path:new URL('../dist'+url.pathname,import.meta.url).pathname})
    }
    if(!['/api/v1/catalog/prices','/api/v1/catalog/price','/api/v1/catalog/menu','/api/v1/catalog/inspection'].includes(url.pathname))return route.abort()
    // The test adapter supplies the disposable TLS credentials and loopback routing.
    const result=await new Promise((resolve,reject)=>{
      request({host:'127.0.0.1',port:14351,servername:url.hostname,path:url.pathname,
        method:r.method(),ca:fixture('ca.crt'),cert:fixture(device+'.crt'),key:fixture(device+'.key'),
        headers:{host:url.hostname,authorization:r.headers().authorization,'content-type':'application/json'}
      },res=>{
        let body=''
        res.on('data',chunk=>body+=chunk)
        res.on('end',()=>resolve({status:res.statusCode,body,contentType:'application/json'}))
      }).on('error',reject).end(r.postData())
    })
    const expected=stale?409:200
    if(result.status!==expected){
      const message=`Expected HTTP ${expected}, received ${result.status}`
      await route.fulfill({status:500,contentType:'application/json',body:JSON.stringify({message})})
      throw Error(message)
    }
    if(url.pathname.endsWith('/menu')&&r.postDataJSON().name==='Tea'){
      wrongPrice=true
      return route.abort()
    }
    if(wrongPrice&&url.pathname.endsWith('/prices')){
      wrongPrice=false
      const data=JSON.parse(result.body)
      data.inventory.find(item=>item.name==='Tea').priceSen++
      result.body=JSON.stringify(data)
    }
    if(url.pathname.endsWith('/inspection')&&drop){
      drop=false
      return route.abort()
    }
    await route.fulfill(result)
  })
  await page.goto('https://pos.example.org/prices.html')
  if(process.argv[3]==='inspect'){
    await page.setViewportSize({width:390,height:844})
    await page.click('#paper summary')
    await page.setInputFiles('#record',process.argv[2]+'/receipt.json')
    await page.getByText(/Receipt REF/).waitFor()
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
    await page.fill('#reviewer',fixture('h').toString().trim().split(' ').at(-1))
    await page.selectOption('#observed','complete')
    await page.route('**/catalog/inspection',route=>route.fulfill({status:421}),{times:1})
    await page.click('#inspection button')
    await page.getByText(/Inspection denied/).waitFor()
    assert.equal(await page.inputValue('#reviewer'),'')
    await page.click('#paper summary')
    await page.setInputFiles('#record',process.argv[2]+'/receipt.json')
    await page.getByText(/Receipt REF/).waitFor()
    await page.fill('#reviewer',fixture('h').toString().trim().split(' ').at(-1))
    await page.selectOption('#observed','complete')
    await page.click('#inspection button')
    await page.getByText(/Unconfirmed/).waitFor()
    await page.click('#inspection button')
    await page.getByText(/Recorded complete/).waitFor()
    assert(await page.isDisabled('#inspection button'))
    await page.setInputFiles('#record',process.argv[2]+'/kitchen.json')
    await page.getByText(/Kitchen order/).waitFor()
    await page.fill('#reviewer',fixture('h').toString().trim().split(' ').at(-1))
    await page.selectOption('#observed','partial')
    await page.click('#inspection button')
    await page.getByText(/Recorded partial/).waitFor()
    await page.click('#lock')
    assert.equal(await page.textContent('#match'),'')
    assert.equal(await page.inputValue('#record'),'')
    console.log('Owner inspection recovered lost reply, recorded partial kitchen paper and cleared on lock')
  }else{
  await page.fill('#token',fixture('h').toString().trim().split(' ').at(-1))
  await page.click('#login button')
  await page.getByText('Current · RM6.00').waitFor()
  for(const width of [1100,390]){
    await page.setViewportSize({width,height:844})
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
    if(process.env.PRICE_PREVIEW)await page.screenshot({path:process.env.PRICE_PREVIEW+width+'.png',fullPage:true})
  }
  async function save(name,value){
    await page.getByLabel('Price for '+name,{exact:true}).fill(value)
    await page.getByRole('button',{name:'Save RM'+value+' for '+name,exact:true}).press('Enter')
    await page.getByText((name==='Rice'?'Current':'Add-on')+' · RM'+value).waitFor()
  }
  await save('Rice','6.50')
  await save('Rice','6.00')
  await save('Rice + Egg','2.00')
  await save('Rice + Egg','1.50')
  await page.click('#add summary')
  await page.fill('#name','Tea')
  await page.fill('#category','Drinks')
  await page.fill('#amount','3.50')
  let original
  await page.route('**/catalog/menu',route=>{
    original=route.request().postDataJSON()
    return route.abort()
  },{times:1})
  await page.click('#newProduct button')
  await page.getByText(/Save unconfirmed/).waitFor()
  await page.reload()
  await page.fill('#token',fixture('h').toString().trim().split(' ').at(-1))
  await page.click('#login button')
  await page.getByText(/Product unconfirmed/).waitFor()
  assert.equal(await page.inputValue('#name'),'Tea')
  for(const [field,value] of [['name','Coffee'],['category','Cold'],['amount','4.50']]){
    const previous=await page.inputValue('#'+field)
    await page.fill('#'+field,value)
    await page.click('#newProduct button')
    await page.getByText(/Restore the original details/).waitFor()
    await page.fill('#'+field,previous)
  }
  const retry=page.waitForRequest('**/catalog/menu')
  await page.click('#newProduct button')
  assert.deepEqual((await retry).postDataJSON(),original)
  await page.getByText(/Save unconfirmed/).waitFor()
  await page.reload()
  await page.fill('#token',fixture('h').toString().trim().split(' ').at(-1))
  await page.click('#login button')
  await page.getByText(/Product details conflict/).waitFor()
  assert.deepEqual(await page.evaluate(()=>JSON.parse(sessionStorage.getItem('taukei.pendingProduct.central'))),original)
  await page.fill('#token',fixture('h').toString().trim().split(' ').at(-1))
  await page.click('#login button')
  await page.getByText('Product already saved · Tea').waitFor()
  assert.equal(await page.evaluate(()=>sessionStorage.getItem('taukei.pendingProduct.central')),null)
  const tea=page.locator('#inventory article').filter({hasText:'Tea'})
  await tea.getByText('Unavailable',{exact:true}).waitFor()
  await tea.getByRole('button',{name:'Make available'}).click()
  await page.getByText('Current · RM3.50').waitFor()
  await page.getByLabel('Category for Tea').fill('Hot drinks')
  await tea.getByText('Save category').click()
  await page.waitForFunction(()=>!document.querySelector('#editor').inert)
  assert.equal(await page.getByLabel('Category for Tea').inputValue(),'Hot drinks')
  await tea.getByText('Mark unavailable').click()
  await tea.getByText('Unavailable',{exact:true}).waitFor()
  assert.equal(await page.getByText('Current · RM3.50').count(),0)
  stale=true
  await page.evaluate(async token=>{
    const res=await fetch('/api/v1/catalog/price',{method:'POST',
      headers:{Authorization:token,'Content-Type':'application/json'},
      body:JSON.stringify({productId:'rice',modifierId:null,expectedSen:500,priceSen:800})})
    if(res.status!==409)throw Error('Stale update accepted')
  },fixture('h').toString().trim().slice('Authorization: '.length))
  await page.click('#lock')
  assert.equal(await page.inputValue('#token'),'')
  assert.equal(await page.textContent('#products'),'')
  console.log('Owner prices verified on desktop and mobile width')
  }
} finally {await browser.close()}
