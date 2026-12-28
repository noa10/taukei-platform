import {parentPort,workerData} from 'node:worker_threads'
import {ledger} from './ledger.mjs'

const {path,secret,key,gate}=workerData
const db=ledger(path,secret)
const barrier=new Int32Array(gate)
try {
  if (Atomics.add(barrier,0,1)===0) {
    if (Atomics.wait(barrier,0,1,5000)==='timed-out') throw Error('Missing competitor')
  } else {
    Atomics.notify(barrier,0)
  }
  parentPort.postMessage(db.refund('web',key,5000))
} catch (error) {
  if(error.message!=='excess') throw error
  parentPort.postMessage('excess')
} finally {
  db.close()
}
