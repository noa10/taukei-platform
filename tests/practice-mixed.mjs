import {practiceJobs} from '../scripts/practice-dispatch.mjs'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const [dir,requestId]=process.argv.slice(2)
const read=name=>JSON.parse(readFileSync(dir+'/'+name))
const a=read('first-sale'),b=read('resp'),ta=read('first-ticket'),tb=read('ticket')
const sa={site:'central',shiftId:'morning',requestId,authority:read('authority')}
const sb={...sa,requestId:'00000000-0000-4000-8000-000000000058',authority:read('second')}
assert.equal(a.totalSen,b.totalSen)
assert.deepEqual(ta.items,tb.items)
assert.notEqual(a.orderId,b.orderId)
assert.notEqual(a.receiptId,b.receiptId)
practiceJobs(sb,b,tb)
const assertion={name:'AssertionError'}
assert.throws(()=>practiceJobs(sa,a,tb),assertion)
assert.throws(()=>practiceJobs(sb,b,ta),assertion)
assert.throws(()=>practiceJobs(sb,{...b,receiptId:a.receiptId},tb),assertion)
console.log('Equal-total sibling orders and cross-receipt swaps rejected')
