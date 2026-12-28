import {test} from 'node:test'
import assert from 'node:assert/strict'
import {checkGuestProduction,checkProduction,normalizedNodeEnv,parseAllowedHosts} from '../apps/api/dist/config.js'

const valid = {
  NODE_ENV:'production', INSTALLATION_ID:'central', BRAND_NAME:'Central',
  API_ALLOWED_HOSTS:'pos.example.org', TAUKEI_MTLS_PINS:'validated by deviceGate',
  AUTH_ISSUER:'central-auth', AUTH_AUDIENCE:'central-api'
}
test('production configuration preflight', () => {
  checkProduction(valid)
  checkProduction({...valid,TAUKEI_MTLS_PINS:undefined},true)
  checkProduction({NODE_ENV:'test'})
  checkProduction({...valid,API_ALLOWED_HOSTS:' POS.EXAMPLE.ORG '})
  for(const port of [443,8443])
    assert.throws(()=>checkProduction({...valid,API_ALLOWED_HOSTS:'pos.example.org:'+port}),/enrolled/)
})
for(const [key,value] of Object.entries({
  INSTALLATION_ID:'a', BRAND_NAME:'Synthetic Restaurant', API_ALLOWED_HOSTS:'pos.example.org,evil.org',
  TAUKEI_DRAWER:'synthetic', TAUKEI_TABLE_LAB:'synthetic', TAUKEI_TEST_CLOCK_ISO:'now',
  API_HOST:'0.0.0.0', TAUKEI_MTLS_PINS:'', AUTH_ISSUER:'taukei-local-auth',
  AUTH_AUDIENCE:'', AUTH_COOKIE_SECURE:'false'
})) test('reject unsafe '+key,()=>assert.throws(()=>checkProduction({...valid,[key]:value})))

test('practice cash cannot boot outside test mode, including workers',()=>{
  for(const worker of [false,true]){
    for(const NODE_ENV of ['production','development',undefined]){
      assert.throws(()=>checkProduction({...valid,NODE_ENV,TAUKEI_CASH_LAB:'synthetic'},worker),/Practice cash/)
    }
    checkProduction({NODE_ENV:'test',TAUKEI_CASH_LAB:'synthetic'},worker)
    for(const NODE_ENV of ['production ', 'Production', '']){
      assert.throws(()=>checkProduction({...valid,NODE_ENV},worker),/NODE_ENV/)
    }
  }
})
test('production refuses ambiguous catalog selection and insecure cookie values',()=>{
  for(const TAUKEI_STAFF_CATALOG of [' enabled','Enabled','false','']){
    assert.throws(()=>checkProduction({...valid,TAUKEI_STAFF_CATALOG}))
  }
  for(const AUTH_COOKIE_SECURE of [undefined,'',' True ','TRUE']){
    checkProduction({...valid,AUTH_COOKIE_SECURE,TAUKEI_STAFF_CATALOG:'enabled'})
  }
  for(const AUTH_COOKIE_SECURE of [' FALSE ','no']){
    assert.throws(()=>checkProduction({...valid,AUTH_COOKIE_SECURE}))
  }
})

test('allowed authorities and node modes normalize before validation',()=>{
  assert.deepEqual(parseAllowedHosts({API_ALLOWED_HOSTS:' Pos.Example.Org:443 , 127.0.0.1:3001 '}),
    ['pos.example.org:443','127.0.0.1:3001'])
  for(const value of ['pos.example.org:0','pos.example.org:65536','pos.example.org:','https://pos.example.org']){
    assert.throws(()=>parseAllowedHosts({API_ALLOWED_HOSTS:value}))
    assert.throws(()=>checkProduction({...valid,API_ALLOWED_HOSTS:value}))
  }
  assert.deepEqual(parseAllowedHosts({API_ALLOWED_HOSTS:'one.example,two.example'}),['one.example','two.example'])
  assert.throws(()=>checkProduction({...valid,API_ALLOWED_HOSTS:'one.example,two.example'}))
  for(const NODE_ENV of ['production ','Production','']){
    assert.throws(()=>normalizedNodeEnv({NODE_ENV}),/NODE_ENV/)
    assert.throws(()=>checkGuestProduction({...valid,GUEST_PORT:'14352',NODE_ENV},'central','guest.example.org'),/NODE_ENV/)
  }
})

test('guest production preflight rejects loose or rehearsal configuration',()=>{
  const guest={...valid,GUEST_PORT:'14352'}
  checkGuestProduction(guest,'central','guest.example.org')
  checkGuestProduction({NODE_ENV:'test'},'other','guest.example.org')
  for(const [key,value] of [
    ['NODE_ENV','production '],['INSTALLATION_ID','a'],['BRAND_NAME','Synthetic Guest'],
    ['GUEST_PORT',''],['GUEST_PORT','not-a-port'],['GUEST_PORT','65536'],['TAUKEI_CASH_LAB','synthetic'],
    ['TAUKEI_STAFF_CATALOG','false'],['TAUKEI_TABLE_LAB','synthetic'],['TAUKEI_DRAWER','synthetic'],
    ['TAUKEI_TEST_CLOCK_ISO','now']
  ]) assert.throws(()=>checkGuestProduction({...guest,[key]:value},key==='INSTALLATION_ID'?'a':'central','guest.example.org'))
  for(const host of ['guest','guest.example.org:443','GUEST.EXAMPLE.ORG','synthetic.example.org'])
    assert.throws(()=>checkGuestProduction(guest,'central',host))
})
