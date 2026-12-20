import {readFileSync} from "node:fs"
import {describe,expect,it} from "vitest"
import {
  APPROVED_SYNTHETIC_TARGETS,
  approvedInstallationForTarget,
  approvedProxyTarget,
  validateProxyEnvironment,
} from "../vite.config"

describe("synthetic API target policy",()=>{
  it("allows only the explicit site A and site B synthetic targets",()=>{
    expect(APPROVED_SYNTHETIC_TARGETS).toEqual({
      "http://127.0.0.1:3101":"a",
      "http://127.0.0.1:3102":"b",
    })
    expect(approvedProxyTarget("http://127.0.0.1:3101")).toBe("http://127.0.0.1:3101")
    expect(approvedProxyTarget("http://127.0.0.1:3102")).toBe("http://127.0.0.1:3102")
    expect(approvedInstallationForTarget("http://127.0.0.1:3101")).toBe("a")
    expect(approvedInstallationForTarget("http://127.0.0.1:3102")).toBe("b")
    expect(validateProxyEnvironment("http://127.0.0.1:3101","a")).toEqual({
      target:"http://127.0.0.1:3101",
      installation:"a",
    })
    expect(validateProxyEnvironment("http://127.0.0.1:3102","b")).toEqual({
      target:"http://127.0.0.1:3102",
      installation:"b",
    })
  })

  it("requires an explicit approved origin without embedded credentials or paths",()=>{
    expect(()=>approvedProxyTarget(undefined)).toThrow(/required/)
    expect(()=>approvedProxyTarget("")).toThrow(/required/)
    expect(()=>approvedProxyTarget("not a url")).toThrow(/valid URL/)
    expect(()=>approvedProxyTarget("http://127.0.0.1:3103")).toThrow(/unapproved/)
    expect(()=>approvedProxyTarget("http://localhost:3101")).toThrow(/unapproved/)
    expect(()=>approvedProxyTarget("https://127.0.0.1:3101")).toThrow(/origin-only/)
    expect(()=>approvedProxyTarget("http://user:pass@127.0.0.1:3101")).toThrow(/origin-only/)
    expect(()=>approvedProxyTarget("http://127.0.0.1:3101/api")).toThrow(/origin-only/)
    expect(()=>approvedProxyTarget("http://127.0.0.1:3101/?next=http://evil.test")).toThrow(/origin-only/)
    expect(()=>approvedInstallationForTarget("http://127.0.0.1:3103")).toThrow(/No approved/)
  })

  it("requires the installation pin to match the approved target",()=>{
    expect(()=>validateProxyEnvironment("http://127.0.0.1:3101",undefined)).toThrow(/installation.*required/i)
    expect(()=>validateProxyEnvironment("http://127.0.0.1:3101"," ")).toThrow(/installation.*required/i)
    expect(()=>validateProxyEnvironment("http://127.0.0.1:3101","b")).toThrow(/only approved for installation "a"/)
    expect(()=>validateProxyEnvironment("http://127.0.0.1:3102","a")).toThrow(/only approved for installation "b"/)
    expect(()=>validateProxyEnvironment("http://127.0.0.1:3103","a")).toThrow(/unapproved/)
  })
})

describe("cashier HTML before JavaScript binds",()=>{
  it("keeps the staff-token form hidden and inert so native submit cannot leak the token",()=>{
    const html=readFileSync(new URL("../index.html",import.meta.url),"utf8")
    const form=html.match(/<form\b[^>]*\bid="session-form"[^>]*>/)
    expect(form).not.toBeNull()
    expect(form?.[0]).toMatch(/\bhidden\b/)
    expect(form?.[0]).toMatch(/\binert\b/)
    expect(form?.[0]).toContain('aria-hidden="true"')
  })
})
