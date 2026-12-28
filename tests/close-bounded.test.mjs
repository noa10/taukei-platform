import assert from 'node:assert/strict'
import test from 'node:test'
import {closeBrowserServerWithin,closeClientWithin} from '../scripts/close-bounded.mjs'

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

test('a normally closed browser server exits without its forced fallback',async()=>{
  let closed=false,killed=0
  const server={async close(){closed=true},async kill(){killed++;throw new Error('unexpected kill')}}
  await closeBrowserServerWithin(server,100,100)
  assert.equal(closed,true)
  assert.equal(killed,0)
})

test('a hanging browser server close falls back to awaited kill and reports the close deadline',async()=>{
  let killed=0
  const server={close:()=>new Promise(()=>{}),async kill(){killed++}}
  await assert.rejects(closeBrowserServerWithin(server,25,100),/Browser cleanup exceeded 25 ms/)
  assert.equal(killed,1)
})

test('a rejected browser server close still awaits kill and reports the close error',async()=>{
  let killed=0
  const server={async close(){throw new Error('browser refused close')},async kill(){killed++}}
  await assert.rejects(closeBrowserServerWithin(server,100,100),/browser refused close/)
  assert.equal(killed,1)
})

test('failed graceful and forced server cleanup preserve both errors',async()=>{
  const server={async close(){throw new Error('browser refused close')},async kill(){throw new Error('browser refused kill')}}
  await assert.rejects(closeBrowserServerWithin(server,100,100),error=>{
    assert.ok(error instanceof AggregateError)
    assert.deepEqual(error.errors.map(item=>item.message),['browser refused close','browser refused kill'])
    return true
  })
})

test('a hanging forced server cleanup is reported alongside the original close deadline',async()=>{
  const server={close:()=>new Promise(()=>{}),kill:()=>new Promise(()=>{})}
  await assert.rejects(closeBrowserServerWithin(server,25,25),error=>{
    assert.ok(error instanceof AggregateError)
    assert.deepEqual(error.errors.map(item=>item.message),[
      'Browser cleanup exceeded 25 ms',
      'Browser forced cleanup exceeded 25 ms'
    ])
    return true
  })
})
