// Run after building the Nest API. The database is the only substituted boundary.
import test from 'node:test'
import assert from 'node:assert/strict'
import {ReportsController} from '../apps/api/dist/reports.controller.js'
import {ReportsService} from '../apps/api/dist/reports.service.js'

const businessDate='2026-01-01'
const sale={order_number:'7',receipt_id:'receipt-1',cashier_id:'staff',paid_at:'2026-01-01T00:00:00Z',total_sen:1500,tendered_sen:2000,change_sen:500}
async function report(role,include){
  let result
  const db={async query(){return [sale]}}
  const controller=new ReportsController(new ReportsService({},db))
  await controller.dailySales({staff:{role},query:{businessDate,include}}, {
    setHeader(key,value){assert.equal(key,'Cache-Control');assert.equal(value,'no-store')},
    json(data){result=data},
  })
  return result
}
test('transactions require manager or owner and explicit opt-in',async()=>{
  await assert.rejects(report('cashier','transactions'),e=>e.getStatus()===403)
  assert.equal((await report('manager')).transactions,undefined)
  for(const role of ['manager','owner'])assert.deepEqual((await report(role,'transactions')).transactions,[{
    orderNumber:'7',receiptId:'receipt-1',cashierId:'staff',paidAt:sale.paid_at,totalSen:1500,tenderedSen:2000,changeSen:500,
  }])
})
