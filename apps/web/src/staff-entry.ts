import {acceptsStaffOrigin} from "./staff-origin"
import "./shift-nav.css"

const testSynthetic=typeof __TAUKEI_TEST_SYNTHETIC_STAFF__!=="undefined"&&__TAUKEI_TEST_SYNTHETIC_STAFF__
  ?{site:__TAUKEI_TEST_SYNTHETIC_SITE__,host:__TAUKEI_TEST_SYNTHETIC_HOST__}:undefined
if(!acceptsStaffOrigin(import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim(),
  import.meta.env.VITE_TAUKEI_STAFF_HOST?.trim(),window.location.origin,testSynthetic)){
  document.body.textContent="Staff access locked. Check the installation and staff address."
  throw new Error("Unexpected staff origin")
}

const installation=import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim()
const handoffLinks=new Map<HTMLAnchorElement,string>()
const manager=document.querySelector<HTMLAnchorElement>("#manager-sales")
if(manager)handoffLinks.set(manager,"/manager.html")
const notice=document.createElement("small")
notice.setAttribute("role","status")
export function handoff(reason:string){
  for(const [anchor,path] of handoffLinks){
    anchor.hidden=Boolean(reason)
    if(reason)anchor.removeAttribute("href")
    else anchor.href=path
  }
  notice.hidden=!reason
  if(notice.textContent!==reason)notice.textContent=reason
}
const guide=document.getElementById("shift-guide")
if(installation==="a"||installation==="b"){
  const bar=document.createElement(guide ? "div" : "nav")
  bar.className="shift-nav"
  if(!guide)bar.setAttribute("aria-label","Practice shift")
  const label=document.createElement("span")
  label.textContent=`Synthetic · Site ${installation.toUpperCase()}`
  bar.append(label)
  function link(path:string,label:string){
    const anchor=document.createElement("a")
    handoffLinks.set(anchor,path)
    anchor.textContent=label
    anchor.rel="noreferrer"
    bar.append(anchor)
  }
  if(guide)guide.hidden=false
  else {
    link("/shift.html","Shift guide")
    if(location.pathname==="/"||location.pathname==="/index.html")link("/kitchen.html","Next · Kitchen →")
    if(location.pathname==="/kitchen.html")link("/manager.html","Next · Manager →")
  }
  const step = location.pathname === "/" || location.pathname === "/index.html" ? "01 · Cashier"
    : location.pathname === "/kitchen.html" ? "02 · Kitchen"
    : location.pathname === "/manager.html" ? "03 · Manager" : null
  if(step){
    const current=document.createElement("strong")
    current.setAttribute("aria-current","step")
    current.textContent=step
    label.after(current)
  }
  if(step)bar.append(notice)
  document.body.prepend(bar)
  const checkoutSkip=document.querySelector(".skip-link")
  if(checkoutSkip)bar.before(checkoutSkip)
  else if(document.getElementById("role-main")){
    const skip=document.createElement("a")
    skip.className="role-skip"
    skip.href="#role-main"
    skip.textContent="Skip to workspace"
    bar.before(skip)
  }
}else if(guide){
  document.body.textContent="The shift guide requires a local synthetic installation."
}

handoff(document.querySelector(".shift-nav [aria-current=step]")||manager ? "Checking access…" : "")
