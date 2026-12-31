import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {build} from 'vite'
import {chromium} from 'playwright-core'

const [bundle] = await build({configFile:false,logLevel:'error',
  define:{'import.meta.env.VITE_TAUKEI_INSTALLATION_ID':'"a"'},
  build:{write:false,lib:{entry:'src/kitchen.ts',name:'Kitchen',formats:['iife']}}})
const browser = await chromium.launch({channel:'chrome',headless:true})
try {
  const page=await browser.newPage()
  const url='http://127.0.0.1:4173/kitchen.html'
  const body=readFileSync('kitchen.html','utf8').replace(/<script.*<\/script>/,'')
  await page.route('**/*',route=>route.request().url()===url
    ? route.fulfill({contentType:'text/html',body}) : route.abort())
  await page.goto(url)
  await page.evaluate(()=>{
    const scope={installationId:'a',outletId:'test',csrfToken:'test',staffId:'test'}
    const id=n=>`00000000-0000-4000-8000-00000000000${n}`
    window.now=Date.parse('2027-01-01T00:05:00Z')
    window.elapsed=0
    Date.now=()=>window.now
    performance.now=()=>window.elapsed
    const ticket={schemaVersion:1,type:'order.updated',orderId:id(1),eventId:id(2),orderNumber:'42',
      revision:1,stage:'queued',createdAt:'2026-01-01T00:00:00Z',
      items:[{name:'Tea',quantity:2,modifiers:['Less sugar']},{name:'Rice',quantity:1,modifiers:[]}]}
    window.posts=[]
    window.fetch=async(path,options)=>{
      if(options.method==='POST') posts.push([path,JSON.parse(options.body),options.headers['X-CSRF-Token']])
      return Response.json({...scope,serverTime:'2026-01-01T00:05:00Z',tickets:[ticket]})
    }
    window.update=(revision,other=false)=>{
      const data={...ticket,eventId:id(other?5:revision+1),revision,stage:['queued','preparing','ready'][revision-1]}
      if(other) Object.assign(data,{orderId:id(6),orderNumber:'43'})
      source.dispatchEvent(new MessageEvent('order.updated',{data:JSON.stringify(data),lastEventId:data.eventId}))
    }
    window.EventSource=class extends EventTarget {
      constructor(){ super(); window.source=this }
      close(){}
      send(name,data=scope){ this.dispatchEvent(new MessageEvent(name,{data:JSON.stringify(data)})) }
    }
  })
  await page.addScriptTag({content:bundle.output.find(o=>o.type==='chunk').code})
  await page.waitForFunction(()=>window.source)
  await page.evaluate(async()=>{
    source.send('ready')
    await new Promise(resolve=>setTimeout(resolve,50))
  })
  const state=()=>page.evaluate(()=>[document.querySelector('#workspace').hidden,
    document.querySelector('#connection').hasAttribute('data-live')])
  assert.deepEqual(await state(),[true,false])
  await page.evaluate(()=>source.send('heartbeat'))
  assert.deepEqual(await state(),[false,true])
  const order=page.getByRole('article',{name:'Order 42',exact:true})
  assert.equal(await order.count(),1)
  assert.match(await order.innerText(),/5 min since order/)
  assert.match(await order.innerText(),/3 items/)
  assert.match(await order.innerText(),/Less sugar/)
  await order.getByRole('button',{name:'Start preparing order 42'}).click()
  await page.evaluate(()=>update(1,true))
  assert.equal(await order.getByRole('button').isDisabled(),true)
  await page.evaluate(()=>{update(2); window.now+=86400000; window.elapsed+=60000; source.send('heartbeat')})
  assert.match(await order.innerText(),/6 min since order/)
  await order.getByRole('button',{name:'Mark ready order 42'}).click()
  const path='/api/v1/kitchen/tickets/00000000-0000-4000-8000-000000000001/advance'
  assert.deepEqual(await page.evaluate(()=>posts),[[path,{revision:1},'test'],[path,{revision:2},'test']])
  await page.evaluate(()=>update(3))
  assert.equal(await order.getByRole('button').count(),0)
  assert.match(await order.innerText(),/Ready for pickup/)
  await page.evaluate(()=>source.send('heartbeat',{installationId:'b',outletId:'test'}))
  assert.equal(await page.locator('article').count(),0)
  assert.deepEqual(await state(),[true,false])
  console.log('Kitchen visibility and scoped heartbeat passed')
} finally { await browser.close() }
