import {handoff} from "./staff-entry"
import "./manager.css"
import {createCashierApi} from "./api"
import {checkedDrawer,checkedHistory,drawerEvent} from "./drawer"
import {SHIFT_ID} from "./types"
import {parseStationCash,formatSen} from "./money"
import {cashCheck,businessDay,checkedIntent,summary,validDay,validId} from "./review"
import {managerMode} from "./manager-mode"

const el=(id:string)=>document.getElementById(id)!
const input=(id:string)=>el(id) as HTMLInputElement
const day=input("day")
const message=el("message")
const result=el("result")
const api=createCashierApi()
const installation=import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim()
const mode=managerMode(import.meta.env.VITE_TAUKEI_MANAGER_MODE)
if(!mode){
  document.body.textContent="Manager access locked. Check the manager mode configuration."
  throw new Error("Unsupported manager mode")
}
const readOnly=mode==="read-only"
let bearer=""
let active:AbortController|undefined
let expiry:number|undefined

function applyMode(){
  if(readOnly){
    el("drawer").hidden=true
    el("balance").hidden=true
    el("uncertain").hidden=true
    el("counter-note").hidden=true
    el("expected-label").textContent="Expected receipt ID (optional comparison)"
    return
  }
  el("drawer").hidden=false
  el("counter-note").hidden=false
}
applyMode()

function clearReceipt(){
  result.replaceChildren()
  input("checkout").value=""
  input("expected").value=""
}

function lock(reason=""){
  active?.abort()
  active=undefined
  clearTimeout(expiry)
  bearer=""
  handoff("")
  input("token").value=""
  clearDrawer()
  pendingDrawer()
  input("shift").value=SHIFT_ID
  clearHistory()
  clearReceipt()
  el("updated").textContent=""
  el("balance").hidden=true
  input("counted").value=""
  input("counted").oninput=null
  el("variance").textContent=""
  el("totals").replaceChildren()
  el("scope").textContent="Manager access"
  el("access").hidden=false
  el("workspace").hidden=el("lock").hidden=true
  message.textContent=reason
  busy(false)
}

function busy(value:boolean){
  document.querySelectorAll<HTMLInputElement|HTMLButtonElement|HTMLSelectElement>("main input, main button, main select")
    .forEach(control=>control.disabled=value)
}

function entries(list:HTMLElement, values:Record<string,string>){
  list.replaceChildren()
  for(const [label,value] of Object.entries(values)){
    const group=document.createElement("div")
    const dt=document.createElement("dt")
    const dd=document.createElement("dd")
    dt.textContent=label
    dd.textContent=value
    group.append(dt,dd)
    list.append(group)
  }
}

function offerConfirmation(checkoutId:string,receiptId:string,revision?:string){
  if(readOnly)return
  const form=document.createElement("form")
  const label=document.createElement("label")
  label.textContent=revision?"Stop all tills. Confirm with cashier and customer that no cash was collected. Record evidence without personal details.":"After checking the drawer and customer handover, record how you verified payment. Omit personal details."
  const reason=document.createElement("input")
  reason.required=true
  reason.minLength=8
  reason.maxLength=240
  reason.autocomplete="off"
  label.append(reason)
  const button=document.createElement("button")
  button.textContent=revision?"Confirm no cash and permanently block payment":"Record paid confirmation"
  form.append(label,button)
  result.append(form)
  form.onsubmit=async event=>{
    event.preventDefault()
    if(active||!bearer||!form.isConnected||reason.value.trim().length<8)return
    if(revision && (input("checkout").value.trim()!==checkoutId || input("expected").value.trim() ||
      !window.confirm("Permanently block "+checkoutId+"? Confirm no cash was taken.")))return
    const run=new AbortController()
    active=run
    const timeout=setTimeout(()=>run.abort(),12000)
    busy(true)
    try {
      const response=await fetch(revision?"/api/v1/cash/intents/"+checkoutId+"/release":"/api/v1/cash/confirm",{
        method:"POST",credentials:"omit",redirect:"error",signal:run.signal,
        headers:{Authorization:"Bearer "+bearer,"Content-Type":"application/json"},
        body:JSON.stringify(revision?{installationId:installation,cashCollected:false,revision,reason:reason.value.trim()}:{checkoutId,receiptId,reason:reason.value.trim()}),
      })
      const data=await response.json()
      if(response.status!==201||data.checkoutId!==checkoutId||(revision?data.state!=="released"||data.revision!==revision||data.installationId!==installation:data.receiptId!==receiptId
        ||data.decision!=="confirmed_paid"))throw Error()
      if(active===run)form.replaceWith(revision?"Released. Late payments are blocked. Check the original till.":"Paid confirmation recorded. No money moved. The till still requires its own checks.")
    } catch {
      if(active===run)lock("Confirmation uncertain. Keep the hold and check the audit record.")
    } finally {
      clearTimeout(timeout)
      if(active===run){active=undefined;busy(false)}
    }
  }
}

async function review(action:"refresh"|"export"|"lookup"){
  if(active||!bearer)return
  const date=day.value
  const id=input("checkout").value.trim()
  const expected=input("expected").value.trim()
  result.replaceChildren()
  if(!validDay(date))return lock("Select a valid business date.")
  if(action==="lookup" && (!validId(id)||(expected&&!validId(expected)))){
    message.textContent="Check the reference. Use letters, numbers, underscores or hyphens."
    return
  }
  const run=new AbortController()
  active=run
  const timeout=setTimeout(()=>run.abort(),12000)
  busy(true)
  clearHistory()
  clearDrawer()
  message.textContent="Checking access and sales…"
  el("balance").hidden=true
  input("counted").value=""
  input("counted").oninput=null
  el("variance").textContent=""
  el("totals").replaceChildren()
  el("updated").textContent=""
  async function get(path:string,include=false){
    const response=await fetch("/api/v1/reports/sales"+path+"?businessDate="+date+(include?"&include=transactions":""),{
      headers:{Authorization:"Bearer "+bearer}, credentials:"omit", redirect:"error",
      cache:"no-store",signal:AbortSignal.any([run.signal,AbortSignal.timeout(12000)]),
    })
    if(!response.ok)throw Error("Access or report unavailable")
    return response
  }
  try {
    const site=await api.health(run.signal)
    if(!installation||site.installationId!==installation)throw Error("Wrong installation")
    run.signal.throwIfAborted()
    // This manager/owner-only report also gates lookup. Cashiers can use the
    // normal checkout endpoint for their own receipts outside this screen.
    const checkedAt=new Date().toLocaleTimeString()
    const report=await (await get("",true)).json()
    const totals=summary(report,date)
    run.signal.throwIfAborted()
    const receipt=action==="lookup"?await api.getCheckout(bearer,id,run.signal):null
    let intent:ReturnType<typeof checkedIntent>|undefined
    if(!readOnly&&action==="lookup"&&!receipt&&!expected){
      const response=await fetch("/api/v1/cash/intents/"+id,{credentials:"omit",cache:"no-store",
        redirect:"error",signal:run.signal,headers:{Authorization:"Bearer "+bearer}})
      if(response.status===200){
        intent=checkedIntent(await response.json(),id,installation)
      }else if(response.status!==409)throw Error()
    }
    const csv=action==="export"?await get(".csv"):null
    if(csv&&!csv.headers.get("content-type")?.startsWith("text/csv"))throw Error("Invalid CSV")
    const file=await csv?.blob()
    run.signal.throwIfAborted()
    if(receipt&&!validDay(receipt.businessDate))throw Error("Invalid receipt")
    entries(el("totals"),{
      "Counter sales":formatSen(totals.totalSen),"Transactions":String(totals.saleCount),
      "Cash received":formatSen(totals.tenderedSen),"Change":formatSen(totals.changeSen),
    })
    if(report.transactions===undefined)el("matches").textContent="History unavailable. Use the daily CSV."
    else showHistory(checkedHistory(report.transactions,totals))
    if(!readOnly){
      el("balance").hidden=false
      const count=input("counted")
      let attempt=0
      const recheck=async()=>{
        const current=++attempt
        const valid=()=>count.oninput===recheck&&attempt===current&&day.value===date
        el("variance").textContent="Checking latest sales…"
        try{
          const fresh=summary(await (await get("")).json(),date)
          if(!valid())return
          if(fresh.totalSen!==totals.totalSen||fresh.saleCount!==totals.saleCount){
            count.value=""
            count.oninput=null
            el("variance").textContent="Sales changed. Refresh and recount."
            return
          }
          el("variance").textContent=cashCheck(count.value,fresh.totalSen)
        }catch{
          if(valid())lock("Could not recheck sales. Sign in again.")
        }
      }
      count.oninput=recheck
    }
    el("updated").textContent=(totals.saleCount?"Counter sales for "+date:"No counter sales recorded for "+date)+" · retrieved "+checkedAt
    el("scope").textContent=site.brandName+" · "+installation.toUpperCase()
    el("access").hidden=true
    el("workspace").hidden=el("lock").hidden=false
    if(action==="lookup"){
      if(!readOnly&&intent?.state==="prepared"){
        result.textContent="Pending "+id+" · "+intent.cashier+" · "+intent.shiftId+" · "+intent.preparedAt+" · tender "+formatSen(intent.tenderedSen)
        offerConfirmation(id,"",intent.revision)
      }else if(!readOnly&&intent?.state==="released"){
        result.textContent="No cash release recorded. Late payments blocked."
        if(intent.audit){
          const details=document.createElement("dl")
          entries(details,{"Manager":intent.audit.manager,"Released":intent.audit.releasedAt,"Evidence":intent.audit.reason})
          result.append(details)
        }
      }
      else if(!receipt)result.textContent="Unresolved. No matching receipt is available to this account."
      else {
        result.textContent=expected && receipt.receiptId!==expected
          ?"Unresolved. The receipt ID differs from the saved reference."
          :"Recorded receipt only. This lookup does not clear a hold."
        const list=document.createElement("dl")
        entries(list,{"Receipt ID":receipt.receiptId,"Order":receipt.orderNumber,
          "Business date":receipt.businessDate,"Sale":formatSen(receipt.totalSen),
          "Cash received":formatSen(receipt.tenderedSen),"Change":formatSen(receipt.changeSen)})
        result.append(list)
        if(!readOnly&&expected===receipt.receiptId){
          const response=await fetch("/api/v1/cash/reviews/"+encodeURIComponent(id),{
            credentials:"omit",cache:"no-store",redirect:"error",signal:run.signal,
            headers:{Authorization:"Bearer "+bearer}})
          if(response.status!==200)throw Error()
          const {review}=await response.json()
          run.signal.throwIfAborted()
          if(review===null)offerConfirmation(id,expected)
          else {
            if(review.checkoutId!==id||review.receiptId!==expected||review.installationId!==installation||
               typeof review.manager!=="string"||typeof review.reason!=="string"||
               typeof review.resolvedAt!=="string"||!Number.isFinite(Date.parse(review.resolvedAt)))throw Error()
            const audit=document.createElement("dl")
            entries(audit,{"Confirmed by":review.manager,"Confirmed at":review.resolvedAt,"Evidence":review.reason})
            result.append(audit)
          }
        }
      }
    }
    if(file){
      const link=document.createElement("a")
      link.href=URL.createObjectURL(file)
      link.download="sales-"+installation+"-"+date+".csv"
      link.click()
      setTimeout(()=>URL.revokeObjectURL(link.href),30000)
    }
    message.textContent=""
  } catch {
    if(active===run)lock("Unable to verify this report. Check the installation, connection and manager or owner access.")
  } finally {
    clearTimeout(timeout)
    if(active===run){active=undefined;busy(false)}
  }
}

function clearHistory(){
  input("filter").value=""
  input("filter").oninput=null
  el("history").replaceChildren()
  el("matches").textContent=""
}

function showHistory(rows:ReturnType<typeof checkedHistory>){
  const filter=input("filter")
  const render=()=>{
    const query=filter.value.trim().toLowerCase()
    const matches=rows.filter(row=>row.receiptId.toLowerCase().includes(query)||row.orderNumber.includes(query))
    const history=el("history")
    history.replaceChildren()
    el("matches").textContent=matches.length?`${matches.length} settled · newest first · select for receipt details`:"No matching settled sales."
    for(const row of matches){
      const detail=document.createElement("details")
      const title=document.createElement("summary")
      const time=new Date(row.paidAt).toLocaleTimeString("en-GB",{timeZone:"Asia/Kuala_Lumpur"})
      title.textContent=`#${row.orderNumber} · ${time} · ${formatSen(row.totalSen)} · ${row.receiptId}`
      const list=document.createElement("dl")
      entries(list,{"Receipt ID":row.receiptId,"Cashier":row.cashierId,"Cash received":formatSen(row.tenderedSen),"Change":formatSen(row.changeSen)})
      detail.append(title,list)
      history.append(detail)
    }
  }
  filter.oninput=render
  render()
}

const shift=input("shift")
shift.value=SHIFT_ID
const drawerStatus=el("drawer-status")
const values=el("drawer-values")
const eventForm=el("drawer-event") as HTMLFormElement
const kind=el("kind") as HTMLSelectElement
let drawer:ReturnType<typeof checkedDrawer>|undefined
const recoveryKey=`drawer-pending:${installation}`
const reconcile=el("reconcile-drawer")
function pendingDrawer():boolean{
  // Read-only mode leaves pre-existing legacy recovery evidence untouched.
  if(readOnly)return false
  reconcile.hidden=true
  try{
    const raw=localStorage.getItem(recoveryKey)
    el("uncertain").hidden=!raw
    if(!raw)return false
    const pending=JSON.parse(raw)
    el("reference").textContent=pending.eventId
    reconcile.hidden=!bearer||!drawer||drawer.shiftId!==pending.shiftId
  }catch{
    el("uncertain").hidden=false
    el("reference").textContent="Storage unavailable. Drawer writes blocked."
  }
  return true
}
pendingDrawer()
reconcile.onclick=()=>{
  if(readOnly)return
  const shown=el("reference").textContent
  if(active||!drawer||!bearer||!pendingDrawer()||reconcile.hidden||shown!==el("reference").textContent)return
  if(!window.confirm("Verified the event ID against the authoritative ledger and counted the cash?"))return
  try{
    const pending=JSON.parse(localStorage.getItem(recoveryKey)??"null")
    if(pending?.eventId!==shown||pending.shiftId!==drawer.shiftId)return
    localStorage.removeItem(recoveryKey)
  }catch{lock("Cannot clear the drawer reference. Check browser storage.");return}
  pendingDrawer()
  void checkDrawer()
}
function clearDrawer(){
  reconcile.hidden=true
  drawer=undefined
  eventForm.reset()
  values.replaceChildren()
  values.hidden=eventForm.hidden=true
  drawerStatus.textContent=el("preview").textContent=""
}
shift.oninput=clearDrawer
el("load-drawer").onsubmit=e=>{e.preventDefault();if(readOnly)return;void checkDrawer()}
eventForm.oninput=()=>{
  if(readOnly||!drawer)return
  const value=parseStationCash(input("amount").value)
  const float=parseStationCash(input("float").value)
  let hint=""
  if(float!==drawer.openingSen)hint="Opening float does not match. Stop and investigate before continuing."
  else if(kind.value==="count")hint=value===null?"Count all cash including float. Stop sales before closing.":value===drawer.expectedSen?"Balanced. Closing ends the shift.":`Variance ${formatSen(value-drawer.expectedSen)}. Recount first. Closing will place the drawer on hold.`
  else if(kind.value)hint="Record only a physical transfer, not a sale or an opening balance."
  el("preview").textContent=hint
}
eventForm.onsubmit=e=>{
  e.preventDefault()
  if(readOnly||active||!drawer||!bearer)return
  try{
    const event=drawerEvent(drawer,input("float").value,input("amount").value,kind.value,input("note").value)
    const action=event.kind==="count"?`Stop all tills. Permanently close with ${formatSen(event.amountSen)} counted and ${formatSen(event.amountSen-drawer.expectedSen)} variance? A difference creates a hold.`:`Record ${formatSen(event.amountSen)} physical movement?`
    if(window.confirm(drawer.shiftId+" · "+action))void checkDrawer(event)
  }catch(error){el("preview").textContent=error instanceof Error?error.message:"Check drawer details."}
}

async function checkDrawer(event?:ReturnType<typeof drawerEvent>){
  if(readOnly||active||!bearer||!installation)return
  const id=shift.value.trim()
  const before=drawer
  clearDrawer()
  if(!validId(id)||event&&before?.shiftId!==id){drawerStatus.textContent="Check the shift ID.";return}
  const run=new AbortController()
  active=run
  const timeout=setTimeout(()=>run.abort(),12000)
  busy(true)
  drawerStatus.textContent="Checking drawer…"
  let writeDispatched=false
  let writeValidated=false
  const clearPending=()=>{
    if(event&&JSON.parse(localStorage.getItem(recoveryKey)??"null")?.eventId===event.eventId)localStorage.removeItem(recoveryKey)
  }
  try{
    const request=async(write?:typeof event)=>{
      const options:RequestInit={
        credentials:"omit",cache:"no-store",redirect:"error",signal:run.signal,
        method:write?"POST":"GET",body:write?JSON.stringify(write):undefined,
        headers:{Authorization:"Bearer "+bearer,...(write?{"Content-Type":"application/json"}:{})},
      }
      // The write is uncertain only once fetch may have sent it to the server.
      run.signal.throwIfAborted()
      if(write)writeDispatched=true
      const response=await fetch("/api/v1/cash/drawer/"+id,options)
      run.signal.throwIfAborted()
      if(write&&[400,401,403,404,409,422].includes(response.status))clearPending()
      if(response.status===401||response.status===403){lock("Drawer access denied. Sign in again.");return}
      if(response.status===409){drawerStatus.textContent="Drawer conflict. Check shift, pending payments and latest sales. Reload the drawer and recount.";return}
      if(write&&[400,404,422].includes(response.status)){drawerStatus.textContent="Drawer event rejected. Check the shift and event details, then reload.";return}
      if(response.status===404&&!write){drawerStatus.textContent="Drawer rehearsal unavailable on this installation.";return}
      if(response.status!==(write?201:200))throw Error()
      const data=await response.json()
      run.signal.throwIfAborted()
      return checkedDrawer(data,installation,id)
    }
    if(event){
      if(pendingDrawer())return
      const record=JSON.stringify({shiftId:id,eventId:event.eventId})
      localStorage.setItem(recoveryKey,record)
      if(localStorage.getItem(recoveryKey)!==record)throw Error("storage")
      const saved=await request(event)
      if(!saved)return
      if(!before||saved.eventId!==event.eventId||saved.observed!==event.observed||
        (event.kind==="count"?saved.countedSen!==event.amountSen:saved.state!=="open"||saved.movementSen!==before.movementSen+event.amountSen))throw Error()
      clearPending()
      writeValidated=true
    }
    // A movement receipt carries the old revision. Never reuse it for the next operation.
    run.signal.throwIfAborted()
    const current=await request()
    if(!current||active!==run)return
    drawer=current
    entries(values,{"Opening float":formatSen(current.openingSen),"Counter":formatSen(current.counterSen),"Web":formatSen(current.webSen),"Net movements":formatSen(current.movementSen),"Expected cash":formatSen(current.expectedSen),
      ...(current.state==="open"?{}:{"Counted":formatSen(current.countedSen),"Variance":formatSen(current.varianceSen)})})
    values.hidden=false
    eventForm.hidden=pendingDrawer()||current.state!=="open"
    drawerStatus.textContent=current.state==="open"?(event?"Movement recorded. ":"")+"Shift open. Count all cash including float for final close.":current.state==="hold"?"Shift closed · variance on hold. Preserve evidence for independent manager and owner review.":"Shift closed · "+current.state
  }catch{
    if(active===run)lock(event&&!writeDispatched?"Drawer event not sent. Browser storage unavailable. Sign in and reload before trying again.":event&&!writeValidated?"Drawer outcome uncertain. Do not repeat. Check the drawer and event record: "+event.eventId:writeValidated?"Drawer event recorded, but the latest drawer could not be loaded. Sign in and reload.":"Cannot verify drawer. Sign in again.")
  }finally{
    clearTimeout(timeout)
    if(active===run){active=undefined;busy(false)}
  }
}

handoff("")
el("login").onsubmit=event=>{
  event.preventDefault()
  if(active)return
  bearer=input("token").value.trim()
  input("token").value=""
  if(!bearer)return
  handoff("Sign out before switching roles.")
  expiry=window.setTimeout(()=>lock("Session ended. Sign in again."),5*60*1000)
  day.value=businessDay(new Date())
  void review("refresh")
}
el("search").onsubmit=event=>{event.preventDefault();void review("lookup")}
el("search").oninput=()=>result.replaceChildren()
el("lock").onclick=()=>lock()
el("refresh").onclick=()=>void review("refresh")
el("export").onclick=()=>void review("export")
day.onchange=()=>{clearReceipt();void review("refresh")}
window.addEventListener("pagehide",()=>lock())
document.addEventListener("visibilitychange",()=>{if(document.hidden)lock()})
