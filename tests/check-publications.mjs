import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const lines = file => readFileSync(file,'utf8').split(/\r?\n/).filter(Boolean)
const [expected,log] = process.argv.slice(2)
const events = lines(log).filter(line=>line.startsWith('{')).map(JSON.parse)
  .filter(row=>row.event==='order.updated')
const byJob = (a,b)=>a.jobId.localeCompare(b.jobId)
assert.deepEqual(events.sort(byJob),lines(expected).map(JSON.parse).sort(byJob))
console.log(events.length)
