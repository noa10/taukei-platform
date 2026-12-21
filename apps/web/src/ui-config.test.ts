import {createHash} from "node:crypto"
import {existsSync,readFileSync} from "node:fs"
import {describe,expect,it} from "vitest"
import {
  APPROVED_SYNTHETIC_TARGETS,
  approvedInstallationForTarget,
  approvedProxyTarget,
  validateProxyEnvironment,
} from "../vite.config"
import viteConfig from "../vite.config"

type ResolvedConfig={
  server?:{proxy?:Record<string,{target?:string;changeOrigin?:boolean}>}
  preview?:{proxy?:Record<string,{target?:string;changeOrigin?:boolean}>}
}

function resolveConfig(env:{command:"build"|"serve";mode:string}):ResolvedConfig {
  return (viteConfig as unknown as (input:{command:"build"|"serve";mode:string})=>ResolvedConfig)(env)
}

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

  it("redacts rejected URLs and credentials from configuration errors",()=>{
    const cases=[
      "http://user:topsecret@example.invalid/api?token=also-secret",
      "https://private-host.invalid:3101/secret-path?key=hidden-value",
      "not a url secret-token",
    ]
    for(const rejected of cases){
      let message=""
      try {
        approvedProxyTarget(rejected)
      }catch(error){
        message=error instanceof Error?error.message:String(error)
      }
      expect(message.length).toBeGreaterThan(0)
      for(const secret of ["topsecret","also-secret","private-host.invalid","secret-path","hidden-value","secret-token"]){
        expect(message).not.toContain(secret)
      }
    }
  })

  it("validates every serving command including test mode and installs no proxy for builds",()=>{
    const savedTarget=process.env.TAUKEI_API_TARGET
    const savedInstallation=process.env.VITE_TAUKEI_INSTALLATION_ID
    const restore=()=>{
      if(savedTarget===undefined)delete process.env.TAUKEI_API_TARGET
      else process.env.TAUKEI_API_TARGET=savedTarget
      if(savedInstallation===undefined)delete process.env.VITE_TAUKEI_INSTALLATION_ID
      else process.env.VITE_TAUKEI_INSTALLATION_ID=savedInstallation
    }
    try {
      delete process.env.TAUKEI_API_TARGET
      delete process.env.VITE_TAUKEI_INSTALLATION_ID
      expect(()=>resolveConfig({command:"serve",mode:"test"})).toThrow(/TAUKEI_API_TARGET is required/)
      process.env.TAUKEI_API_TARGET="http://127.0.0.1:3102"
      process.env.VITE_TAUKEI_INSTALLATION_ID="a"
      expect(()=>resolveConfig({command:"serve",mode:"test"})).toThrow(/only approved for installation "b"/)
      process.env.VITE_TAUKEI_INSTALLATION_ID="b"
      const served=resolveConfig({command:"serve",mode:"test"})
      expect(served.server?.proxy?.["/api"]?.target).toBe("http://127.0.0.1:3102")
      expect(served.server?.proxy?.["/api"]?.changeOrigin).toBe(true)
      expect(served.preview?.proxy?.["/api"]?.target).toBe("http://127.0.0.1:3102")
      expect(served.preview?.proxy?.["/api"]?.changeOrigin).toBe(true)

      delete process.env.TAUKEI_API_TARGET
      delete process.env.VITE_TAUKEI_INSTALLATION_ID
      const built=resolveConfig({command:"build",mode:"production"})
      expect(built.server).toBeUndefined()
      expect(built.preview).toBeUndefined()
    }finally{
      restore()
    }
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

  it("disables Pay and makes the cash form inert until JavaScript binds",()=>{
    const html=readFileSync(new URL("../index.html",import.meta.url),"utf8")
    const form=html.match(/<form\b[^>]*\bid="cash-form"[^>]*>/)
    expect(form).not.toBeNull()
    expect(form?.[0]).toMatch(/\binert\b/)
    expect(form?.[0]).toContain('aria-hidden="true"')
    const pay=html.match(/<button\b[^>]*\bid="pay-btn"[^>]*>/)
    expect(pay).not.toBeNull()
    expect(pay?.[0]).toMatch(/\bdisabled\b/)
    const stamp=html.match(/<[a-z]+\b[^>]*\bid="state-stamp"[^>]*>/)
    expect(stamp?.[0]).toContain('data-tone="pending"')
  })
})

describe("Tauke POS design language",()=>{
  const sha256=(path:string):string=>createHash("sha256").update(readFileSync(new URL(path,import.meta.url))).digest("hex")
  const sha256Text=(path:string):string=>createHash("sha256").update(readFileSync(new URL(path,import.meta.url),"utf8").replaceAll("\r\n","\n")).digest("hex")

  it("keeps the shared POS stylesheet identical to the approved Tauke source",()=>{
    // Compare the LF text from noa10/taukei@44881f1 across Git checkout modes.
    const css=readFileSync(new URL("./tauke-pos.css",import.meta.url),"utf8").replaceAll("\r\n","\n")
    expect(createHash("sha256").update(css).digest("hex")).toBe("25b66ff8da393288c0474bf58bad9427c7e81e004f48d702b212fa9123b4aa10")
  })

  it("bundles the approved fonts, licenses, wordmark and receipt icon unchanged",()=>{
    expect(sha256("./fonts/dm-sans.woff2")).toBe("69c58d814c4a5f3e2f49e25b43e097bd52a47e14b96f82b1d7ed46630a8a6392")
    expect(sha256("./fonts/fraunces.woff2")).toBe("47b122e30c76e38f51a28b2efc10e0d6545f53fe1d072e682cd394c3ba7084b7")
    expect(sha256Text("../public/tauke-receipt-logo.svg")).toBe("feb415f5bf34fed91033ca215ec611674cf3c3a9f3e54c5900bd0ab8bc5a78c5")
    expect(sha256Text("../public/tauke-receipt-icon.svg")).toBe("c3a813233e2619e87759aa1e652ad9369a48d755db70aaf1198a924e7eb898e4")
    expect(existsSync(new URL("../public/licenses/DM-Sans.txt",import.meta.url))).toBe(true)
    expect(existsSync(new URL("../public/licenses/Fraunces.txt",import.meta.url))).toBe(true)
  })

  it("loads the shared components and fonts before the till-specific layout",()=>{
    const css=readFileSync(new URL("./styles.css",import.meta.url),"utf8")
    expect(css).toMatch(/^@import "\.\/tauke-pos\.css";/)
    expect(css).toContain("font-family: Fraunces")
    expect(css).toContain('font-family: "DM Sans"')
    expect(css).toContain('url("./fonts/fraunces.woff2")')
    expect(css).toContain('url("./fonts/dm-sans.woff2")')
    for(const oldColor of ["#153c2d","#f1e7d3","#cf4c2a","#e7b449","#211d15"]){
      expect(css.toLowerCase()).not.toContain(oldColor)
    }
  })

  it("uses the approved wordmark and shared register controls in the cashier",()=>{
    const html=readFileSync(new URL("../index.html",import.meta.url),"utf8")
    expect(html).toContain('src="/tauke-receipt-logo.svg" alt="Tauke"')
    expect(html).toContain('<link rel="icon" type="image/svg+xml" href="/tauke-receipt-icon.svg">')
    expect(html).toContain('<meta name="theme-color" content="#faf7ed">')
    expect(html).not.toContain("brand-seal")
    expect(html).not.toContain("Warung till")
    expect(html).toMatch(/<button\b[^>]*\bid="pay-btn"[^>]*class="pos-button pos-primary"[^>]*>/)
    expect(html).toMatch(/<div\b[^>]*\bid="receipt-paper"[^>]*class="receipt-paper pos-ticket"[^>]*>/)
  })
})
