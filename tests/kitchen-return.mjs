import assert from 'node:assert/strict'
import {get} from 'node:https'
import {readFileSync,writeFileSync} from 'node:fs'
import {token} from '../scripts/token.mjs'
import {assertWithinBudget} from './recovery-budget.mjs'
const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const [file,count,version]=process.argv.slice(2)
const load=name=>readFileSync(KEY_DIR+'/'+name)
const timer=setTimeout(()=>{throw Error('ALERT kitchen snapshot/stream timeout')},15000)
function open(path){
  return new Promise((resolve,reject)=>{
    get('https://127.0.0.1:'+API_PORT+'/api/v1/kitchen/'+path,{
      agent:false,ca:load('ca.crt'),key:load('other.key'),cert:load('other.crt'),
      headers:{Authorization:'Bearer '+token(JWT_KEY,SITE,'staff-kitchen-a',Number(version))}
    },resolve).on('error',reject)
  })
}
const stream=await open('stream')
assert.equal(stream.statusCode,200)
const cut=process.argv[5]==='cut'
let timed=false,timedCut=false
const events=new Map()
let pending='',ready=false,heartbeat=false
stream.setEncoding('utf8')
for await(const chunk of stream){
  const frames=(pending+chunk).split('\n\n')
  pending=frames.pop()
  for(const frame of frames){
    if(frame.startsWith(':'))continue
    const fields=Object.fromEntries(frame.split('\n').map(line=>line.split(/: (.*)/s)))
    const data=JSON.parse(fields.data)
    if(fields.event==='ready'||fields.event==='heartbeat'){
      assert.deepEqual(data,{installationId:SITE,outletId:'outlet-synthetic'})
      if(fields.event==='ready'){
        ready=true

        if(!timed&&process.env.DRILL_STARTED){assertWithinBudget(process.env.DRILL_STARTED,SITE+' kitchen-return SSE ready');timed=true}
      }else { assert.ok(ready); heartbeat=true }
    }else{
      assert.ok(ready&&cut)
      assert.equal(fields.event,'order.updated')
      assert.equal(fields.id,data.eventId)
      assert.ok(!events.has(data.orderId))
      events.set(data.orderId,data)
    }
  }
  if(cut&&ready&&heartbeat&&!timedCut){writeFileSync(file+'.ready','ok',{flag:'wx'});timedCut=true}
  if(ready&&heartbeat&&(!cut||events.size===Number(count)))break
}
assert.ok(ready&&heartbeat)
if(process.argv[5]==='compat'){
  stream.destroy()
  clearTimeout(timer)
  console.log(SITE,'scoped heartbeat compatibility passed before checkout')
  process.exit(0)
}
const response=await open('tickets')
console.log("snapshot",response.statusCode)
assert.equal(response.statusCode,200)
let text=''
for await(const data of response)text+=data
const snapshot=JSON.parse(text)
assert.equal(snapshot.installationId,SITE)
assert.equal(snapshot.outletId,'outlet-synthetic')
const tickets=new Map(snapshot.tickets.map(t=>[t.orderId,t]))
assert.equal(tickets.size,Number(count))
if(cut){
  assert.deepEqual(events,tickets)
  writeFileSync(file+'.cut',JSON.stringify(snapshot.tickets),{flag:'wx'})
}
for(const ticket of JSON.parse(readFileSync(file+'.cut')))assert.deepEqual(tickets.get(ticket.orderId),ticket)
assert.equal(snapshot.tickets.length,tickets.size)
assertWithinBudget(process.env.DRILL_STARTED,SITE+' '+process.argv[5]+' verified kitchen snapshot')
clearTimeout(timer)
console.log(SITE,process.argv[5],'SSE events',events.size,'snapshot',tickets.size)
