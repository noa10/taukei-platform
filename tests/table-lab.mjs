import {request} from 'node:https'
import {readFileSync as read} from 'node:fs'
import {randomUUID} from 'node:crypto'
import assert from 'node:assert/strict'
import {token} from '../scripts/token.mjs'
const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const load=file=>read(KEY_DIR+'/'+file)
let session
async function call(role,action,data={},status=201){
  const guest=role==='guest'
  const headers=guest?{'X-Table-Session':session}:{Authorization:'Bearer '+token(JWT_KEY,SITE,'staff-'+role+'-a',role==='cashier'?6:2)}
  const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/table-lab/'+(guest?'guest':'staff'),{
    ca:load('ca.crt'),key:load('other.key'),cert:load('other.crt'),agent:false,
    method:'POST',headers:{...headers,'Content-Type':'application/json'}})
  const response=new Promise((resolve,reject)=>req.on('response',resolve).on('error',reject))
  req.end(JSON.stringify({...data,action}))
  const res=await response
  let text=''
  for await(const chunk of res)text+=chunk
  const body=JSON.parse(text)
  if(status===null)return res.statusCode
  assert.equal(res.statusCode,status,role+' '+action+' '+res.statusCode+' '+body.code)
  return body
}
await call('cashier','view',{},403)
const menu=await call('manager','view')
await call('manager','save',{...menu.menu[0],revision:1})
session=(await call('manager','assign',{table:5,previous:null})).token
await call('guest','bills',{},403)
await call('guest','quote',{revision:1},409)
const orders=[[4,'nasi',[0],6000],[3,'teh',[],1500],[1,'cendol',[],1000]]
for(const [quantity,id,options,total] of orders){
  const earlier=(await call('cashier','bills')).bills[0]
  const d={revision:2,lines:[{id,quantity,options}],total,key:randomUUID()}
  const result=await call('guest','submit',d)
  if(earlier)await call('cashier','settle',{...earlier,key:randomUUID()},409)
  assert.deepEqual(await call('guest' ,'submit',d),result)
  await call('guest','submit',{...d,total:0},409)
}
assert.equal((await call('kitchen','kitchen')).tickets.length,3)
await call('kitchen','advance',{number:1,stage:'Received'})
await call('manager','assign',{generation:1,previous:session,table:5})
await call('guest','view',{},403)
const [bill]=(await call('cashier','bills')).bills
assert.equal(bill.total,8500)
assert.deepEqual(bill.amounts,[6000,1500,1000])
const sale={...bill,key:randomUUID()}
await call('cashier','settle',{...sale,amounts:[1500,6000,1000]},409)
await call('cashier','settle',{...sale,numbers:[1]},409)
// Drop the winning response after the server processes it. Recover from
// the original key and require the other key to conflict.
const attempts=[sale,{...sale,key:randomUUID()}]
const statuses=await Promise.all(attempts.map(d=>call('cashier','settle',d,null)))
assert.deepEqual([...statuses].sort(),[201,409])
const winner=attempts[statuses.indexOf(201)]
const a=await call('cashier','settle',winner)
assert.equal(a.allocations.length,3)
assert.deepEqual(a.allocations.map(l=>l.amount),[6000,1500,1000])
assert.equal(new Set(a.allocations.map(l=>l.receipt)).size,3)
assert.deepEqual(await call('cashier','settle',winner),a)
await call('cashier','settle',{...sale,key:randomUUID()},409)
assert.equal((await call('cashier','bills')).bills.length,0)
console.log(SITE,'Table 5 duplicate, rotation, grouped settlement and receipts passed')
