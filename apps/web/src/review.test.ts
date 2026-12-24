import {expect,it} from "vitest"
import {businessDay,summary,validDay,validId} from "./review"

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
