import {request} from 'node:https'
import {readFileSync as read,writeFileSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
import assert from 'node:assert/strict'
import {token} from '../scripts/token.mjs'
const {SITE,API_PORT,JWT_KEY,KEY_DIR}=process.env
const load=file=>read(KEY_DIR+'/'+file)
async function drawer(data,code=data?201:200,cashier=false,csv=false,endpoint='cash/drawer/shift-synthetic-001'){
  const auth=cashier==='owner'?token(JWT_KEY,SITE,'staff-witness-a',1):cashier?token(JWT_KEY,SITE,undefined,6):token(JWT_KEY,SITE,'staff-manager-a',2)
  const req=request('https://127.0.0.1:'+API_PORT+'/api/v1/'+endpoint+(csv?'/report.csv':''),{
    ca:load('ca.crt'),key:load('other.key'),cert:load('other.crt'),agent:false,
    method:data?'POST':'GET',headers:{Authorization:'Bearer '+auth,'Content-Type':'application/json'}})
  const response=new Promise((resolve,reject)=>req.on('response',resolve).on('error',reject))
  req.end(JSON.stringify(data))
  const res=await response
  let text=''
  for await(const chunk of res)text+=chunk
  if(csv && code===200){
    assert.equal(res.statusCode,200)
    assert.match(res.headers['content-type'],/^text\/csv/)
    return text
  }
  const body=JSON.parse(text)
  assert.equal(res.statusCode,code,body.code)
  return body
}
if(process.env.REPORT_DAY){
  const day=process.env.REPORT_DAY
  assert.match(day,/^\d{4}-\d{2}-\d{2}$/)
  const endpoint='reports/sales?businessDate='+day+'&include=transactions'
  await drawer(undefined,403,true,false,endpoint)
  const history=await drawer(undefined,200,false,false,endpoint)
  assert.ok(history.saleCount>0)
  assert.equal(history.transactions.length,history.saleCount)
  assert.equal(new Set(history.transactions.map(row=>row.receiptId)).size,history.saleCount)
  assert.equal(history.transactions.reduce((sum,row)=>sum+row.totalSen,0),history.totalSen)
  console.log('Manager history reconciled; cashier denied',SITE,history.saleCount,history.totalSen)
}
if(process.env.DRAWER_CHECK==='observe'){
  const held=await drawer(undefined,200,'owner')
  assert.ok(held.observed)
  console.log(held.observed)
  process.exit(0)
}
if(process.env.DRAWER_CHECK==='unavailable'){
  assert.ok(process.env.OBSERVED && process.env.PROPOSAL_ID)
  await drawer({kind:'retire',installationId:SITE,eventId:process.env.PROPOSAL_ID,
    observed:process.env.OBSERVED,amountSen:-1,reason:'Replace revoked manager proposal'},503,'owner')
  console.log('Retirement refused 503')
  process.exit(0)
}
if(process.env.DRAWER_CHECK==='retire'){
  const held=await drawer(undefined,200,'owner')
  if(process.env.OBSERVED)assert.equal(held.observed,process.env.OBSERVED)
  const request={kind:'retire',installationId:SITE,eventId:process.env.PROPOSAL_ID,
    observed:held.observed,amountSen:-1,reason:'Replace revoked manager proposal'}
  if(process.env.FORCE_CONFLICT==='yes'){
    await drawer(request,409,'owner')
    console.log('Injected archive conflict 409')
    process.exit(0)
  }
  const [first,retry]=await Promise.all([drawer(request,201,'owner'),drawer(request,201,'owner')])
  assert.equal(first.retiredProposalId,request.eventId)
  assert.deepEqual(first,retry)
  await drawer({...request,reason:'Different retirement reason'},409,'owner')
  console.log('Retirement HTTP 201/201 identical, changed reason 409')
  process.exit(0)
}
if(process.env.DRAWER_CHECK){
  const open=await drawer()
  assert.equal(open.state,'open')
  const probe={observed:open.observed,kind:'count',amountSen:open.expectedSen,eventId:randomUUID(),
    installationId:SITE,reason:'Synthetic drawer recovery check'}
  if(process.env.DRAWER_CHECK==='blocked'){
    const refused=await drawer(probe,409)
    assert.equal(refused.code,'DRAWER_CONFLICT')
    const still=await drawer()
    assert.equal(still.state,'open')
    console.log(SITE,'unpaid checkout blocked the drawer count')
  }else{
    assert.equal(process.env.DRAWER_CHECK,'count')
    const closed=await drawer(probe)
    assert.equal(closed.state,'balanced')
    assert.equal(closed.expectedSen,open.expectedSen)
    assert.equal(closed.varianceSen,0)
    console.log(SITE,'drawer balanced on the returned cluster',closed.expectedSen)
  }
  process.exit(0)
}
if(process.env.RESOLVE==='yes'){
  const closed=await drawer()
  const decision={kind:'propose',installationId:SITE,eventId:randomUUID(),observed:closed.observed,
    amountSen:closed.varianceSen,reason:'Synthetic count reviewed, accept recorded variance'}
  await drawer(decision,403,true)
  await drawer({...decision,amountSen:42},409)
  if(SITE==='a')await drawer(decision,409)
  else {
    const blocked=await drawer({action:'assign',table:4,previous:null},409,false,false,'table-lab/staff')
    assert.equal(blocked.code,'DRAWER_HOLD')
    const approval={...decision,kind:'witness'}
    await drawer({...decision,kind:'resolve'},400)
    await drawer(approval,409,'owner')
    await drawer(decision,409,'owner')
    const pending=await drawer(decision)
    assert.equal(pending.state,'hold')
    assert.equal(pending.proposal.proposer,'staff-manager-a')
    assert.equal(pending.proposal.count_id,closed.eventId)
    await drawer({...decision,kind:'retire'},409,'owner')
    await drawer({...decision,kind:'retire'},409)
    assert.deepEqual(await drawer(decision),pending)
    assert.deepEqual(await drawer(),pending)
    await drawer(approval,409)
    await drawer({...approval,observed:'0:0'},409,'owner')
    await drawer({...approval,eventId:randomUUID()},409,'owner')
    await drawer({...approval,reason:'Altered evidence'},409,'owner')
    await drawer({...approval,amountSen:1},409,'owner')
    assert.deepEqual(await drawer(),pending)
    const results=await Promise.all([drawer(approval,201,'owner'),drawer(approval,201,'owner')])
    assert.equal(results[0].resolution.manager,'staff-witness-a')
    assert.deepEqual(results[0].proposal,pending.proposal)
    assert.deepEqual(results[0],results[1])
    assert.equal(results[0].state,'resolved')
    assert.equal(results[0].varianceSen,-1)
    assert.equal(results[0].resolution.id,decision.eventId)
    await drawer({...decision,eventId:randomUUID()},409)
    await drawer({...decision,reason:'Changed reason'},409)
    assert.deepEqual(await drawer(),results[0])
    assert.match(await drawer(undefined,200,false,true),/29999,-1,resolved/)
  }
  console.log(SITE,'variance decision checks passed')
  process.exit(0)
}
let observed=(await drawer()).observed
const event=(kind,amountSen)=>({observed,kind,amountSen,eventId:randomUUID(),installationId:SITE,reason:'Synthetic count rehearsal'})
await drawer(undefined,403,true)
assert.equal((await drawer()).expectedSen,30000)
await drawer(undefined,409,false,true)
if(SITE==='b'){
const move=event('movement',-500)
const [one,two]=await Promise.all([drawer(move),drawer(move)])
assert.deepEqual(one,two)
assert.equal(one.expectedSen,29500)
await drawer({...move,amountSen:-501},409)
await drawer(event('count',30000),409)
observed=(await drawer()).observed
await drawer(event('movement',500))
observed=(await drawer()).observed
}
const count=event('count',SITE==='a'?30000:29999)
const closed=await drawer(count)
assert.equal(closed.state,SITE==='a'?'balanced':'hold')
assert.equal(closed.varianceSen,SITE==='a'?0:-1)
assert.deepEqual(await drawer(count),closed)
assert.deepEqual(await drawer(),closed)
await drawer(event('movement',1),409)
await drawer(event('count',30000),409)
console.log(SITE,'drawer passed',closed.state)
await drawer(undefined,403,true,true)
const report=await drawer(undefined,200,false,true)
assert.equal(report,
  'openingSen,webSen,counterSen,cashSalesSen,movementSen,expectedSen,countedSen,varianceSen,state\r\n'+
  '20000,8500,1500,10000,0,30000,'+(SITE==='a'?'30000,0,balanced':'29999,-1,hold')+'\r\n')

if(process.argv[2])writeFileSync(process.argv[2],report,{flag:'wx',mode:0o600})
