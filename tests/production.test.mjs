import {test} from 'node:test'
import assert from 'node:assert/strict'
import {checkProduction} from '../apps/api/dist/config.js'

const valid = {
  NODE_ENV:'production', INSTALLATION_ID:'central', BRAND_NAME:'Central',
  API_ALLOWED_HOSTS:'pos.example.org', TAUKEI_MTLS_PINS:'validated by deviceGate',
  AUTH_ISSUER:'central-auth', AUTH_AUDIENCE:'central-api'
}
test('production configuration preflight', () => {
  checkProduction(valid)
  checkProduction({...valid,TAUKEI_MTLS_PINS:undefined},true)
  checkProduction({NODE_ENV:'test'})
})
for(const [key,value] of Object.entries({
  INSTALLATION_ID:'a', BRAND_NAME:'Synthetic Restaurant', API_ALLOWED_HOSTS:'pos.example.org,evil.org',
  TAUKEI_DRAWER:'synthetic', TAUKEI_TABLE_LAB:'synthetic', TAUKEI_TEST_CLOCK_ISO:'now',
  API_HOST:'0.0.0.0', TAUKEI_MTLS_PINS:'', AUTH_ISSUER:'taukei-local-auth',
  AUTH_AUDIENCE:'', AUTH_COOKIE_SECURE:'false'
})) test('reject unsafe '+key,()=>assert.throws(()=>checkProduction({...valid,[key]:value})))
