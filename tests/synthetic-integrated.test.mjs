import test from 'node:test'
import assert from 'node:assert/strict'
import {execFileSync,spawnSync} from 'node:child_process'
import {checkProduction,checkGuestProduction,syntheticShiftCloseEnabled} from '../apps/api/dist/config.js'

const valid={NODE_ENV:'test',TAUKEI_SYNTHETIC_INTEGRATED:'enabled',TAUKEI_STAFF_CATALOG:'enabled',
  INSTALLATION_ID:'bakaris-synthetic',API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test',API_HOST:'127.0.0.1'}
const base={PATH:process.env.PATH??'',HOME:process.env.HOME??'',LC_ALL:'C'}

test('integrated site rejects production, other sites, hosts, and catalog modes',()=>{
  checkProduction(valid)
  for(const change of [
    {NODE_ENV:'production'}, {NODE_ENV:'development'}, {INSTALLATION_ID:'a'},
    {API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test,other.local'}, {API_HOST:'0.0.0.0'},
    {TAUKEI_STAFF_CATALOG:undefined}, {TAUKEI_SYNTHETIC_INTEGRATED:'yes'},
  ]) assert.throws(()=>checkProduction({...valid,...change}))
  assert.throws(()=>checkGuestProduction({...valid,NODE_ENV:'production'},'central','guest.example.org'))
})

test('production preflight rejects shift close outside the integrated test profile',()=>{
  assert.throws(()=>checkProduction({NODE_ENV:'test',TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}),
    /Synthetic shift close requires the integrated test profile/)
  assert.throws(()=>checkProduction({...valid,TAUKEI_SYNTHETIC_INTEGRATED:undefined,TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}),
    /Synthetic shift close requires the integrated test profile/)
  assert.throws(()=>checkProduction({NODE_ENV:'production',TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}),
    /Synthetic shift close requires the integrated test profile/)
  assert.throws(()=>checkProduction({...valid,NODE_ENV:'production',TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}),
    /Invalid synthetic integrated site configuration/)
  assert.throws(()=>checkProduction({...valid,TAUKEI_SYNTHETIC_SHIFT_CLOSE:'yes'}),
    /Synthetic shift close requires the integrated test profile/)
})

test('integrated API refuses startup without client TLS credentials',()=>{
  const result=spawnSync(process.execPath,['apps/api/dist/main.js'],{
    cwd:new URL('..',import.meta.url),env:{...base,...valid},encoding:'utf8',timeout:5000,
  })
  assert.notEqual(result.status,0)
  assert.match(result.stderr,/Client TLS credentials required/)
})

test('only the isolated integrated catalog registers auth and kitchen alongside reports',()=>{
  const metadata=(env)=>JSON.parse(execFileSync(process.execPath,['-e',
    `require('./apps/api/node_modules/reflect-metadata');const {AppModule}=require('./apps/api/dist/app.module.js');const {APP_GUARD}=require('./apps/api/node_modules/@nestjs/core');console.log(JSON.stringify({controllers:Reflect.getMetadata('controllers',AppModule).map(c=>c.name),providers:Reflect.getMetadata('providers',AppModule).map(p=>p.name||[p.provide===APP_GUARD?'APP_GUARD':'other',p.useClass?.name])}))`],
    {cwd:new URL('..',import.meta.url),env:{...base,...env},encoding:'utf8'}))
  const baseline=metadata({TAUKEI_STAFF_CATALOG:'enabled',TAUKEI_SYNTHETIC_INTEGRATED:''})
  const production=metadata({NODE_ENV:'production',TAUKEI_STAFF_CATALOG:'enabled',TAUKEI_SYNTHETIC_INTEGRATED:''})
  const integrated=metadata(valid)
  const closing=metadata({...valid,TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'})
  const incomplete=metadata({...valid,NODE_ENV:'production',TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'})
  for(const name of ['ReportsController','AuthController','KitchenController']) {
    assert.ok(!baseline.controllers.includes(name),name)
    assert.ok(!production.controllers.includes(name),name)
    assert.ok(integrated.controllers.includes(name),name)
  }
  assert.ok(!integrated.controllers.includes('SyntheticShiftCloseController'))
  assert.ok(!incomplete.controllers.includes('SyntheticShiftCloseController'))
  assert.ok(closing.controllers.includes('SyntheticShiftCloseController'))
  assert.ok(!baseline.providers.includes('KitchenFeed'))
  assert.ok(!production.providers.includes('KitchenFeed'))
  assert.ok(integrated.providers.includes('KitchenFeed'))
  assert.ok(integrated.controllers.includes('CatalogController'))
  assert.ok(integrated.providers.some(p=>Array.isArray(p)&&p[0]==='APP_GUARD'&&p[1]==='AuthGuard'))
  for(const name of ['SalesController','CashController','TableController']) assert.ok(!integrated.controllers.includes(name),name)
})

test('shift close requires the complete isolated test profile',()=>{
  const profile={...valid,TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}
  assert.equal(syntheticShiftCloseEnabled(profile),true)
  for(const change of [
    {TAUKEI_SYNTHETIC_SHIFT_CLOSE:undefined}, {TAUKEI_SYNTHETIC_SHIFT_CLOSE:'yes'},
    {TAUKEI_SYNTHETIC_INTEGRATED:undefined}, {TAUKEI_SYNTHETIC_INTEGRATED:'yes'},
    {TAUKEI_STAFF_CATALOG:undefined}, {NODE_ENV:'production'}, {NODE_ENV:'development'},
    {INSTALLATION_ID:'central'}, {API_ALLOWED_HOSTS:'other.example.org'}, {API_HOST:'0.0.0.0'},
  ]) assert.equal(syntheticShiftCloseEnabled({...profile,...change}),false)
})

test('shift-close controller fails closed outside its profile',()=>{
  const script=`require('./apps/api/node_modules/reflect-metadata');const {SyntheticShiftCloseController}=require('./apps/api/dist/synthetic-shift-close.controller.js');const c=new SyntheticShiftCloseController({nodeEnv:process.env.CONFIG_NODE_ENV||'test'},{guardedQuery:async()=>[{result:{closed:true}}]});c.close({staff:{installationId:'bakaris-synthetic',host:'pos.bakaris-synthetic.test',id:'staff-1',sessionVersion:1,sessionHash:'hash'}},'shift-1',{eventId:'11111111-1111-1111-1111-111111111111',countedSen:100}).then(v=>console.log(JSON.stringify(v)),e=>console.log(JSON.stringify({code:e.code,status:e.getStatus()})))`
  const run=(env)=>JSON.parse(execFileSync(process.execPath,['-e',script],
    {cwd:new URL('..',import.meta.url),env:{...base,...env},encoding:'utf8'}))
  assert.deepEqual(run({NODE_ENV:'test',TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}),{code:'DISABLED',status:404})
  assert.deepEqual(run({NODE_ENV:'test'}),{code:'DISABLED',status:404})
  assert.deepEqual(run({...valid,TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'}),{closed:true})
  assert.deepEqual(run({...valid,TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled',CONFIG_NODE_ENV:'production'}),{code:'DISABLED',status:404})
})

test('new routes retain authentication metadata and reject invalid host and credentials',async()=>{
  const {createRequire}=await import('node:module')
  const require=createRequire(import.meta.url)
  require('../apps/api/node_modules/reflect-metadata')
  const {Reflector}=require('../apps/api/node_modules/@nestjs/core')
  const {AuthGuard}=require('../apps/api/dist/auth.guard.js')
  const {AuthController}=require('../apps/api/dist/auth.controller.js')
  const {KitchenController}=require('../apps/api/dist/kitchen.controller.js')
  const {ApiProblem}=require('../apps/api/dist/errors.js')
  const calls=[]
  const guard=new AuthGuard({allowedHosts:['pos.bakaris-synthetic.test']},new Reflector(),{ready:async()=>true},{authenticate:async(input,mode)=>{calls.push({input,mode});throw new ApiProblem('UNAUTHORIZED','Unauthorized',401)}})
  for(const [controller,handler,mode] of [[AuthController,AuthController.prototype.identity,'bearer'],[KitchenController,KitchenController.prototype.snapshot,'either'],[KitchenController,KitchenController.prototype.stream,'either'],[KitchenController,KitchenController.prototype.advance,'either']]) {
    const request={headers:{host:'wrong.test'},method:'GET',query:{}}
    const context={switchToHttp:()=>({getRequest:()=>request}),getHandler:()=>handler,getClass:()=>controller}
    await assert.rejects(guard.canActivate(context),e=>e.getStatus()===421)
    request.headers.host='pos.bakaris-synthetic.test'
    await assert.rejects(guard.canActivate(context),e=>e.getStatus()===401)
    assert.equal(calls.at(-1).mode,mode)
    request.headers['x-forwarded-host']='pos.bakaris-synthetic.test'
    await assert.rejects(guard.canActivate(context),e=>e.getStatus()===400)
  }
})

test('kitchen snapshot returns a wall-clock serverTime',async()=>{
  const {createRequire}=await import('node:module')
  const require=createRequire(import.meta.url)
  require('../apps/api/node_modules/reflect-metadata')
  const {KitchenController}=require('../apps/api/dist/kitchen.controller.js')
  const controller=new KitchenController({now:()=>new Date('2000-01-01T00:00:00Z')},{guardedQuery:async()=>[]},{})
  let body
  const before=Date.now()
  await controller.snapshot({staff:{installationId:'bakaris-synthetic',outletId:'outlet'}},{setHeader(){},json(value){body=value}})
  const after=Date.now()
  assert.ok(Date.parse(body.serverTime)>=before && Date.parse(body.serverTime)<=after)
  assert.deepEqual(body.tickets,[])
})
