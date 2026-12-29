// Fixed synthetic RM100 shift, never a live authorization to resume.
import assert from 'node:assert/strict'
import {readFileSync,writeFileSync,readdirSync} from 'node:fs'
import {join} from 'node:path'
const [, , action,dir]=process.argv
const site=process.env.SITE
assert.ok(['a','b'].includes(site))
const read=name=>readFileSync(join(dir,name),'utf8')
const load=name=>JSON.parse(read(name))
const counter={site,number:1,channel:'counter',amount:1500,attempt:load('pending').checkoutId}
if(action==='record'){
  writeFileSync(join(dir,'001'),JSON.stringify(counter),{flag:'wx',mode:0o600})
  console.log(site,'001 uncertain. Stop collection and look up the original checkout.')
}else{
  assert.equal(action,'verify')
  assert.deepEqual(readdirSync(dir).sort(),['001','002','ledger','pending','recovered','report'])
  const recovered=load('recovered')
  const ledger=read('ledger').trim().split('\n').map(line=>JSON.parse(line))
  const entries=[load('001'),load('002')]
  function check(book,rows,lookup){
    assert.equal(rows.length,2)
    assert.deepEqual(book,[counter,{site,number:2,channel:'web',amount:8500,attempt:rows[1].attempt}])
    assert.equal(lookup.checkoutId,counter.attempt)
    assert.equal(lookup.result.status,'paid')
    assert.equal(lookup.result.totalSen,1500)
    assert.equal(rows[0].receipts[0],lookup.result.receiptId)
    assert.equal(new Set(book.map(r=>r.attempt)).size,2)
    for(const [i,row] of rows.entries()){
      assert.match(row.attempt,/^[0-9a-f-]{36}$/)
      assert.equal(row.shift,'shift-synthetic-001')
      assert.equal(row.receipts.length,i===0?1:3)
      for(const key of ['site','channel','amount','attempt'])assert.equal(row[key],book[i][key])
    }
    const receipts=rows.flatMap(r=>r.receipts)
    for(const id of receipts)assert.match(id,/^[0-9a-f-]{36}$/)
    assert.equal(new Set(receipts).size,4)
  }
  const prefix='openingSen,webSen,counterSen,cashSalesSen,movementSen,expectedSen,countedSen,varianceSen,state\r\n20000,8500,1500,10000,0,30000,'
  function balanced(report){
    assert.equal(report,prefix+'30000,0,balanced\r\n')
  }
  check(entries,ledger,recovered)
  const report=read('report')
  if(site==='b'){
    assert.equal(report,prefix+'29999,-1,hold\r\n')
    assert.throws(()=>balanced(report),assert.AssertionError)
    console.log(site,'Fallback blocked by one-sen shortage')
  }else{
    balanced(report)
    for(const book of [entries.slice(1),entries.toReversed(),[counter,counter],
      [counter,{...entries[1],number:3}],[counter,{...entries[1],site:'b'}]]){
      assert.throws(()=>check(book,ledger,recovered),assert.AssertionError)
    }
    assert.throws(()=>check(entries,ledger,{...recovered,checkoutId:'other'}),assert.AssertionError)
    assert.throws(()=>check(entries,[...ledger,ledger[0]],recovered),assert.AssertionError)
    console.log(site,'Fallback matched 001-002, four receipts, RM100 and balanced CSV. Seven negative cases blocked.')
  }
}
