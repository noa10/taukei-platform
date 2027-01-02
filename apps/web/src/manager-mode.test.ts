import {expect,it} from "vitest"
import {managerMode} from "./manager-mode"

it("keeps legacy manager mode only when unset and enables read-only explicitly",()=>{
  expect(managerMode(undefined)).toBe("legacy")
  expect(managerMode("legacy")).toBe("legacy")
  expect(managerMode(" read-only ")).toBe("read-only")
  for(const bad of ["","  ","readonly","READ-ONLY","synthetic","true"])expect(managerMode(bad)).toBeNull()
})
