import assert from 'node:assert/strict'
import {request} from 'node:https'
import {readFileSync as read} from 'node:fs'
import {randomUUID} from 'node:crypto'
import {token} from '../scripts/token.mjs'

const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const [device,version,expected]=process.argv.slice(2)
const load=name=>read(KEY_DIR+'/'+name)
const key=randomUUID()
const body=JSON.stringify({checkoutId:randomUUID(),shiftId:'shift-synthetic-001',
  items:[{productId:'nasi-lemak-ayam',quantity:1,modifierIds:['extra-ayam']}],
  payment:{method:'cash',tenderedSen:2000}})
async function call(path,code){
  const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/'+path,{
    method:path==='auth/identity'?'GET':'POST',agent:false,ca:load('ca.crt'),key:load(device+'.key'),cert:load(device+'.crt'),
    headers:{Authorization:'Bearer '+token(JWT_KEY,SITE,undefined,Number(version)),
      'Content-Type':'application/json','Idempotency-Key':key}})
  return new Promise((resolve,reject)=>{
    req.on('error',reject)
    req.on('response',async res=>{
      try {
        let text=''
        for await(const chunk of res)text+=chunk
        assert.equal(res.statusCode,code)
        if(path==='sales'&&code===201)assert.equal(JSON.parse(text).totalSen,1500)
        if(path==='auth/identity')assert.deepEqual(JSON.parse(text),{
          installationId:SITE,staffId:'staff-cashier-a',role:'cashier',
          merchantId:'merchant-synthetic',outletId:'outlet-synthetic'})
        resolve()
      }catch(e){reject(e)}
    })
    req.end(path==='auth/identity'?undefined:body)
  })
}
if(process.argv[5]==='identity'){await call('auth/identity',200)}else{
await call('cash/intents',Number(expected))
await call('sales',Number(expected))
}
console.log(SITE,device,version,expected)
