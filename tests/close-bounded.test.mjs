import assert from 'node:assert/strict'
import test from 'node:test'
import {closeClientWithin} from '../scripts/close-bounded.mjs'

test('normal client cleanup finishes before the deadline',async()=>{
  let started=false
  await closeClientWithin({end(){started=true;return Promise.resolve()}},100)
  assert.equal(started,true)
})

test('stalled client cleanup destroys its socket at the deadline',async()=>{
  let destroyed=false
  const client={connection:{stream:{destroy(){destroyed=true}}},end(){return new Promise(()=>{})}}
  await assert.rejects(closeClientWithin(client,25),/Client cleanup exceeded 25 ms/)
  assert.equal(destroyed,true)
})

test('a rejected normal cleanup is reported',async()=>{
  await assert.rejects(closeClientWithin({end:()=>Promise.reject(new Error('socket already failed'))},100),/socket already failed/)
})
