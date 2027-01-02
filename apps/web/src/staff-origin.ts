// A staff bundle is tied to one HTTPS authority. Guest pages must never load it.
export interface SyntheticStaffBinding {
  readonly site:string
  readonly host:string
}

export function acceptsStaffOrigin(
  site:string|undefined,
  host:string|undefined,
  origin:string,
  testSynthetic?:SyntheticStaffBinding,
):boolean {
  // Test-only build wiring supplies the exact synthetic authority at compile
  // time. Ordinary and production bundles pass no binding and keep the guard.
  if(testSynthetic&&site===testSynthetic.site&&host===testSynthetic.host
    &&origin==="https://"+testSynthetic.host)return true
  if(!host && (!site || site==="a" || site==="b"))return /^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin)
  return !!site && /^[a-z][a-z0-9-]{2,31}$/.test(site) && !site.includes("synthetic")
    && !!host && host.length<=253 && /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host)
    && !host.includes("synthetic")
    && origin==="https://"+host
}
