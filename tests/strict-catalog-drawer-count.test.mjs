import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {checkProduction,checkGuestProduction,strictCatalogDrawerCountActive} from '../apps/api/dist/config.js';
import {validStrictDrawerCount} from '../apps/api/dist/strict-catalog-drawer-count.controller.js';
const pin=octet=>Array(32).fill(octet).join(':');
const valid={
  NODE_ENV:'test',TAUKEI_STRICT_CATALOG:'enabled',TAUKEI_STRICT_CATALOG_CASH:'enabled',TAUKEI_STRICT_CATALOG_DRAWER_COUNT:'enabled',
  TAUKEI_SYNTHETIC_INTEGRATED:'enabled',TAUKEI_STAFF_CATALOG:'enabled',TAUKEI_CASH_LAB:'synthetic',
  TAUKEI_OPENING_EVIDENCE:'enabled',INSTALLATION_ID:'bakaris-synthetic',API_HOST:'127.0.0.1',
  API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test',TAUKEI_MTLS_PINS:[pin('AA'),pin('BB'),pin('CC')].join(','),
  TAUKEI_MTLS_KEY:'/test-only/key',TAUKEI_MTLS_CERT:'/test-only/cert',TAUKEI_MTLS_CA:'/test-only/ca'
};
test('C02 requires the exact B0+A sibling profile; no production, guest, worker or clock override',()=>{
  checkProduction(valid);assert.equal(strictCatalogDrawerCountActive(valid),true);
  for(const change of [
    {TAUKEI_STRICT_CATALOG_DRAWER_COUNT:''},{TAUKEI_STRICT_CATALOG_DRAWER_COUNT:'yes'},{TAUKEI_STRICT_CATALOG_DRAWER_COUNT:' enabled'},
    {TAUKEI_STRICT_CATALOG_DRAWER_READ:'enabled'},{TAUKEI_STRICT_CATALOG_DRAWER_READ:''},{TAUKEI_STRICT_CATALOG_POSTING:'enabled'},{TAUKEI_STRICT_CATALOG_POSTING:''},{TAUKEI_STRICT_CATALOG_SETTLEMENT:'enabled'},{TAUKEI_STRICT_CATALOG_SETTLEMENT:''},{TAUKEI_STRICT_CATALOG_PREPARE:'enabled'},{TAUKEI_STRICT_CATALOG_PREPARE:''},{TAUKEI_STRICT_CATALOG_CASH:undefined},{TAUKEI_STRICT_CATALOG:undefined},{TAUKEI_OPENING_EVIDENCE:undefined},
    {NODE_ENV:'production'},{TAUKEI_TEST_CLOCK_ISO:''},{TAUKEI_DRAWER:'required'},{TAUKEI_SYNTHETIC_SHIFT_CLOSE:'enabled'},
    {INSTALLATION_ID:'central'},{API_HOST:'0.0.0.0'}
  ]){
    assert.throws(()=>checkProduction({...valid,...change}));
    assert.equal(strictCatalogDrawerCountActive({...valid,...change}),false);
  }
  assert.throws(()=>checkProduction(valid,true));
  assert.throws(()=>checkGuestProduction(valid,'central','guest.example.org'));
  assert.throws(()=>checkGuestProduction({NODE_ENV:'test',TAUKEI_STRICT_CATALOG_DRAWER_COUNT:'enabled'},'central','guest.example.org'));
  const b0={...valid};delete b0.TAUKEI_STRICT_CATALOG_DRAWER_COUNT;
  checkProduction(b0);assert.equal(strictCatalogDrawerCountActive(b0),false);
});
test('C02 mounts a narrow exact route surface, synthetic posting only, no legacy/release/worker',()=>{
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
  const c02=get(valid);
  assert.deepEqual(c02.map(c=>c.name),['StrictCatalogDrawerCountController','HealthController']);
  assert.deepEqual(c02[0].routes.map(({path,method})=>[path,method]),[
    ['/',0],['strict/scope',0],['opening/scope',0],['opening',1],['opening/lookup',1],['opening/reconcile',1],
    ['strict/quote',1],['strict/prepare',1],['strict/lookup',1],['strict/settle',1],['strict/drawer/read',1],['strict/drawer/count',1],['strict/drawer/count/lookup',1]
  ]);
  assert.ok(c02[0].routes.every(r=>r.headers?.some(h=>h.name==='Cache-Control' && h.value==='no-store')));
  const b0={...valid};delete b0.TAUKEI_STRICT_CATALOG_DRAWER_COUNT;
  assert.deepEqual(get(b0).map(c=>c.name),['StrictCatalogCashController','HealthController']);
  const b1={...b0,TAUKEI_STRICT_CATALOG_PREPARE:'enabled'};
  assert.deepEqual(get(b1).map(c=>c.name),['StrictCatalogPrepareController','HealthController']);
  const b2a={...b0,TAUKEI_STRICT_CATALOG_SETTLEMENT:'enabled'};
  assert.deepEqual(get(b2a).map(c=>c.name),['StrictCatalogSettlementController','HealthController']);
  const c01={...b0,TAUKEI_STRICT_CATALOG_DRAWER_READ:'enabled'};
  assert.deepEqual(get(c01).map(c=>c.name),['StrictCatalogDrawerReadController','HealthController']);
  const b2b={...b0,TAUKEI_STRICT_CATALOG_POSTING:'enabled'};
  assert.deepEqual(get(b2b).map(c=>c.name),['StrictCatalogPostingController','HealthController']);
});

const scope={installationId:'bakaris-synthetic',outletId:'outlet-bakaris-synthetic',staffId:'manager-bakaris-synthetic',sessionVersion:1,deviceFingerprint:pin('AA')};
const value={countId:'00000000-0000-0000-0000-000000000001',shiftId:'strict-open',countedSen:23750,observedRevision:{schemaVersion:1,ledgerCount:3,basisFingerprint:'a'.repeat(64)},expectedScope:scope};
test('C02 exact count and lookup require canonical identity, observed revision and integer count only',()=>{
 assert.equal(validStrictDrawerCount(value),true);
 for(const countedSen of [0,1,2147483647])assert.equal(validStrictDrawerCount({...value,countedSen}),true);
 for(const bad of [null,[],{}, {...value,countId:'A'.repeat(36)}, {...value,countedSen:-1}, {...value,countedSen:0.1},
 {...value,countedSen:'23750'}, {...value,countedSen:2147483648}, {...value,expectedSen:23750},
 {...value,varianceSen:0},{...value,exp:99999},{...value,reason:'operator'},
 {...value,observedRevision:null},{...value,observedRevision:{...value.observedRevision,schemaVersion:'1'}},
 {...value,observedRevision:{...value.observedRevision,ledgerCount:1.1}},
 {...value,observedRevision:{...value.observedRevision,basisFingerprint:'A'.repeat(64)}},
 {...value,observedRevision:{...value.observedRevision,expectedSen:23750}},
 {...value,expectedScope:{...scope,role:'manager'}},{...value,expectedScope:{...scope,sessionVersion:'1'}},
 {...value,expectedScope:{...scope,deviceFingerprint:pin('aa')}}]) assert.equal(validStrictDrawerCount(bad),false);
});
