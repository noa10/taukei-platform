import {expect,it} from 'vitest'
import * as review from './drawer'

const open={installationId:'a',shiftId:'s',observed:'2:1',openingSen:30000,webSen:200,counterSen:1500,cashSalesSen:1700,movementSen:-100,expectedSen:31600,state:'open'}
it('rejects mismatched shifts, channel sums, revisions and fabricated close states',()=>{
  expect(review.checkedDrawer(open,'a','s').expectedSen).toBe(31600)
  const held={...open,state:'hold',countedSen:31599,varianceSen:-1}
  expect(review.checkedDrawer(held,'a','s').varianceSen).toBe(-1)
  for(const patch of [{installationId:'b'},{shiftId:'x'},{observed:'bad'},{webSen:0},{expectedSen:1},{...held,state:'balanced'},{...held,varianceSen:0}])
    expect(()=>review.checkedDrawer({...open,...patch},'a','s')).toThrow()
})
it('binds a physical drawer event to the observed revision and verified float',()=>{
  const drawer=review.checkedDrawer(open,'a','s')
  const event=(float:string,amount:string,kind:string)=>review.drawerEvent(drawer,float,amount,kind,'Witnessed count')
  expect(event('300','1.25','out')).toMatchObject({amountSen:-125,kind:'movement',observed:'2:1',installationId:'a'})
  expect(event('300','0','count')).toMatchObject({amountSen:0,kind:'count'})
  expect(()=>event('299','1','in')).toThrow()
  expect(()=>event('300','0','in')).toThrow()
  expect(()=>event('300','317','out')).toThrow()
})
it('checks transaction identities and money against the same daily summary',()=>{
  const totals={saleCount:1,totalSen:1500,tenderedSen:2000,changeSen:500}
  const row={orderNumber:'3',receiptId:'receipt-1',cashierId:'staff',paidAt:'2026-01-01T00:00:00Z',totalSen:1500,tenderedSen:2000,changeSen:500}
  expect(review.checkedHistory([row],totals)).toEqual([row])
  for(const rows of [[],[row,row],[{...row,totalSen:1000}],[{...row,receiptId:''}]])expect(()=>review.checkedHistory(rows,totals)).toThrow()
})
