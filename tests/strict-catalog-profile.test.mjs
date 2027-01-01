import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {checkProduction,checkGuestProduction,strictCatalogActive} from '../apps/api/dist/config.js';

const pin=octet=>Array(32).fill(octet).join(':');
const valid={
  NODE_ENV:'test',TAUKEI_STRICT_CATALOG:'enabled',TAUKEI_SYNTHETIC_INTEGRATED:'enabled',
  TAUKEI_STAFF_CATALOG:'enabled',TAUKEI_CASH_LAB:'synthetic',TAUKEI_OPENING_EVIDENCE:'enabled',
  INSTALLATION_ID:'bakaris-synthetic',API_HOST:'127.0.0.1',API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test',
  TAUKEI_MTLS_PINS:[pin('AA'),pin('BB'),pin('CC')].join(','),
  TAUKEI_MTLS_KEY:'/test-only/key',TAUKEI_MTLS_CERT:'/test-only/cert',TAUKEI_MTLS_CA:'/test-only/ca'
};
test('Stage A requires exact dedicated test profile and three canonical distinct allowed pins',()=>{
  checkProduction(valid);
  assert.equal(strictCatalogActive(valid),true);
  for (const change of [
    {TAUKEI_STRICT_CATALOG:''},{TAUKEI_STRICT_CATALOG:'yes'},{TAUKEI_STRICT_CATALOG:' enabled'},
    {NODE_ENV:'production'},{NODE_ENV:'development'},{NODE_ENV:undefined},
    {TAUKEI_SYNTHETIC_INTEGRATED:undefined},{TAUKEI_STAFF_CATALOG:undefined},
    {TAUKEI_CASH_LAB:'other'},{TAUKEI_OPENING_EVIDENCE:undefined},
    {INSTALLATION_ID:'central'},{API_HOST:'0.0.0.0'},
    {API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test,pos.bakaris-synthetic.test'},
    {API_ALLOWED_HOSTS:'POS.BAKARIS-SYNTHETIC.TEST'},{API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test:443'},
    {TAUKEI_MTLS_PINS:pin('AA')},{TAUKEI_MTLS_PINS:[pin('AA'),pin('AA'),pin('CC')].join(',')},
    {TAUKEI_MTLS_PINS:[pin('aa'),pin('BB'),pin('CC')].join(',')},
    {TAUKEI_MTLS_PINS:[pin('AA'),pin('BB'),pin('CC')+'\n'].join(',')},
    {TAUKEI_MTLS_CA:undefined},{TAUKEI_MTLS_CERT:''},{TAUKEI_MTLS_KEY:' '}
  ]) {
    assert.throws(()=>checkProduction({...valid,...change}),/strict catalog|NODE_ENV/);
    assert.equal(strictCatalogActive({...valid,...change}),false);
  }
  assert.equal(strictCatalogActive({}),false);
});
test('strict Stage A forbids worker, guest and all conflicting rehearsal flags',()=>{
  assert.throws(()=>checkProduction(valid,true),/strict catalog/);
  assert.throws(()=>checkGuestProduction(valid,'central','guest.example.org'),/Strict catalog/);
  for(const name of ['TAUKEI_STRICT','TAUKEI_DRAWER','TAUKEI_TABLE_LAB','TAUKEI_SYNTHETIC_SHIFT_CLOSE','TAUKEI_OWNER_PRICES','TAUKEI_TEST_CLOCK_ISO']) {
    for(const value of ['', 'enabled']) assert.throws(()=>checkProduction({...valid,[name]:value}),/strict catalog/);
  }
  const old={...valid};delete old.TAUKEI_STRICT_CATALOG;
  checkProduction(old);
});
test('only strict read controller and health are mounted, with no POST routes',()=>{
  const source=`
    require('./apps/api/node_modules/reflect-metadata');
    const {AppModule}=require('./apps/api/dist/app.module.js');
    const controllers=Reflect.getMetadata('controllers',AppModule);
    console.log(JSON.stringify(controllers.map(c=>({name:c.name,routes:Object.getOwnPropertyNames(c.prototype)
      .filter(n=>Reflect.hasMetadata('method',c.prototype[n]))
      .map(n=>({path:Reflect.getMetadata('path',c.prototype[n]),method:Reflect.getMetadata('method',c.prototype[n])}))}))));
  `;
  const metadata=JSON.parse(execFileSync(process.execPath,['-e',source],{
    cwd:new URL('..',import.meta.url),encoding:'utf8',
    env:{PATH:process.env.PATH??'',HOME:process.env.HOME??'',LC_ALL:'C',...valid}
  }));
  assert.deepEqual(metadata.map(v=>v.name),['StrictCatalogController','HealthController']);
  assert.deepEqual(metadata[0].routes,[{path:'/',method:0},{path:'strict/scope',method:0}]);
  assert.ok(metadata.every(c=>c.routes.every(r=>r.method===0)));
});
