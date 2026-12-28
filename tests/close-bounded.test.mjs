import assert from 'node:assert/strict'
import {EventEmitter} from 'node:events'
import test from 'node:test'
import {closeBrowserWithin,closeClientWithin,terminateChildWithin} from '../scripts/close-bounded.mjs'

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

const runningChild=()=>{
  const child=new EventEmitter()
  child.exitCode=null
  child.signalCode=null
  child.signals=[]
  child.kill=signal=>{
    child.signals.push(signal)
    queueMicrotask(()=>{
      child.signalCode=signal
      child.emit('exit',null,signal)
    })
    return true
  }
  return child
}

test('a hanging browser close is bounded and forcibly terminates its process',async()=>{
  const child=runningChild()
  const browser={close:()=>new Promise(()=>{})}
  await assert.rejects(closeBrowserWithin(browser,25,100,child),/Browser cleanup exceeded 25 ms/)
  assert.deepEqual(child.signals,['SIGKILL'])
  assert.equal(child.signalCode,'SIGKILL')
})

test('a rejected browser close still terminates its process and reports the close error',async()=>{
  const child=runningChild()
  const browser={process:()=>child,close:()=>Promise.reject(new Error('browser refused close'))}
  await assert.rejects(closeBrowserWithin(browser,100,100),/browser refused close/)
  assert.deepEqual(child.signals,['SIGKILL'])
})

test('forced child termination has a deadline when the process does not exit',async()=>{
  const child=runningChild()
  child.kill=signal=>{child.signals.push(signal);return true}
  await assert.rejects(terminateChildWithin(child,25),/termination exceeded 25 ms/)
  assert.deepEqual(child.signals,['SIGKILL'])
})
