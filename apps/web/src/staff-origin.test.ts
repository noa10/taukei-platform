import {expect,it} from "vitest"
import {acceptsStaffOrigin} from "./staff-origin"

it("binds staff pages to a single secure origin",()=>{
  const host="pos.example.org"
  expect(acceptsStaffOrigin("central",host,"https://"+host)).toBe(true)
  for(const origin of ["http://"+host,"https://guest.example.org","https://"+host+".evil.org","https://"+host+":8443","null"])
    expect(acceptsStaffOrigin("central",host,origin)).toBe(false)
  for(const site of [undefined,"a","b","synthetic-test"])
    expect(acceptsStaffOrigin(site,host,"https://"+host)).toBe(false)
  expect(acceptsStaffOrigin("a",undefined,"http://127.0.0.1:5173")).toBe(true)
  expect(acceptsStaffOrigin("central",undefined,"http://127.0.0.1:5173")).toBe(false)
})
