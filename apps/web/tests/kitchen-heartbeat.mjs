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
    window.fetch=async()=>Response.json({...scope,tickets:[]})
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
  await page.evaluate(()=>source.send('heartbeat',{installationId:'b',outletId:'test'}))
  assert.deepEqual(await state(),[true,false])
  console.log('Kitchen visibility and scoped heartbeat passed')
} finally { await browser.close() }
