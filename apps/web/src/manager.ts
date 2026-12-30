import {handoff} from "./staff-entry"
import "./manager.css"
import {createCashierApi} from "./api"
import {formatSen} from "./money"
import {cashCheck,businessDay,checkedIntent,summary,validDay,validId} from "./review"

const el=(id:string)=>document.getElementById(id)!
const input=(id:string)=>el(id) as HTMLInputElement
const day=input("day")
const message=el("message")
const result=el("result")
const api=createCashierApi()
const installation=import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim()
let bearer=""
let active:AbortController|undefined
let expiry:number|undefined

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
  document.querySelectorAll<HTMLInputElement|HTMLButtonElement>("main input, main button")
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
  message.textContent="Checking access and sales…"
  el("balance").hidden=true
  input("counted").value=""
  input("counted").oninput=null
  el("variance").textContent=""
  el("totals").replaceChildren()
  el("updated").textContent=""
  async function get(path:string){
    const response=await fetch("/api/v1/reports/sales"+path+"?businessDate="+date,{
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
    const totals=summary(await (await get("")).json(),date)
    run.signal.throwIfAborted()
    const receipt=action==="lookup"?await api.getCheckout(bearer,id,run.signal):null
    let intent:ReturnType<typeof checkedIntent>|undefined
    if(action==="lookup"&&!receipt&&!expected){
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
      "Total sales":formatSen(totals.totalSen),"Transactions":String(totals.saleCount),
      "Cash received":formatSen(totals.tenderedSen),"Change":formatSen(totals.changeSen),
    })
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
    el("updated").textContent=(totals.saleCount?"Sales for "+date:"No sales recorded for "+date)+" · retrieved "+checkedAt
    el("scope").textContent=site.brandName+" · "+installation.toUpperCase()
    el("access").hidden=true
    el("workspace").hidden=el("lock").hidden=false
    if(action==="lookup"){
      if(intent?.state==="prepared"){
        result.textContent="Pending "+id+" · "+intent.cashier+" · "+intent.shiftId+" · "+intent.preparedAt+" · tender "+formatSen(intent.tenderedSen)
        offerConfirmation(id,"",intent.revision)
      }else if(intent?.state==="released"){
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
        if(expected===receipt.receiptId){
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
