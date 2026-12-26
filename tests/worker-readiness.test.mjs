import {test} from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync,existsSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {DatabaseService} from '../apps/api/dist/database.service.js'
import {OutboxService} from '../apps/api/dist/outbox.service.js'

// Exercise the actual worker loop with readiness lost after the claim commits.
for (const valid of [true,false]) {
  test('readiness loss blocks '+(valid?'completion':'failure')+' of claimed work', async t=>{
    const folder=mkdtempSync(join(tmpdir(),'worker-test-'))
    const previous=process.env.WORKER_HEARTBEAT
    const heartbeat=join(folder,'poll')
    process.env.WORKER_HEARTBEAT=heartbeat
    t.after(()=>{
      if(previous===undefined)delete process.env.WORKER_HEARTBEAT
      else process.env.WORKER_HEARTBEAT=previous
      rmSync(folder,{recursive:true,force:true})
    })
    const signal=new AbortController()
    const log=t.mock.method(console,'log',()=>{})
    const commands=[]
    let checks=0
    const db=Object.create(DatabaseService.prototype)
    db.ready=async()=>++checks===1
    db.transaction=async work=>work({
      async query(sql){
        if(sql.startsWith('SET TRANSACTION'))return
        commands.push(sql)
        signal.abort()
        return {rows:[{id:'e',job_id:'order.updated:o:1',order_id:'o',revision:1,
          payload:valid?{schemaVersion:1,eventId:'e',type:'order.updated',orderId:'o',revision:1}:{}}]}
      },
    })
    await new OutboxService({workerId:'test',installationId:'a',workerPollMs:10},db).run(signal.signal)
    assert.equal(checks,valid?3:2)
    assert.equal(log.mock.calls.some(c=>c.arguments[0].includes('order.updated')),false)
    assert.equal(commands.length,1)
    assert.match(commands[0],/worker_claim_events/)
    assert.equal(existsSync(heartbeat),false)
  })
}

test('synthetic drawer refuses to query without strict mode',async t=>{
  const {CashController}=await import('../apps/api/dist/cash.controller.js')
  const previous={...process.env}
  t.after(()=>{process.env=previous})
  process.env.TAUKEI_DRAWER='synthetic'
  process.env.TAUKEI_MTLS_PINS='test'
  delete process.env.TAUKEI_STRICT
  const drawer=new CashController({}, {query:()=>assert.fail('unexpected drawer access')})
  await assert.rejects(drawer.readDrawer({staff:{role:'manager'}},'shift'),{code:'DRAWER_DISABLED'})
})
