import assert from 'node:assert/strict'
import {request} from 'node:https'
import {readFileSync as read,writeFileSync as write} from 'node:fs'
import {randomUUID} from 'node:crypto'
import {token} from '../scripts/token.mjs'

const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const [device,version,expected]=process.argv.slice(2)
const mode=process.argv[5]
const load=name=>read(KEY_DIR+'/'+name)
const freshKey=randomUUID()
const freshBody=JSON.stringify({checkoutId:randomUUID(),shiftId:'shift-synthetic-001',
  items:[{productId:'nasi-lemak-ayam',quantity:1,modifierIds:['extra-ayam']}],
  payment:{method:'cash',tenderedSen:2000}})
const save=(file,value)=>write(file,JSON.stringify(value),{flag:'wx',mode:0o600})
let key=freshKey
let body=freshBody

async function call(path,code,keyOverride){
  const previous=key
  if(keyOverride!==undefined)key=keyOverride
  try {
    const lookup=path==='health/ready'||path==='auth/identity'||path.startsWith('checkouts/')||path.startsWith('cash/intents/')
    const method=lookup?'GET':'POST'
    const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/'+path,{
      method,agent:false,ca:load('ca.crt'),key:load(device+'.key'),cert:load(device+'.crt'),
      headers:{Authorization:'Bearer '+token(JWT_KEY,SITE,undefined,Number(version)),
        'Content-Type':'application/json','Idempotency-Key':key}})
    return await new Promise((resolve,reject)=>{
      const deadline=setTimeout(()=>req.destroy(new Error('ALERT rotation request timeout')),5000)
      req.once('close',()=>clearTimeout(deadline))
      req.on('error',reject)
      req.on('response',async res=>{
        try {
          let text=''
          for await(const chunk of res)text+=chunk
          assert.equal(res.statusCode,code)
          if(path==='sales'&&code===201)assert.equal(JSON.parse(text).totalSen,1500)
          if(path==='auth/identity'&&code===200)assert.deepEqual(JSON.parse(text),{
            installationId:SITE,staffId:'staff-cashier-a',role:'cashier',
            merchantId:'merchant-synthetic',outletId:'outlet-synthetic'})
          resolve(code < 300 && text ? JSON.parse(text) : null)
        }catch(e){reject(e)}
      })
      req.end(method==='GET'?undefined:body)
    })
  } finally { key=previous }
}

// Commits the sale, then drops the client connection as soon as the 201 headers arrive.
function dropResponse(path,code){
  return new Promise((resolve,reject)=>{
    let settled=false
    const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/'+path,{
      method:'POST',agent:false,ca:load('ca.crt'),key:load(device+'.key'),cert:load(device+'.crt'),
      headers:{Authorization:'Bearer '+token(JWT_KEY,SITE,undefined,Number(version)),
        'Content-Type':'application/json','Idempotency-Key':key}})
    const deadline=setTimeout(()=>req.destroy(new Error('ALERT rotation request timeout')),5000)
    req.on('error',e=>{
      clearTimeout(deadline)
      if(!settled){settled=true;reject(e)}
    })
    req.on('response',res=>{
      clearTimeout(deadline)
      const ok=res.statusCode===code
      res.destroy()
      req.destroy()
      if(!settled){settled=true;ok?resolve(null):reject(new Error('ALERT dropped sale returned '+res.statusCode))}
    })
    req.end(body)
  })
}

if(mode==='lookup'){
  for(const file of process.argv.slice(6)){
    const saved=JSON.parse(read(file,'utf8'))
    assert.deepEqual(await call('checkouts/'+saved.checkoutId,200),saved.result)
  }
}else if(mode==='ready'){await call('health/ready',Number(expected))}
else if(mode==='identity'){await call('auth/identity',Number(process.argv[4]))}
else if(mode==='prepare'){
  const result=await call('cash/intents',Number(expected))
  assert.equal(result.state,'prepared')
  save(process.argv[6],{checkoutId:JSON.parse(body).checkoutId,key,body,result})
}else if(mode==='inspect'){
  const saved=JSON.parse(read(process.argv[6],'utf8'))
  const result=await call('cash/intents/'+saved.checkoutId,200,saved.key)
  assert.equal(result.state,'prepared')
  assert.deepEqual(result,saved.result)
}else if(mode==='drop'){
  const prepared=await call('cash/intents',Number(expected))
  assert.equal(prepared.state,'prepared')
  const checkoutId=JSON.parse(body).checkoutId
  save(process.argv[6],{checkoutId,key,body})
  await dropResponse('sales',201)
}else if(mode==='recover-only'){
  const {checkoutId}=JSON.parse(read(process.argv[6],'utf8'))
  const result=await call('checkouts/'+checkoutId,200)
  assert.equal(result.status,'paid')
  assert.deepEqual([result.totalSen,result.tenderedSen,result.changeSen],[1500,2000,500])
  save(process.argv[7],{checkoutId,result})
}else if(mode==='commit'){
  const saved=JSON.parse(read(process.argv[6],'utf8'))
  key=saved.key
  body=saved.body
  const result=await call('sales',201)
  save(process.argv[7],{checkoutId:saved.checkoutId,result})
}else if(mode==='replay'){
  const saved=JSON.parse(read(process.argv[6],'utf8'))
  const recovered=await call('checkouts/'+saved.checkoutId,200)
  key=saved.key
  body=saved.body
  const replayed=await call('sales',Number(expected))
  assert.deepEqual(replayed,recovered)
  const altered=JSON.parse(saved.body)
  altered.payment.tenderedSen++
  body=JSON.stringify(altered)
  await call('sales',409)
  save(process.argv[7],{checkoutId:saved.checkoutId,result:recovered})
}else{
  await call('cash/intents',Number(expected))
  const result=await call('sales',Number(expected))
  if(mode==='save')save(process.argv[6],{checkoutId:JSON.parse(body).checkoutId,result})
}
console.log(SITE,device,version,expected)
