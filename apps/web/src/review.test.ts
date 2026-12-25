import {expect,it} from "vitest"
import {cashCheck,businessDay,checkedIntent,summary,validDay,validId} from "./review"

it("rolls over at Malaysian midnight",()=>{
  expect(businessDay(new Date("2026-12-31T15:59:59Z"))).toBe("2026-12-31")
  expect(businessDay(new Date("2026-12-31T16:00:00Z"))).toBe("2027-01-01")
  expect(validDay("2026-02-29")).toBe(false)
  expect(validDay("2028-02-29")).toBe(true)
})
const day="2026-12-24"
const data={businessDate:day,saleCount:1,totalSen:1500,tenderedSen:2000,changeSen:500}
it("accepts consistent totals and empty days",()=>{
  expect(summary(data,day).totalSen).toBe(1500)
  expect(summary({businessDate:day,saleCount:0,totalSen:0,tenderedSen:0,changeSen:0},day).saleCount).toBe(0)
})
it.each([{businessDate:"2026-12-23"},{changeSen:499},{totalSen:-1},{saleCount:0},{saleCount:1.5},{saleCount:2**54}])("rejects invalid report %j",patch=>{
  expect(()=>summary({...data,...patch},day)).toThrow()
})
it("rejects path segments and query strings in checkout references",()=>{
  expect(validId("checkout-123")).toBe(true)
  for(const bad of ["..","a/b","a?b","a#b","a%20",""])expect(validId(bad)).toBe(false)
})

it("accepts the full API checkout identifier alphabet and length boundary",()=>{
  for(const id of ["_","-","_checkout","-checkout","A".repeat(128)])expect(validId(id)).toBe(true)
  for(const bad of ["", "A".repeat(129),"a/b","a b","a%20"])expect(validId(bad)).toBe(false)
})

it("rejects incomplete manager intent evidence before offering a release",()=>{
  const valid={checkoutId:"_checkout",installationId:"a",revision:"39b21f9b-e723-4daf-b732-e22c9526e10d",cashier:"cashier",shiftId:"shift",preparedAt:"2026-12-24T00:00:00Z",tenderedSen:2000,state:"prepared"}
  expect(checkedIntent(valid,"_checkout","a").state).toBe("prepared")
  for(const patch of [{cashier:undefined},{cashier:"bad/path"},{shiftId:""},{preparedAt:"bad"},{tenderedSen:NaN},{tenderedSen:-1},{revision:"x".repeat(36)},{state:"unknown"},{state:"released"}])
    expect(()=>checkedIntent({...valid,...patch},"_checkout","a")).toThrow()
})

it("compares counted sales in exact sen without treating blank input as zero",()=>{
  expect(cashCheck("",0)).toBe("")
  expect(cashCheck("0",0)).toMatch(/matches/)
  expect(cashCheck("14.99",1500)).toMatch(/^Short by RM0.01/)
  expect(cashCheck("15.01",1500)).toMatch(/^Over by RM0.01/)
  expect(cashCheck("15.001",1500)).toMatch(/^Enter/)
})
