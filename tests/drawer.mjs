import {request} from 'node:https'
import {readFileSync as read} from 'node:fs'
import {randomUUID} from 'node:crypto'
import assert from 'node:assert/strict'
import {token} from '../scripts/token.mjs'
const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const load=file=>read(KEY_DIR+'/'+file)
async function drawer(data,code=data?201:200,cashier=false){
  const auth=cashier?token(JWT_KEY,SITE,undefined,6):token(JWT_KEY,SITE,'staff-manager-a',2)
  const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/cash/drawer/shift-synthetic-001',{
    ca:load('ca.crt'),key:load('other.key'),cert:load('other.crt'),agent:false,
    method:data?'POST':'GET',headers:{Authorization:'Bearer '+auth,'Content-Type':'application/json'}})
  const response=new Promise((resolve,reject)=>req.on('response',resolve).on('error',reject))
  req.end(JSON.stringify(data))
  const res=await response
  let text=''
  for await(const chunk of res)text+=chunk
  const body=JSON.parse(text)
  assert.equal(res.statusCode,code,body.code)
  return body
}
let observed=(await drawer()).observed
const event=(kind,amountSen)=>({observed,kind,amountSen,eventId:randomUUID(),installationId:SITE,reason:'Synthetic count rehearsal'})
await drawer(undefined,403,true)
assert.equal((await drawer()).expectedSen,23000)
const move=event('movement',-500)
const [one,two]=await Promise.all([drawer(move),drawer(move)])
assert.deepEqual(one,two)
assert.equal(one.expectedSen,22500)
await drawer({...move,amountSen:-501},409)
await drawer(event('count',22500),409)
observed=(await drawer()).observed
const count=event('count',SITE==='a'?22500:22499)
const closed=await drawer(count)
assert.equal(closed.state,SITE==='a'?'balanced':'hold')
assert.equal(closed.varianceSen,SITE==='a'?0:-1)
assert.deepEqual(await drawer(count),closed)
assert.deepEqual(await drawer(),closed)
await drawer(event('movement',1),409)
await drawer(event('count',22500),409)
console.log(SITE,'drawer passed',closed.state)
