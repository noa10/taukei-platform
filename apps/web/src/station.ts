import "./staff-entry"
import "./station.css"
import {formatSen,parseStationCash} from "./money"

import {verifiedLines,type Product,type Line} from "./station-quote"
const el=(id:string)=>document.getElementById(id)!
const input=(id:string)=>el(id) as HTMLInputElement
const site=import.meta.env.VITE_TAUKEI_INSTALLATION_ID
const quote=el("quote") as HTMLButtonElement
const connect=el("connect") as HTMLButtonElement
let bearer="", shift="", requestId="", epoch=0
let products:Product[]=[], cart:Line[]=[]
let expiry:number|undefined
let total=0, deadline=0
const recoveryKey="taukei.quote."+site
const recover=el("recover") as HTMLButtonElement
const lab=import.meta.env.VITE_TAUKEI_CASH_LAB==="synthetic"
const practice=el("practice") as HTMLButtonElement
const pendingKey=recoveryKey+".pending"
const amountsKey=pendingKey+".amounts"
if(lab){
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
  epoch++
  clearPrice()
  el("resume").hidden=true
  el("confirmation").hidden=true
  el("result").textContent=el("summary").textContent=""
  bearer=shift=requestId=""
  products=[]
  cart=[]
  for(const id of ["token","shift","search"])input(id).value=""
  for(const id of ["products","lines","notice","total","shiftLabel"])el(id).replaceChildren()
  el("workspace").hidden=el("lock").hidden=true
  el("login").hidden=connect.disabled=false
}
async function call(body?:object,path="/quote"){
  const response=await fetch("/api/v1/catalog"+(body?path:""),{
    method:body?"POST":"GET",credentials:"same-origin",redirect:"error",cache:"no-store",
    signal:AbortSignal.timeout(10000),
    headers:{Authorization:"Bearer "+bearer,"Content-Type":"application/json"},
    body:body?JSON.stringify(body):undefined
  })
  if(!response.ok)throw new Error(String(response.status))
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
  quote.disabled=!cart.length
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
      b.disabled=delta===1?line.quantity>=99:line.quantity<=1
      controls.append(b)
    }
    const remove=button("Remove",()=>{cart.splice(index,1);ticket()})
    remove.setAttribute("aria-label","Remove "+description)
    row.append(node("span",line.quantity+" × "+description),controls,remove)
    lines.append(row)
  })
}
function menu(){
  const list=el("products")
  list.replaceChildren()
  for(const p of products){
    if(!p.name.toLowerCase().includes(input("search").value.trim().toLowerCase()))continue
    const card=node("article","")
    const heading=node("div","","row")
    heading.append(node("strong",p.name),node("span",formatSen(p.priceSen)))
    card.append(heading)
    for(const m of p.modifiers){
      const label=node("label",m.name+" +"+formatSen(m.priceSen))
      const box=document.createElement("input")
      box.type="checkbox"
      box.setAttribute("aria-label",p.name+" + "+m.name+" "+formatSen(m.priceSen))
      box.value=m.id
      label.prepend(box)
      card.append(label)
    }
    const add=button("Add to ticket",()=>{
      const modifiers=Array.from(card.querySelectorAll<HTMLInputElement>(":checked"),b=>b.value)
      const line=cart.find(l=>l.productId===p.id&&JSON.stringify(l.modifiers)===JSON.stringify(modifiers))
      if(modifiers.length>10||(line?line.quantity>=99:cart.length>=50)){
        el("notice").textContent="Ticket limit reached. Reduce the selection."
        return
      }
      if(line)line.quantity++
      else cart.push({productId:p.id,quantity:1,modifiers})
      ticket()
    })
    add.setAttribute("aria-label","Add to ticket · "+p.name)
    card.append(add)
    list.append(card)
  }
  if(!list.childElementCount)list.textContent="No matching items."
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
  const amount=parseStationCash(input("tender").value.trim())
  if(!lab||practice.disabled||amount===null||amount<total||Date.now()>=deadline)return
  sessionStorage.setItem(amountsKey,JSON.stringify([requestId,total,amount]))
  sessionStorage.setItem(pendingKey,requestId)
  void confirmSale(amount)
}
el("lookup").onclick=()=>confirmSale()
el("reconcile").onclick=()=>confirmSale(undefined,true)
el("next").onclick=()=>{
  if(el("next").hidden)return
  sessionStorage.removeItem(pendingKey)
  sessionStorage.removeItem(amountsKey)
  cart=[]
  ticket()
  el("confirmation").hidden=true
  el("workspace").hidden=false
}
el("login").onsubmit=async e=>{
  e.preventDefault()
  if(connect.disabled)return
  connect.disabled=true
  const current=++epoch
  bearer=input("token").value.trim()
  input("token").value=""
  shift=input("shift").value
  try{
    const data=await call()
    if(current!==epoch)return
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
  }catch{
    if(current!==epoch)return
    reset()
    el("notice").textContent="Menu unavailable. Check staff access and station enrollment."
  }
}
if(!import.meta.env.VITE_TAUKEI_STAFF_HOST)throw Error("Staff host required")
el("site").textContent=site
el("lock").onclick=reset
quote.onclick=()=>price(false)
recover.onclick=()=>price(true)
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
