import "./staff-entry"
import "./station.css"
import {formatSen,parseStationCash} from "./money"
import {
  beginOpeningIntent,clearOpeningIntentExact,inspectOpeningJournal,openingRequest,
  parseOpeningOutcome,parseOpeningScope,sameOpeningIntent,scopeMatchesIntent,
  type OpeningIntentRecord,type OpeningJournalState,
} from "./station-opening"

import {estimateTicket,maxLines,maxModifiers,maxQuantity,verifiedLines,type Product,type Line} from "./station-quote"
const el=(id:string)=>document.getElementById(id)!
const input=(id:string)=>el(id) as HTMLInputElement
const site=import.meta.env.VITE_TAUKEI_INSTALLATION_ID
const quote=el("quote") as HTMLButtonElement
const connect=el("connect") as HTMLButtonElement
let bearer="", shift="", requestId="", epoch=0
let products:Product[]=[], cart:Line[]=[]
let category="", editing:Line|null=null
let expiry:number|undefined
let total=0, deadline=0
const recoveryKey="taukei.quote."+site
const recover=el("recover") as HTMLButtonElement
const lab=import.meta.env.VITE_TAUKEI_CASH_LAB==="synthetic"
const practice=el("practice") as HTMLButtonElement
const pendingKey=recoveryKey+".pending"
const amountsKey=pendingKey+".amounts"
const openingOptions=el("openingOptions") as HTMLFieldSetElement
const openShift=input("openShift")
const opening=input("opening")
const openingKey="taukei.opening."+site
const openingRecoveryButton=document.createElement("button")
openingRecoveryButton.type="button"
openingRecoveryButton.className="pos-button"
openingRecoveryButton.textContent="Recover practice opening"
openingRecoveryButton.hidden=true
el("notice").before(openingRecoveryButton)
let openingReturnShift=""
// Recovery always checks first; reconciliation is only armed by an explicit click.
let openingAction:"lookup"|"reconcile"="lookup"
// Set only after an exact authenticated lookup fails closed for the stored
// intent; reconciliation is never automatic and requires an explicit click.
let openingLookupUnresolved:string|undefined
const openingReconcileButton=document.createElement("button")
openingReconcileButton.type="button"
openingReconcileButton.className="pos-button"
openingReconcileButton.textContent="Reconcile unconfirmed opening"
openingReconcileButton.hidden=true
openingRecoveryButton.after(openingReconcileButton)
// A corrupt, legacy or inaccessible record also blocks entry: it may represent an unresolved opening.
function journalState():OpeningJournalState{
  try{return inspectOpeningJournal(localStorage,openingKey,site)}catch{return {state:"unreadable"}}
}
function journalHeld():boolean{
  return journalState().state!=="absent"
}
function sameJournalRecord(left:OpeningJournalState,right:OpeningJournalState):boolean{
  if(left.state==="pending"&&right.state==="pending")return left.raw===right.raw&&sameOpeningIntent(left.record,right.record)
  return left.state==="absent"&&right.state==="absent"
}
// Unreadable or incomplete sale storage also forbids a new opening.
function saleHeld():boolean{
  try{return !!(sessionStorage.getItem(recoveryKey)||sessionStorage.getItem(pendingKey)||sessionStorage.getItem(amountsKey))}
  catch{return true}
}
const busyNotice="Another station tab is busy. Retry when it finishes."
async function stationOperation(action:()=>Promise<void>,allowOpening=false){
  if(!navigator.locks){
    if(!el("login").hidden)connect.disabled=false
    el("notice").textContent="Station coordination unavailable. Hold for review."
    return
  }
  try{
    await navigator.locks.request("taukei.station."+site,{ifAvailable:true},async lock=>{
      if(!lock){
        if(!el("login").hidden)connect.disabled=false
        el("notice").textContent=busyNotice
        return
      }
      if(!allowOpening&&journalHeld()){
        el("notice").textContent="Practice opening pending in another tab. Recover it to continue."
        updateOpeningAction()
        return
      }
      if(el("notice").textContent===busyNotice)el("notice").textContent=""
      await action()
    })
  }catch{
    if(!el("login").hidden)connect.disabled=false
    el("notice").textContent="Station coordination unavailable. Hold for review."
  }
}
function showOpeningRecovery(message?:string){
  const journal=journalState()
  if(journal.state==="absent"){
    if(message)el("notice").textContent=message
    updateOpeningAction()
    return
  }
  openingOptions.hidden=false
  openingOptions.disabled=true
  input("shift").disabled=true
  openShift.checked=true
  el("openingLabel").hidden=false
  connect.textContent="Check saved practice opening"
  if(journal.state==="pending"){
    input("shift").value=journal.record.shiftId
    opening.value=(journal.record.openingSen/100).toFixed(2)
    if(!lab){
      connect.disabled=true
      el("notice").textContent=message??"Saved practice opening requires the practice station. Hold for review before continuing."
    }else{
      connect.disabled=false
      if(openingAction==="reconcile")connect.textContent="Reconcile practice opening"
      el("notice").textContent=message??(openingAction==="reconcile"
        ?"Reconcile records this saved opening as not opened if no shift exists. Re-enter your token to confirm."
        :openingLookupUnresolved===journal.raw
          ?"Practice opening is still unconfirmed. Re-enter your token to check again, or explicitly reconcile the original intent."
          :"Practice opening unconfirmed. Re-enter your token to check the saved opening and float.")
    }
  }else if(journal.state==="legacy"){
    input("shift").value=journal.shiftId
    opening.value=(journal.openingSen/100).toFixed(2)
    // A pre-evidence record has no authenticated identity or intent ID. Never
    // adopt it under a new session or replay it through the old opening API.
    connect.disabled=true
    el("notice").textContent=message??"Legacy practice opening is unresolved. Hold for manager review before continuing."
  }else{
    connect.disabled=true
    el("notice").textContent=message??(journal.state==="unreadable"
      ?"Saved practice opening could not be read. Hold for review before continuing."
      :"Saved practice opening unavailable. Hold for review before continuing.")
  }
  updateOpeningAction()
}
function updateOpeningAction(){
  const journal=journalState()
  openingRecoveryButton.hidden=!lab||!el("login").hidden||journal.state==="absent"
  openingReconcileButton.hidden=!lab||el("login").hidden||journal.state!=="pending"||openingLookupUnresolved!==journal.raw||openingAction==="reconcile"
}
function holdOpening(message:string){
  bearer=""
  openingAction="lookup"
  if(journalState().state==="absent"){
    input("shift").disabled=connect.disabled=false
    openingOptions.hidden=openingOptions.disabled=!lab||saleHeld()
    el("notice").textContent=message
    updateOpeningAction()
    return
  }
  showOpeningRecovery(message)
}
function openOpeningRecoveryForm(action:"lookup"|"reconcile"){
  const journal=journalState()
  if(action==="lookup"&&(journal.state==="absent"||!el("login").hidden))return
  if(action==="reconcile"&&(journal.state!=="pending"||openingLookupUnresolved!==journal.raw||connect.disabled))return
  if(el("login").hidden){
    openingReturnShift=shift
    bearer=""
    epoch++
    clearPrice()
    el("workspace").hidden=el("confirmation").hidden=el("resume").hidden=el("lock").hidden=true
    el("login").hidden=false
  }
  input("token").value=""
  openingAction=action
  showOpeningRecovery()
}
openingRecoveryButton.onclick=()=>openOpeningRecoveryForm("lookup")
openingReconcileButton.onclick=()=>openOpeningRecoveryForm("reconcile")
if(lab){
  openShift.onchange=()=>{
    el("openingLabel").hidden=!openShift.checked
    connect.textContent=openShift.checked?"Open practice shift and connect":"Connect to outlet"
  }
  practice.hidden=false
  el("mode").textContent="Practice sales use a test database."
}
function clearPrice(){
  practice.disabled=true
  clearTimeout(expiry)
  total=deadline=0
  input("tender").value=""
  el("calculator").hidden=true
  el("change").replaceChildren()
  el("total").replaceChildren()
}
function change(){
  if(!total||Date.now()>=deadline){ticket();return}
  const value=input("tender").value.trim()
  const amount=parseStationCash(value)
  practice.disabled=amount===null||amount<total||amount>2147483647
  el("change").textContent=!value?"":amount===null?"Enter a valid amount":
    amount<total?"Short by "+formatSen(total-amount):"Change · "+formatSen(amount-total)
}
function node(tag:string,text:string,style=""){
  const n=document.createElement(tag)
  n.textContent=text
  n.className=style
  return n
}
function button(text:string,click:()=>void){
  const b=node("button",text,"pos-button")
  b.onclick=click
  return b
}
function reset(){
  openingReturnShift=""
  openingAction="lookup"
  openingLookupUnresolved=undefined
  openingRecoveryButton.hidden=true
  openingReconcileButton.hidden=true
  epoch++
  clearPrice()
  el("resume").hidden=true
  el("confirmation").hidden=true
  el("result").textContent=el("summary").textContent=""
  bearer=shift=requestId=""
  category=""
  editing=null
  products=[]
  cart=[]
  for(const id of ["token","shift","search"])input(id).value=""
  for(const id of ["categories","estimate","products","lines","notice","total","shiftLabel"])el(id).replaceChildren()
  el("workspace").hidden=el("lock").hidden=true
  input("shift").disabled=false
  openShift.checked=false
  opening.value=""
  el("openingLabel").hidden=true
  connect.textContent="Connect to outlet"
  openingOptions.hidden=openingOptions.disabled=!lab||saleHeld()
  el("login").hidden=connect.disabled=false
  showOpeningRecovery()
}
class OpeningHttpError extends Error {
  constructor(readonly status:number,readonly code?:string){super(String(status))}
}
async function call(body?:object,path=body?"/quote":""){
  const response=await fetch("/api/v1/catalog"+path,{
    method:body?"POST":"GET",credentials:"same-origin",redirect:"error",cache:"no-store",
    signal:AbortSignal.timeout(10000),
    headers:{Authorization:"Bearer "+bearer,"Content-Type":"application/json"},
    body:body?JSON.stringify(body):undefined
  })
  if(!response.ok||(path.startsWith("/opening")&&response.status!==200)){
    if(path.startsWith("/opening")){
      let code:string|undefined
      try{
        const error=await response.json()
        if(error?.statusCode===response.status&&typeof error.code==="string")code=error.code
      }catch{/* An incomplete error response cannot establish a lookup refusal. */}
      throw new OpeningHttpError(response.status,code)
    }
    throw new Error(String(response.status))
  }
  const data=await response.json()
  if(data.installationId!==site||data.outletId!=="outlet-"+site)throw Error("scope")
  return data
}
function ticket(keep=false){
  if(journalHeld()){
    clearPrice()
    quote.disabled=true
    el("notice").textContent="Practice opening pending in another tab. Recover it to continue."
    updateOpeningAction()
    return
  }
  epoch++
  clearPrice()
  if(!keep){
    sessionStorage.removeItem(recoveryKey)
    requestId=""
  }
  el("notice").replaceChildren()
  let estimate:ReturnType<typeof estimateTicket>|undefined
  try{estimate=estimateTicket(cart,products)}catch{
    el("notice").textContent="Ticket exceeds the supported amount or contains an unavailable choice. Edit or remove items."
  }
  el("estimate").textContent=cart.length&&estimate?"Estimated total · "+formatSen(estimate.totalSen):""
  if(cart.length&&estimate?.totalSen===0)el("notice").textContent="A zero-total ticket cannot be priced. Edit the ticket or ask a manager to check prices."
  quote.disabled=!estimate?.totalSen||!!editing
  quote.textContent="Check price"
  const lines=el("lines")
  lines.textContent=cart.length?"":"Choose an item to start."
  cart.forEach((line,index)=>{
    const product=products.find(p=>p.id===line.productId)!
    const row=node("div","","row")
    const names=product.modifiers.filter(m=>line.modifiers.includes(m.id)).map(m=>m.name)
    const description=[product.name,...names].join(" + ")
    const controls=node("div","","quantity")
    for(const delta of [-1,1]){
      const b=button(delta===1?"+":"−",()=>{line.quantity+=delta;ticket()}) as HTMLButtonElement
      b.setAttribute("aria-label",(delta===1?"Increase ":"Decrease ")+description)
      b.disabled=!!editing||(delta===1?line.quantity>=maxQuantity:line.quantity<=1)
      controls.append(b)
    }
    const remove=button("Remove",()=>{cart.splice(index,1);ticket()})
    remove.setAttribute("aria-label","Remove "+description)
    row.append(node("span",line.quantity+" × "+description))
    if(estimate)row.append(node("strong",formatSen(estimate.lineTotals[index])))
    if(product.modifiers.length){
      const edit=button("Edit",()=>{
        editing=line
        ticket()
        menu()
        el("products").querySelector("input")?.focus()
      })
      edit.setAttribute("aria-label","Edit "+description)
      edit.toggleAttribute("disabled",!!editing)
      controls.append(edit)
    }
    remove.toggleAttribute("disabled",!!editing)
    row.append(controls,remove)
    lines.append(row)
  })
}
function menu(){
  el("browse").hidden=!!editing
  const categories=el("categories")
  categories.replaceChildren()
  for(const name of new Set(["",...products.map(p=>p.category||"General")])){
    const filter=button(name||"All items",()=>{category=name;menu()})
    filter.setAttribute("aria-pressed",String(name===category))
    categories.append(filter)
  }
  const list=el("products")
  list.replaceChildren()
  for(const p of products){
    if(editing){
      if(editing.productId!==p.id)continue
    }else if((category&&category!==(p.category||"General"))||
      !p.name.toLowerCase().includes(input("search").value.trim().toLowerCase()))continue
    const card=node("article","")
    const heading=node("div","","row")
    heading.append(node("strong",p.name),node("span",formatSen(p.priceSen)))
    card.append(node("small",editing?`Editing ${editing.quantity} ×`:(p.category||"General")),heading)
    for(const m of p.modifiers){
      const label=node("label",m.name+" +"+formatSen(m.priceSen))
      const box=document.createElement("input")
      box.type="checkbox"
      box.setAttribute("aria-label",p.name+" + "+m.name+" "+formatSen(m.priceSen))
      box.value=m.id
      box.checked=editing?.modifiers.includes(m.id)??false
      box.disabled=m.available===false||p.available===false
      label.prepend(box)
      card.append(label)
    }
    const add=button(editing?"Save changes":"Add to ticket",()=>{
      const modifiers=Array.from(card.querySelectorAll<HTMLInputElement>(":checked"),b=>b.value)
      const line=cart.find(l=>l!==editing&&l.productId===p.id&&JSON.stringify(l.modifiers)===JSON.stringify(modifiers))
      const quantity=editing?.quantity??1
      if(modifiers.length>maxModifiers||(line?line.quantity+quantity>maxQuantity:!editing&&cart.length>=maxLines)){
        el("notice").textContent="Ticket limit reached. Reduce the selection."
        return
      }
      if(line){
        line.quantity+=quantity
        if(editing)cart.splice(cart.indexOf(editing),1)
      }else if(editing)editing.modifiers=modifiers
      else cart.push({productId:p.id,quantity,modifiers})
      if(editing){editing=null;menu()}
      ticket()
    })
    if(p.available===false){
      add.textContent="Unavailable"
      add.setAttribute("disabled","")
    }else if(!editing)add.setAttribute("aria-label","Add to ticket · "+p.name)
    card.append(add)
    if(editing)card.append(button("Cancel edit",()=>{editing=null;menu();ticket()}))
    list.append(card)
  }
  if(!list.childElementCount)list.textContent=products.length?"No matching items.":"No items available at this outlet."
}
async function price(restoring:boolean){
  if(restoring)recover.disabled=true
  const current=++epoch
  quote.disabled=true
  requestId ||= crypto.randomUUID()
  el("notice").textContent=""
  try{
    sessionStorage.setItem(recoveryKey,requestId)
    const q=restoring?await call({requestId,shiftId:shift},"/recover"):
      await call({requestId,shiftId:shift,items:cart})
    if(current!==epoch)return
    const remaining=Date.parse(q.expiresAt)-Date.now()
    if(q.requestId!==requestId||q.shiftId!==shift||q.currency!=="MYR"||
       !Number.isSafeInteger(q.totalSen)||q.totalSen<=0||!(remaining>0))throw Error("invalid")
    const lines=verifiedLines(q.items,products,q.totalSen)
    if(!restoring&&JSON.stringify(lines)!==JSON.stringify(cart))throw Error("invalid")
    cart=lines
    ticket(true)
    el("resume").hidden=true
    el("workspace").hidden=false
    total=q.totalSen
    deadline=Math.min(Date.parse(q.expiresAt),Date.now()+300000)
    el("calculator").hidden=false
    quote.disabled=true
    quote.textContent="Price confirmed"
    el("estimate").replaceChildren()
    el("total").textContent="Quoted total · "+formatSen(q.totalSen)
    expiry=window.setTimeout(()=>ticket(),deadline-Date.now())
  }catch(error){
    if(current!==epoch)return
    if(error instanceof Error&&["401","403","421"].includes(error.message)){
      reset()
      el("notice").textContent="Access denied. Reconnect to verify your shift."
      return
    }
    if(restoring){
      recover.disabled=false
      el("notice").textContent="Cannot recover this quote. Check the shift, menu and connection or start a new ticket."
      return
    }
    if(error instanceof Error&&["409","scope","invalid"].includes(error.message)){
      reset()
      el("notice").textContent="Price unavailable. Reconnect to verify your shift and menu."
    }else{
      quote.disabled=false
      quote.textContent="Retry price check"
      el("notice").textContent="Price unconfirmed. Retry this ticket."
    }
  }
}
async function confirmSale(tenderedSen?:number,reconcile=false){
  if(!lab||!requestId)return
  const current=++epoch
  clearPrice()
  el("workspace").hidden=el("resume").hidden=true
  el("confirmation").hidden=false
  el("result").textContent="Checking practice receipt…"
  el("summary").textContent=""
  el("lookup").hidden=el("reconcile").hidden=el("next").hidden=true
  try{
    const r=await call({requestId,shiftId:shift,tenderedSen},reconcile?"/reconcile":tenderedSen===undefined?"/receipt":"/practice")
    if(current!==epoch)return
    if(tenderedSen===undefined&&r.practice===true&&r.requestId===requestId&&r.shiftId===shift&&r.status==="abandoned"){
      el("result").textContent="Unpaid practice ticket closed"
      el("summary").textContent="The server blocked any later sale for this ticket."
      el("next").hidden=false
      return
    }
    const expected=sessionStorage.getItem(amountsKey)
    if(expected!==JSON.stringify([requestId,r.totalSen,r.tenderedSen])||
      r.practice!==true||r.requestId!==requestId||r.shiftId!==shift||r.status!=="paid"||
      typeof r.receiptId!=="string"||! /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(r.receiptId)||
      ![r.totalSen,r.tenderedSen,r.changeSen].every(Number.isSafeInteger)||r.totalSen<=0||
      r.changeSen<0||r.tenderedSen-r.totalSen!==r.changeSen||
      (tenderedSen!==undefined&&tenderedSen!==r.tenderedSen))throw Error("invalid")
    el("result").textContent="Practice receipt · "+r.receiptId.slice(-12)
    el("summary").textContent="Total "+formatSen(r.totalSen)+" · Tender "+formatSen(r.tenderedSen)+" · Change "+formatSen(r.changeSen)
    el("next").hidden=false
  }catch(error){
    if(current!==epoch)return
    if(error instanceof Error&&["401","403","421"].includes(error.message)){
      reset()
      el("notice").textContent="Access denied. Sign in again to check the pending receipt."
      return
    }
    el("result").textContent="Practice sale unconfirmed"
    el("lookup").hidden=el("reconcile").hidden=false
    // A conflict may be a committed payment with a different tender.
    if(error instanceof Error&&["409","422"].includes(error.message))
      el("summary").textContent="Hold for review. Check the original receipt before continuing."
  }
}
practice.onclick=()=>{
  void stationOperation(async()=>{
    const amount=parseStationCash(input("tender").value.trim())
    if(!lab||practice.disabled||amount===null||amount<total||Date.now()>=deadline)return
    sessionStorage.setItem(amountsKey,JSON.stringify([requestId,total,amount]))
    sessionStorage.setItem(pendingKey,requestId)
    await confirmSale(amount)
  })
}
el("lookup").onclick=()=>stationOperation(()=>confirmSale())
el("reconcile").onclick=()=>stationOperation(()=>confirmSale(undefined,true))
el("next").onclick=()=>{
  if(el("next").hidden||journalHeld())return
  sessionStorage.removeItem(pendingKey)
  sessionStorage.removeItem(amountsKey)
  cart=[]
  menu()
  ticket()
  el("confirmation").hidden=true
  el("workspace").hidden=false
}
el("login").onsubmit=e=>{
  e.preventDefault()
  if(connect.disabled)return
  connect.disabled=true
  void stationOperation(async()=>{
    const current=++epoch
    bearer=input("token").value.trim()
    input("token").value=""
    const journal=journalState()
    if(journal.state!=="absent"&&(journal.state!=="pending"||!lab)){
      bearer=""
      showOpeningRecovery()
      return
    }
    const pending=journal.state==="pending"?journal:undefined
    const wantsReconcile=!!pending&&openingAction==="reconcile"&&openingLookupUnresolved===pending.raw
    openingAction="lookup"
    openingLookupUnresolved=undefined
    shift=pending?pending.record.shiftId:input("shift").value
    const openingRequested=!!pending||(lab&&!openingOptions.disabled&&openShift.checked)
    const openingSen=pending?pending.record.openingSen:parseStationCash(opening.value)
    if(openingRequested&&(openingSen===null||openingSen>99999999||!/^[a-zA-Z0-9_-]{1,100}$/.test(shift))){
      bearer=shift=""
      connect.disabled=false
      el("notice").textContent="Enter an opening float from RM0.00 to RM999,999.99 and re-enter your token."
      return
    }
    openingOptions.disabled=input("shift").disabled=true
    let lookupSent=false
    let openingSent=false
    let intent:OpeningIntentRecord|undefined
    let raw:string|undefined
    try{
      let data
      if(openingRequested){
        // Only the fresh authenticated mTLS scope establishes identity. Scope
        // failure, including a disabled endpoint, never falls back to legacy /open.
        if(!pending&&saleHeld())throw Error("sale pending")
        const scope=parseOpeningScope(await call(undefined,"/opening/scope"),site)
        if(current!==epoch)return
        if(!scope||!sameJournalRecord(journal,journalState()))throw Error("scope")
        if(pending){
          if(!scopeMatchesIntent(scope,pending.record))throw Error("scope changed")
          intent=pending.record
          raw=pending.raw
        }else{
          if(saleHeld()||openingSen===null)throw Error("sale pending")
          intent=beginOpeningIntent(localStorage,openingKey,site,{scope,shiftId:shift,openingSen,
            intentId:crypto.randomUUID(),createdAt:new Date().toISOString()})
          raw=JSON.stringify(intent)
        }
        const exact=journalState()
        if(exact.state!=="pending"||exact.raw!==raw||!sameOpeningIntent(exact.record,intent))throw Error("recovery")
        // A cold retry is lookup only. An absent/ambiguous lookup is not proof
        // of non-commitment; fencing requires a separate explicit action.
        const path=pending?wantsReconcile?"/opening/reconcile":"/opening/lookup":"/opening"
        lookupSent=path==="/opening/lookup"
        openingSent=true
        const outcome=parseOpeningOutcome(await call(openingRequest(intent),path),scope,intent)
        if(current!==epoch)return
        if(!outcome||(!pending&&outcome.kind!=="open"))throw Error("opening")
        // A still-open authoritative disposition and a fresh menu are required
        // before checkout; any failed refresh retains the saved opening.
        if(outcome.kind==="open"){
          data=await call()
          if(current!==epoch)return
        }
        if(!clearOpeningIntentExact(localStorage,openingKey,site,intent,raw))throw Error("recovery")
        const originalShift=openingReturnShift
        const priorTicket=saleHeld()
        // Do not revive a previous tab/session's bearer or assume its shift
        // is valid. Preserve original sale storage for explicit re-entry.
        if(outcome.kind!=="open"||originalShift||priorTicket){
          reset()
          input("shift").value=originalShift
          const disposition=outcome.kind==="closed"?"Practice opening confirmed; the shift is closed."
            :outcome.kind==="fenced"?"Practice opening reconciled: no shift opened."
            :"Practice opening verified."
          el("notice").textContent=disposition+(originalShift||priorTicket
            ?" Reconnect with the original shift to recover your ticket."
            :" Enter a new shift explicitly to continue.")
          return
        }
      }else{
        data=await call()
        if(current!==epoch)return
        // Ordinary Connect remains a distinct path for existing shifts/sales.
        if(!sameJournalRecord(journal,journalState()))throw Error("recovery")
      }
      products=data.products
      menu()
      requestId=sessionStorage.getItem(recoveryKey)??""
      ticket(!!requestId)
      recover.disabled=false
      el("resume").hidden=!requestId
      el("shiftLabel").textContent="SHIFT · "+shift
      el("login").hidden=true
      el("workspace").hidden=!!requestId
      el("lock").hidden=false
      if(lab&&sessionStorage.getItem(pendingKey)){
        requestId=sessionStorage.getItem(pendingKey)!
        await confirmSale()
      }
    }catch(error){
      if(current!==epoch)return
      if(openingRequested){
        const saved=journalState()
        // Only an exact authenticated lookup refusal arms a later explicit
        // reconcile; never derive authority from a network failure or stale row.
        if(lookupSent&&error instanceof OpeningHttpError&&error.status===409&&error.code==="REQUEST_INCOMPLETE"
          &&saved.state==="pending"&&saved.raw===raw&&sameOpeningIntent(saved.record,intent)){
          openingLookupUnresolved=raw
        }
        shift=""
        holdOpening(openingLookupUnresolved
          ?"Practice opening is still unconfirmed. Check again or explicitly reconcile the original intent."
          :!openingSent&&saved.state==="absent"
            ?"Practice opening not sent. Check station access, scope and storage."
            :"Practice opening unconfirmed. Hold the original intent and sign in again to check it.")
        return
      }
      reset()
      if(!journalHeld())el("notice").textContent="Menu unavailable. Check staff access and station enrollment."
    }
  },true)
}
if(!import.meta.env.VITE_TAUKEI_STAFF_HOST)throw Error("Staff host required")
el("site").textContent=site
el("lock").onclick=reset
quote.onclick=()=>stationOperation(()=>price(false))
recover.onclick=()=>stationOperation(()=>price(true))
addEventListener("storage",event=>{
  if(event.key!==openingKey&&event.key!==null)return
  // Cross-tab changes invalidate in-flight callbacks and authorizations. The
  // lock still serializes network actions; no disappeared row proves success.
  epoch++
  openingAction="lookup"
  openingLookupUnresolved=undefined
  if(journalHeld()){
    clearPrice()
    quote.disabled=true
    if(!el("login").hidden)showOpeningRecovery()
    else el("notice").textContent="Practice opening pending in another tab. Recover it to continue."
    updateOpeningAction()
  }else{
    const prior=openingReturnShift||shift
    reset()
    input("shift").value=prior
    el("notice").textContent="Practice opening changed in another tab. Sign in again to verify your shift."
  }
})
el("discard").onclick=()=>{
  if(journalHeld())return
  ticket()
  el("resume").hidden=true
  el("workspace").hidden=false
}
input("tender").oninput=change
for(const amount of [10,20,50,100]){
  el("notes").append(button("RM"+amount,()=>{input("tender").value=String(amount);change()}))
}
document.addEventListener("visibilitychange",()=>{
  if(total&&Date.now()>=deadline)ticket()
})
input("search").oninput=menu
addEventListener("pagehide",reset)
reset()
