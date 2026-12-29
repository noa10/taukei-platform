import assert from 'node:assert/strict'
import test from 'node:test'
import {combineHarnessFailures,readStationFixtures,stationFixtureNames} from '../scripts/station-harness.mjs'

test('every station credential is read before the caller can launch a browser',()=>{
  const requested=[]
  assert.throws(()=>readStationFixtures('/fixtures',name=>{
    requested.push(name)
    if(name.endsWith('/till.key'))throw new Error('till key unavailable')
    return Buffer.from(name)
  }),/till key unavailable/)
  assert.deepEqual(requested,stationFixtureNames.slice(0,3).map(name=>`/fixtures/${name}`))
})

test('a busy credential file prevents the launch stage from being reached',()=>{
  let launched=false
  const run=()=>{
    readStationFixtures('/fixtures',()=>{throw new Error('fixture busy')})
    launched=true
  }
  assert.throws(run,/fixture busy/)
  assert.equal(launched,false)
})

test('primary failure and bounded cleanup failure are both preserved',()=>{
  const primary=new Error('sale assertion failed'),cleanup=new Error('browser termination exceeded 2000 ms')
  const combined=combineHarnessFailures(primary,cleanup)
  assert.ok(combined instanceof AggregateError)
  assert.deepEqual(combined.errors,[primary,cleanup])
  assert.match(combined.message,/sale assertion failed.*browser termination exceeded/)
})

test('a lone cleanup failure is reported directly',()=>{
  const cleanup=new Error('browser cleanup exceeded 5000 ms')
  assert.equal(combineHarnessFailures(null,cleanup),cleanup)
  assert.equal(combineHarnessFailures(null,null),null)
})
