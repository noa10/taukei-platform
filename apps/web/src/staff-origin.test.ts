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

it("allows only the exact synthetic test authority when a test binding is supplied",()=>{
  const binding={site:"bakaris-synthetic",host:"pos.bakaris-synthetic.test"}
  const origin="https://"+binding.host
  expect(acceptsStaffOrigin(binding.site,binding.host,origin,binding)).toBe(true)
  expect(acceptsStaffOrigin(binding.site,binding.host,origin)).toBe(false)
  for(const other of ["http://"+binding.host,"https://pos.bakaris-synthetic.test:8443","https://evil.example.org","null"])
    expect(acceptsStaffOrigin(binding.site,binding.host,other,binding)).toBe(false)
  for(const [site,host] of [["central",binding.host],["bakaris-synthetic","pos.example.org"],["other","pos.bakaris-synthetic.test"]])
    expect(acceptsStaffOrigin(site,host,"https://"+host,binding)).toBe(false)
})
