// Separate Chrome processes, one disposable profile, synthetic API responses only.
import assert from 'node:assert/strict'
import {mkdtemp,realpath,rm} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {build,normalizePath} from 'vite'
import {chromium} from 'playwright-core'

const previous=process.env.TAUKEI_PREVIOUS_WEB
const channel=process.env.TAUKEI_BROWSER??'chrome'
assert.ok(['chrome','msedge'].includes(channel),'Choose chrome or msedge')
const currentRoot=await realpath('.')
assert(previous && await realpath(previous)!==currentRoot,'Set TAUKEI_PREVIOUS_WEB to the previous apps/web directory')
async function bundle(root) {
  const entry=await realpath(resolve(root,'src/controller.ts'))
  let hits=0
  const [result]=await build({configFile:false,plugins:[{name:'test-entry',
    transform(code,id){
      if(normalizePath(id)!==normalizePath(entry))return null
      hits++
      return code+'\nexport {CashierApiError} from "./api"'
    },
  }],logLevel:'error',build:{write:false,
    lib:{entry,name:'Till',formats:['iife']}}})
  assert.equal(hits,1,'Expected one controller transform for '+entry)
  return result.output[0].code
}
const old=await bundle(previous)
const current=await bundle('.')
const profile=await mkdtemp(join(tmpdir(),'taukei-upgrade-'))
async function run(code,mode){
  const context=await chromium.launchPersistentContext(profile,{channel,headless:true})
  try {
    await context.route('**/*',route=>route.fulfill({contentType:'text/html',body:'<html></html>'}))
    const page=await context.newPage()
    await page.goto('http://127.0.0.1:5173/')
    await page.addScriptTag({content:code})
    return await page.evaluate(async mode=>{
      if(typeof Till.CashierApiError!=='function')throw Error('Missing API error export')
      const posts=[],lookups=[]
      let simulatedFailure,returnedReceipt
      const api={
        target:location.origin,
        health:async()=>({service:'api',status:'ready',installationId:'a',brandName:'Test'}),
        verifyCashier:async()=>true,prepareIntent:async()=>"revision-1",checkIntent:async()=>"prepared",
        createSale:async(_,request)=>{posts.push(request.checkoutId);throw simulatedFailure=new Till.CashierApiError({kind:'network',message:'response lost'})},
        getCheckout:async(_,id)=>{
          lookups.push(id)
          if(mode==='missing')return null
          returnedReceipt='r'
          return {saleId:'s',receiptId:'r',orderId:'o',orderNumber:'1',businessDate:'2026-12-20',
            totalSen:1500,tenderedSen:2000,changeSen:500,status:'paid',lines:[{
              lineNumber:1,productId:'nasi-lemak-ayam',name:'Nasi Lemak Ayam',quantity:1,unitPriceSen:1500,
              modifiers:[{id:'extra-ayam',name:'Extra Ayam',priceSen:300}],lineTotalSen:1500}]}
        }
      }
      const till=new Till.CashierController({storage:localStorage,api,expectedInstallationId:'a'})
      if(mode==='send'){
        await till.connect('synthetic-token')
        await till.submitCash('20.00',()=>true)
        if(!(simulatedFailure instanceof Till.CashierApiError)||simulatedFailure.failure.kind!=='network')
          throw Error('Lost-response scenario did not exercise CashierApiError')
      }else{
        await till.init()
        if(mode==='missing')await till.retrySavedSale()
      }
      const {pending,receipt}=till.snapshot().state
      till.dispose()
      return {posts,lookups,returnedReceipt,code:till.snapshot().state.failure?.code,pending:pending?.checkoutId,receipt:receipt?.receiptId}
    },mode)
  }finally{await context.close()}
}
try{
  const sent=await run(old,'send')
  assert.ok(sent.pending)
  assert.deepEqual(sent.posts,[sent.pending])
  const recovered=await run(current,'recover')
  assert.deepEqual(recovered.posts,[])
  assert.deepEqual(recovered.lookups,[sent.pending])
  assert.equal(recovered.receipt,'r')
  assert.equal(recovered.pending,undefined)
  await rm(profile,{recursive:true,force:true})
  const second=await run(old,'send')
  assert.ok(second.pending)
  assert.deepEqual(second.posts,[second.pending])
  const held=await run(current,'missing')
  assert.equal(held.pending,second.pending)
  assert.equal(held.receipt,undefined)
  assert.deepEqual(held.posts,[])
  assert.ok(held.lookups.includes(second.pending))
  const late=await run(current,'recover')
  assert.deepEqual(late.posts,[])
  assert.deepEqual(late.lookups,[second.pending])
  assert.equal(late.returnedReceipt,'r')
  assert.equal(late.receipt,undefined)
  assert.equal(late.pending,second.pending)
  assert.equal(late.code,'RECONCILIATION_REQUIRED')
  console.log('Persistent',channel,'upgrade passed: missing checkout held, original receipt recovered, no resubmission')
}finally{await rm(profile,{recursive:true,force:true})}
