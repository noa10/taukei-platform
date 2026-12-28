// Read the capability once from the fragment. Keep it out of URLs, logs and storage.
export const guestPage = `<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Table menu · Taukei</title>
<style>
body{margin:0;background:#faf7ed;color:#092718;font:1.1rem/1.5 system-ui}
main{max-width:38rem;margin:auto;padding:clamp(20px,6vw,48px)}
b{letter-spacing:.12em;color:#005a35;font-size:.8rem}
h1{font:700 2.4rem Georgia;margin:.6em 0 .2em;overflow-wrap:anywhere}
p{margin:.25em 0 1.5em}article{border-top:1px solid #ccd4c4;padding:1em 0;display:flex;gap:1rem;justify-content:space-between;overflow-wrap:anywhere}
strong{white-space:nowrap;font-variant-numeric:tabular-nums}
</style>
<main><b>TAUKEI</b><h1>Table menu</h1><p role="status">Checking your table…</p><section></section></main>
<script src="/menu.js"></script></html>`;

export const guestScript = `
(async()=>{
  const token=location.hash.slice(1)
  history.replaceState(null,"","/")
  const message=document.querySelector("p")
  const list=document.querySelector("section")
  const clear=()=>{
    document.querySelector("h1").textContent="Table menu"
    list.replaceChildren()
    message.textContent="Scan the current table code to view this menu."
  }
  const controller=new AbortController()
  addEventListener("pagehide",()=>{controller.abort();clear()})
  try {
    if(location.protocol!=="https:"||!/^[a-f0-9]{64}$/.test(token))return clear()
    const response=await fetch("/menu",{method:"POST",body:"",credentials:"omit",
      redirect:"error",cache:"no-store",signal:controller.signal,headers:{"X-Table-Session":token}})
    if(!response.ok)return clear()
    const menu=await response.json()
    if(controller.signal.aborted)return clear()
    document.querySelector("h1").textContent=menu.outlet
    message.textContent="Table "+menu.table+" · "+(menu.items.length?"Base prices · Order with staff":"No items available")
    for(const item of menu.items){
      const line=document.createElement("article")
      line.textContent=item.name
      const price=document.createElement("strong")
      price.textContent="RM "+(item.priceSen/100).toFixed(2)
      line.append(price)
      list.append(line)
    }
    setTimeout(clear,60000)
  } catch {clear()}
})()
`;
