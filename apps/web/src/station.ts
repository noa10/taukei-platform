import "./staff-entry"
import "./station.css"
import {formatSen,parseStationCash} from "./money"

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
let openingReturn:{bearer:string,shift:string,workspace:boolean,confirmation:boolean,resume:boolean,lock:boolean}|null=null
// A corrupt or inaccessible record also blocks entry: it may represent an unresolved opening.
function savedOpening():{shiftId:string,openingSen:number}|null|false{
  try{
    const raw=localStorage.getItem(openingKey)
    if(raw===null)return null
    const value=JSON.parse(raw)
    if(!value||typeof value.shiftId!=="string"||!/^[a-zA-Z0-9_-]{1,100}$/.test(value.shiftId)||
      !Number.isInteger(value.openingSen)||value.openingSen<0||value.openingSen>99999999)return false
    return {shiftId:value.shiftId,openingSen:value.openingSen}
  }catch{return false}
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
      if(!allowOpening&&savedOpening()!==null){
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
function showOpeningRecovery(){
  const saved=savedOpening()
  if(saved===null)return
  openingOptions.hidden=false
  openingOptions.disabled=true
  input("shift").disabled=true
  openShift.checked=true
  el("openingLabel").hidden=false
  connect.textContent="Retry practice opening"
  if(saved){
    input("shift").value=saved.shiftId
    opening.value=(saved.openingSen/100).toFixed(2)
    el("notice").textContent="Practice opening unconfirmed. Re-enter your token to retry the saved shift and float."
    if(!lab){
      connect.disabled=true
      el("notice").textContent="Saved practice opening requires the practice station. Hold for review before continuing."
    }
  }else{
    connect.disabled=true
    el("notice").textContent="Saved practice opening unavailable. Hold for review before continuing."
  }
}
function updateOpeningAction(){
  openingRecoveryButton.hidden=!lab||!el("login").hidden||!savedOpening()
}
function returnFromOpening(){
  if(!openingReturn)return
  bearer=openingReturn.bearer
  shift=openingReturn.shift
  el("workspace").hidden=openingReturn.workspace
  el("confirmation").hidden=openingReturn.confirmation
  el("resume").hidden=openingReturn.resume
  el("lock").hidden=openingReturn.lock
  openingReturn=null
  el("login").hidden=true
  input("token").value=""
  updateOpeningAction()
  el("notice").textContent="Practice opening resolved. You can continue your ticket."
}
openingRecoveryButton.onclick=()=>{
  if(!savedOpening()||!el("login").hidden)return
  openingReturn={bearer,shift,workspace:el("workspace").hidden,confirmation:el("confirmation").hidden,
    resume:el("resume").hidden,lock:el("lock").hidden}
  el("workspace").hidden=el("confirmation").hidden=el("resume").hidden=el("lock").hidden=true
  el("login").hidden=false
  connect.disabled=false
  openingRecoveryButton.hidden=true
  showOpeningRecovery()
}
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
  openingReturn=null
  openingRecoveryButton.hidden=true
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
  openingOptions.hidden=openingOptions.disabled=!lab||!!sessionStorage.getItem(recoveryKey)||!!sessionStorage.getItem(pendingKey)
  el("login").hidden=connect.disabled=false
  showOpeningRecovery()
}
// Only a complete refusal of the opening POST (not catalog GET or transport failure)
// establishes that this particular attempt made no opening write.
class OpeningRefused extends Error {
  constructor(readonly status:number){super(String(status))}
}
async function call(body?:object,path="/quote"){
  const response=await fetch("/api/v1/catalog"+(body?path:""),{
    method:body?"POST":"GET",credentials:"same-origin",redirect:"error",cache:"no-store",
    signal:AbortSignal.timeout(10000),
    headers:{Authorization:"Bearer "+bearer,"Content-Type":"application/json"},
    body:body?JSON.stringify(body):undefined
  })
  if(!response.ok){
    if(body&&path==="/open"&&[400,403,409].includes(response.status)){
      await response.text()
      throw new OpeningRefused(response.status)
    }
    throw new Error(String(response.status))
  }
  const data=await response.json()
  if(data.installationId!==site||data.outletId!=="outlet-"+site)throw Error("scope")
  return data
}
function ticket(keep=false){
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
  if(el("next").hidden)return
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
  const saved=savedOpening()
  if(saved===false||(!lab&&saved)){
    bearer=""
    showOpeningRecovery()
    return
  }
  shift=saved?saved.shiftId:input("shift").value
  const openingRequested=!!saved||(lab&&!openingOptions.disabled&&openShift.checked)
  const openingSen=saved?saved.openingSen:parseStationCash(opening.value)
  let freshOpening:string|undefined
  if(openingRequested&&(openingSen===null||openingSen>99999999||!/^[a-zA-Z0-9_-]{1,100}$/.test(shift))){
    bearer=shift=""
    connect.disabled=false
    el("notice").textContent="Enter an opening float from RM0.00 to RM999,999.99 and re-enter your token."
    return
  }
  openingOptions.disabled=input("shift").disabled=true
  try{
    const data=await call()
    if(current!==epoch)return
    // Recheck after the asynchronous catalog request, including for ordinary Connect.
    const latest=savedOpening()
    if(latest===false||(!saved&&latest)|| (saved&&(!latest||latest.shiftId!==shift||latest.openingSen!==openingSen)))throw Error("recovery")
    if(openingRequested){
      if(!saved&&(sessionStorage.getItem(recoveryKey)||sessionStorage.getItem(pendingKey)))throw Error("recovery")
      if(!saved){
        const record=JSON.stringify({shiftId:shift,openingSen})
        localStorage.setItem(openingKey,record)
        freshOpening=record
        if(localStorage.getItem(openingKey)!==record)throw Error("recovery")
      }
      const result=await call({shiftId:shift,openingSen},"/open")
      if(current!==epoch)return
      if(result.shiftId!==shift||result.openingSen!==openingSen||result.practice!==true||result.status!=="open")throw Error("opening")
      const stored=savedOpening()
      if(!stored||stored.shiftId!==shift||stored.openingSen!==openingSen)throw Error("recovery")
      localStorage.removeItem(openingKey)
      if(openingReturn){
        returnFromOpening()
        return
      }
      if(saved&&(sessionStorage.getItem(recoveryKey)||sessionStorage.getItem(pendingKey))){
        reset()
        el("notice").textContent="Practice opening verified. Reconnect with the original shift to recover your ticket."
        return
      }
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
      // A definitive first POST refusal can release only the exact fresh record.
      // A refused retry cannot resolve a previous possibly committed opening.
      let declined=false
      if(freshOpening&&error instanceof OpeningRefused){
        try{
          if(localStorage.getItem(openingKey)===freshOpening){
            localStorage.removeItem(openingKey)
            declined=localStorage.getItem(openingKey)===null
          }
        }catch{/* Keep recovery held if storage cannot be verified. */}
      }
      bearer=shift=""
      openingOptions.disabled=input("shift").disabled=connect.disabled=false
      el("notice").textContent=declined&&error instanceof OpeningRefused
        ?error.status===403?"Practice opening refused. Check your permissions."
          :error.status===409?"Practice opening refused. Check the shift ID and existing shift."
          :"Practice opening rejected. Check the shift ID and float."
        :"Practice opening unconfirmed. Re-enter your token and retry."
      showOpeningRecovery()
      return
    }
    reset()
    if(savedOpening()===null)el("notice").textContent="Menu unavailable. Check staff access and station enrollment."
  }
  },true)
}
if(!import.meta.env.VITE_TAUKEI_STAFF_HOST)throw Error("Staff host required")
el("site").textContent=site
el("lock").onclick=reset
quote.onclick=()=>stationOperation(()=>price(false))
recover.onclick=()=>stationOperation(()=>price(true))
addEventListener("storage",event=>{
  if(event.key!==openingKey)return
  if(!el("login").hidden){
    if(savedOpening()!==null)showOpeningRecovery()
    else if(openingReturn)returnFromOpening()
    else{
      input("shift").disabled=false
      openShift.checked=false
      el("openingLabel").hidden=true
      openingOptions.hidden=openingOptions.disabled=!lab||!!sessionStorage.getItem(recoveryKey)||!!sessionStorage.getItem(pendingKey)
      connect.disabled=false
      connect.textContent="Connect to outlet"
      el("notice").textContent="Practice opening is no longer pending. Connect with your original shift."
    }
    return
  }
  const message="Practice opening pending in another tab. Recover it to continue."
  if(savedOpening()!==null)el("notice").textContent=message
  else if(el("notice").textContent===message)el("notice").textContent=""
  updateOpeningAction()
})
el("discard").onclick=()=>{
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
