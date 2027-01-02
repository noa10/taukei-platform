import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {checkProduction,checkGuestProduction,strictCatalogCashActive} from '../apps/api/dist/config.js';

const pin=octet=>Array(32).fill(octet).join(':');
const valid={
  NODE_ENV:'test',TAUKEI_STRICT_CATALOG:'enabled',TAUKEI_STRICT_CATALOG_CASH:'enabled',
  TAUKEI_SYNTHETIC_INTEGRATED:'enabled',TAUKEI_STAFF_CATALOG:'enabled',TAUKEI_CASH_LAB:'synthetic',
  TAUKEI_OPENING_EVIDENCE:'enabled',INSTALLATION_ID:'bakaris-synthetic',API_HOST:'127.0.0.1',
  API_ALLOWED_HOSTS:'pos.bakaris-synthetic.test',TAUKEI_MTLS_PINS:[pin('AA'),pin('BB'),pin('CC')].join(','),
  TAUKEI_MTLS_KEY:'/test-only/key',TAUKEI_MTLS_CERT:'/test-only/cert',TAUKEI_MTLS_CA:'/test-only/ca'
};
test('B0 opt-in requires exact A profile and rejects guest/worker',()=>{
  checkProduction(valid);
  assert.equal(strictCatalogCashActive(valid),true);
  for(const change of [
    {TAUKEI_STRICT_CATALOG_CASH:''},{TAUKEI_STRICT_CATALOG_CASH:'yes'},{TAUKEI_STRICT_CATALOG_CASH:' enabled'},
    {TAUKEI_STRICT_CATALOG:undefined},{TAUKEI_STRICT_CATALOG:'false'},
    {TAUKEI_OPENING_EVIDENCE:undefined},{TAUKEI_TEST_CLOCK_ISO:''},{NODE_ENV:'production'},
    {INSTALLATION_ID:'central'},{API_HOST:'0.0.0.0'}
  ]) {
    assert.throws(()=>checkProduction({...valid,...change}),/Strict cash|strict catalog/);
    assert.equal(strictCatalogCashActive({...valid,...change}),false);
  }
  assert.throws(()=>checkProduction(valid,true),/strict catalog/);
  assert.throws(()=>checkGuestProduction(valid,'central','guest.example.org'),/Strict catalog/);
  assert.throws(()=>checkGuestProduction({NODE_ENV:'test',TAUKEI_STRICT_CATALOG_CASH:'enabled'},'central','guest.example.org'),/Strict catalog/);
  const a={...valid};delete a.TAUKEI_STRICT_CATALOG_CASH;
  checkProduction(a);assert.equal(strictCatalogCashActive(a),false);
});
test('B0 mounts only read-only scope/catalog/health; previous Stage A unchanged',()=>{
  const source=`
    require('./apps/api/node_modules/reflect-metadata');
    const {AppModule}=require('./apps/api/dist/app.module.js');
    console.log(JSON.stringify(Reflect.getMetadata('controllers',AppModule).map(c=>({name:c.name,routes:Object.getOwnPropertyNames(c.prototype)
      .filter(n=>Reflect.hasMetadata('method',c.prototype[n]))
      .map(n=>({path:Reflect.getMetadata('path',c.prototype[n]),method:Reflect.getMetadata('method',c.prototype[n])}))}))));
  `;
  const metadata=env=>JSON.parse(execFileSync(process.execPath,['-e',source],{
    cwd:new URL('..',import.meta.url),encoding:'utf8',env:{PATH:process.env.PATH??'',HOME:process.env.HOME??'',LC_ALL:'C',...env}
  }));
  const b=metadata(valid);
  assert.deepEqual(b.map(v=>v.name),['StrictCatalogCashController','HealthController']);
  assert.deepEqual(b[0].routes,[{path:'/',method:0},{path:'strict/scope',method:0}]);
  assert.ok(b.every(c=>c.routes.every(r=>r.method===0)));
  const a={...valid};delete a.TAUKEI_STRICT_CATALOG_CASH;
  assert.deepEqual(metadata(a).map(v=>v.name),['StrictCatalogController','HealthController']);
});
test('only the same cryptographically verified B0 bearer principal carries expiry; no object/public shape change',()=>{
  const source=`
    const assert=require('node:assert/strict'),{createHmac}=require('node:crypto');
    const {AuthService,verifiedBearerExpiry}=require('./apps/api/dist/auth.service.js');
    const secret='synthetic-test-only-secret-for-unit-evidence';
    const now=Math.floor(Date.now()/1000),claims={sub:'staff',iss:'taukei-local-auth',aud:'taukei-api',sv:1,iat:now,exp:now+120,inst:'bakaris-synthetic'};
    const encode=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
    const sign=payload=>{const data=encode({alg:'HS256',typ:'JWT'})+'.'+encode(payload);return data+'.'+createHmac('sha256',secret).update(data).digest('base64url')};
    const ctx={staffId:'staff',role:'cashier',merchantId:'merchant',outletId:'outlet',installationId:'bakaris-synthetic',sessionVersion:1,sessionExpiresAt:null};
    let calls=0;
    const auth=new AuthService({installationId:'bakaris-synthetic',authJwtSecret:secret,authIssuer:'taukei-local-auth',authAudience:'taukei-api'},
      {query:async()=>{calls++;return [{context:ctx}];}});
    const input={authorization:'Bearer '+sign(claims),host:'pos.bakaris-synthetic.test',method:'GET'};
    (async()=>{
      const staff=await auth.authenticate(input,'bearer');
      assert.deepEqual(staff,{...ctx,id:'staff',host:input.host,authMethod:'bearer',sessionHash:null});
      assert.equal(verifiedBearerExpiry(staff),process.env.TAUKEI_STRICT_CATALOG_CASH==='enabled'?claims.exp:undefined);
      assert.equal(verifiedBearerExpiry({...staff}),undefined);
      assert.equal(verifiedBearerExpiry(undefined),undefined);
      assert.equal(verifiedBearerExpiry({authMethod:'bearer'}),undefined);
      assert.equal(JSON.stringify(staff).includes('exp'),false);
      const token=input.authorization.split(' ')[1],p=token.split('.');
      const altered=p[0]+'.'+encode({...claims,exp:claims.exp+120})+'.'+p[2];
      const missing={...claims};delete missing.exp;
      const before=calls;
      for(const t of [altered,sign(missing),sign({...claims,exp:now+0.5}),sign({...claims,exp:now-1})])
        await assert.rejects(auth.authenticate({...input,authorization:'Bearer '+t},'bearer'),e=>e.code==='INVALID_SESSION');
      assert.equal(calls,before);
      const cookie='taukei_session_bakaris-synthetic=abcdefghijklmnopqrstuvwxyz0123456789';
      const cookiePrincipal=await auth.authenticate({cookie,method:'GET',host:input.host},'cookie');
      assert.equal(cookiePrincipal.authMethod,'cookie');
      assert.equal(verifiedBearerExpiry(cookiePrincipal),undefined);
    })().catch(e=>{console.error(e);process.exitCode=1});
  `;
  for(const stage of ['b0','a','legacy']){
    const env={...valid};
    if(stage!=='b0')delete env.TAUKEI_STRICT_CATALOG_CASH;
    if(stage==='legacy')delete env.TAUKEI_STRICT_CATALOG;
    execFileSync(process.execPath,['-e',source],{cwd:new URL('..',import.meta.url),encoding:'utf8',env:{PATH:process.env.PATH??'',HOME:process.env.HOME??'',LC_ALL:'C',...env}});
  }
});
