import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {checkProduction,checkGuestProduction,strictCatalogDrawerReadActive} from '../apps/api/dist/config.js';
import {validStrictDrawerRead} from '../apps/api/dist/strict-catalog-drawer-read.controller.js';
import {validStrictOpening,validStrictQuote,validStrictPrepare} from '../apps/api/dist/strict-catalog-prepare.controller.js';
const pin=octet=>Array(32).fill(octet).join(':');
const valid={
  NODE_ENV:'test',TAUKEI_STRICT_CATALOG:'enabled',TAUKEI_STRICT_CATALOG_CASH:'enabled',TAUKEI_STRICT_CATALOG_DRAWER_READ:'enabled',
  TAUKEI_SYNTHETIC_INTEGRATED:'enabled',TAUKEI_STAFF_CATALOG:'enabled',TAUKEI_CASH_LAB:'synthetic',
  TAUKEI_OPENING_EVIDENCE:'enabled',INSTALLATION_ID:'bakaris-synthetic',API_HOST:'127.0.0.1',
  API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test',TAUKEI_MTLS_PINS:[pin('AA'),pin('BB'),pin('CC')].join(','),
  TAUKEI_MTLS_KEY:'/test-only/key',TAUKEI_MTLS_CERT:'/test-only/cert',TAUKEI_MTLS_CA:'/test-only/ca'
};
test('C01 requires the exact B0+A sibling profile; no production, guest, worker or clock override',()=>{
  checkProduction(valid);assert.equal(strictCatalogDrawerReadActive(valid),true);
  for(const change of [
    {TAUKEI_STRICT_CATALOG_DRAWER_READ:''},{TAUKEI_STRICT_CATALOG_DRAWER_READ:'yes'},{TAUKEI_STRICT_CATALOG_DRAWER_READ:' enabled'},
    {TAUKEI_STRICT_CATALOG_POSTING:'enabled'},{TAUKEI_STRICT_CATALOG_POSTING:''},{TAUKEI_STRICT_CATALOG_SETTLEMENT:'enabled'},{TAUKEI_STRICT_CATALOG_SETTLEMENT:''},{TAUKEI_STRICT_CATALOG_PREPARE:'enabled'},{TAUKEI_STRICT_CATALOG_PREPARE:''},{TAUKEI_STRICT_CATALOG_CASH:undefined},{TAUKEI_STRICT_CATALOG:undefined},{TAUKEI_OPENING_EVIDENCE:undefined},
    {NODE_ENV:'production'},{TAUKEI_TEST_CLOCK_ISO:''},{TAUKEI_DRAWER:'required'},{TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'},
    {INSTALLATION_ID:'central'},{API_HOST:'0.0.0.0'}
  ]){
    assert.throws(()=>checkProduction({...valid,...change}));
    assert.equal(strictCatalogDrawerReadActive({...valid,...change}),false);
  }
  assert.throws(()=>checkProduction(valid,true));
  assert.throws(()=>checkGuestProduction(valid,'central','guest.example.org'));
  assert.throws(()=>checkGuestProduction({NODE_ENV:'test',TAUKEI_STRICT_CATALOG_DRAWER_READ:'enabled'},'central','guest.example.org'));
  const b0={...valid};delete b0.TAUKEI_STRICT_CATALOG_DRAWER_READ;
  checkProduction(b0);assert.equal(strictCatalogDrawerReadActive(b0),false);
});
test('C01 mounts a narrow exact route surface, synthetic posting only, no legacy/release/worker',()=>{
  const src=`
    require('./apps/api/node_modules/reflect-metadata');
    const {AppModule}=require('./apps/api/dist/app.module.js');
    console.log(JSON.stringify(Reflect.getMetadata('controllers',AppModule).map(c=>({name:c.name,routes:Object.getOwnPropertyNames(c.prototype)
      .filter(n=>Reflect.hasMetadata('method',c.prototype[n]))
      .map(n=>({path:Reflect.getMetadata('path',c.prototype[n]),method:Reflect.getMetadata('method',c.prototype[n]),headers:Reflect.getMetadata('__headers__',c.prototype[n])}))}))));
  `;
  const get=env=>JSON.parse(execFileSync(process.execPath,['-e',src],{
    cwd:new URL('..',import.meta.url),encoding:'utf8',env:{PATH:process.env.PATH??'',HOME:process.env.HOME??'',LC_ALL:'C',...env}
  }));
  const c01=get(valid);
  assert.deepEqual(c01.map(c=>c.name),['StrictCatalogDrawerReadController','HealthController']);
  assert.deepEqual(c01[0].routes.map(({path,method})=>[path,method]),[
    ['/',0],['strict/scope',0],['opening/scope',0],['opening',1],['opening/lookup',1],['opening/reconcile',1],
    ['strict/quote',1],['strict/prepare',1],['strict/lookup',1],['strict/settle',1],['strict/drawer/read',1]
  ]);
  assert.ok(c01[0].routes.every(r=>r.headers?.some(h=>h.name==='Cache-Control' && h.value==='no-store')));
  const b0={...valid};delete b0.TAUKEI_STRICT_CATALOG_DRAWER_READ;
  assert.deepEqual(get(b0).map(c=>c.name),['StrictCatalogCashController','HealthController']);
  const b1={...b0,TAUKEI_STRICT_CATALOG_PREPARE:'enabled'};
  assert.deepEqual(get(b1).map(c=>c.name),['StrictCatalogPrepareController','HealthController']);
  const b2a={...b0,TAUKEI_STRICT_CATALOG_SETTLEMENT:'enabled'};
  assert.deepEqual(get(b2a).map(c=>c.name),['StrictCatalogSettlementController','HealthController']);
  const b2b={...b0,TAUKEI_STRICT_CATALOG_POSTING:'enabled'};
  assert.deepEqual(get(b2b).map(c=>c.name),['StrictCatalogPostingController','HealthController']);
});
const scope={installationId:'bakaris-synthetic',outletId:'outlet-bakaris-synthetic',staffId:'clerk-bakaris-synthetic',sessionVersion:1,deviceFingerprint:pin('AA')};
const id=n=>'00000000-0000-0000-0000-'+String(n).padStart(12,'0');
const opening={intentId:id(1),shiftId:'shift',openingSen:20000,expectedScope:scope};
const quote={requestId:id(2),shiftId:'shift',items:[{productId:'rice',quantity:2,modifiers:['egg']}],expectedScope:scope};
const prepare={intentId:id(3),requestId:id(2),shiftId:'shift',quoteFingerprint:'a'.repeat(64),totalSen:1300,tenderedSen:1500,changeSen:200,expectedScope:scope};
test('C01 reuses exact B1 shape, canonical identifiers, integer cash and ordered cart validation',()=>{
  assert.equal(validStrictOpening(opening),true);
  assert.equal(validStrictQuote(quote),true);
  assert.equal(validStrictPrepare(prepare),true);
  for (const [valid,value] of [[validStrictOpening,opening],[validStrictQuote,quote],[validStrictPrepare,prepare]]){
    for (const invalid of [null,[],{}, {...value,exp:99999999}, {...value,expectedScope:null},
      {...value,expectedScope:{...scope,role:'cashier'}}, {...value,expectedScope:{...scope,sessionVersion:'1'}},
      {...value,expectedScope:{...scope,deviceFingerprint:pin('aa')}}, {...value,shiftId:'bad shift'}])
      assert.equal(valid(invalid),false);
  }
  for (const bad of [{openingSen:-1},{openingSen:100000000},{openingSen:0.1},{openingSen:'20000'},{intentId:'A'.repeat(36)}])
    assert.equal(validStrictOpening({...opening,...bad}),false);
  for (const items of [[],[null],[{productId:'rice',quantity:1.5,modifiers:[]}],[{productId:'rice',quantity:1,modifiers:['egg','egg']}],
    [{productId:'rice',quantity:1,modifiers:[null]}],[{productId:'rice',quantity:1,modifiers:[],priceSen:500}]])
    assert.equal(validStrictQuote({...quote,items}),false);
  for (const bad of [{intentId:prepare.requestId},{quoteFingerprint:'A'.repeat(64)},{totalSen:0},{tenderedSen:1299},{changeSen:201},{changeSen:0.5}])
    assert.equal(validStrictPrepare({...prepare,...bad}),false);
});

test('C01 drawer read takes only exact shift and current bound scope, no count or authority fields',()=>{
  const value={shiftId:'strict-open',expectedScope:scope};
  assert.equal(validStrictDrawerRead(value),true);
  for(const invalid of [null,[],{}, {...value,expectedScope:null},{...value,shiftId:'bad shift'},
    {...value,expectedScope:{...scope,role:'manager'}},{...value,expectedScope:{...scope,sessionVersion:'1'}},
    {...value,expectedScope:{...scope,deviceFingerprint:pin('aa')}},{...value,countedSen:23750},
    {...value,exp:999999999},{...value,basisFingerprint:'a'.repeat(64)}])
    assert.equal(validStrictDrawerRead(invalid),false);
});
