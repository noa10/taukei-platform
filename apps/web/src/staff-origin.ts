// A staff bundle is tied to one HTTPS authority. Guest pages must never load it.
export function acceptsStaffOrigin(site:string|undefined,host:string|undefined,origin:string):boolean {
  if(!host && (!site || site==="a" || site==="b"))return /^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin)
  return !!site && /^[a-z][a-z0-9-]{2,31}$/.test(site) && !site.includes("synthetic")
    && !!host && host.length<=253 && /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host)
    && origin==="https://"+host
}
