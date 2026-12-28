import {describe,expect,it} from "vitest"
import {formatSen,parseCashToSen,parseStationCash} from "./money"

describe("cash amount parsing",()=>{
  it("accepts ringgit with optional RM and thousands separators",()=>{
    expect(parseStationCash("20,000,000")).toBe(2000000000)
    expect(parseStationCash("21474836.47")).toBe(2147483647)
    expect(parseStationCash("21474836.48")).toBeNull()
    expect(parseCashToSen("20")).toBe(2000)
    expect(parseCashToSen("20.00")).toBe(2000)
    expect(parseCashToSen("RM 19.50")).toBe(1950)
    expect(parseCashToSen("1,234.56")).toBe(123456)
  })

  it("rejects malformed or out-of-range amounts",()=>{
    expect(parseCashToSen("")).toBeNull()
    expect(parseCashToSen("RM")).toBeNull()
    expect(parseCashToSen("-20.00")).toBeNull()
    expect(parseCashToSen("20.999")).toBeNull()
    expect(parseCashToSen("2,000,000,001.00")).toBeNull()
  })
})

describe("cash amount formatting",()=>{
  it("always shows two sen digits",()=>{
    expect(formatSen(2000)).toBe("RM20.00")
    expect(formatSen(1500)).toBe("RM15.00")
    expect(formatSen(5)).toBe("RM0.05")
    expect(formatSen(123456)).toBe("RM1,234.56")
  })
})
