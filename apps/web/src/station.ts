import "./staff-entry"
import "./station.css"
import {formatSen} from "./money"

type Choice={id:string,name:string,priceSen:number}
type Product=Choice & {modifiers:Choice[]}
type Line={productId:string,quantity:number,modifiers:string[]}
const el=(id:string)=>document.getElementById(id)!
const input=(id:string)=>el(id) as HTMLInputElement
const site=import.meta.env.VITE_TAUKEI_INSTALLATION_ID
const quote=el("quote") as HTMLButtonElement
const connect=el("connect") as HTMLButtonElement
let bearer="", shift="", requestId="", epoch=0
let products:Product[]=[], cart:Line[]=[]
let expiry:number|undefined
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
  clearTimeout(expiry)
  bearer=shift=requestId=""
  products=[]
  cart=[]
  for(const id of ["token","shift","search"])input(id).value=""
  for(const id of ["products","lines","notice","total","shiftLabel"])el(id).replaceChildren()
  el("workspace").hidden=el("lock").hidden=true
  el("login").hidden=connect.disabled=false
}
async function call(body?:object){
  const response=await fetch("/api/v1/catalog"+(body?"/quote":""),{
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
function ticket(){
  epoch++
  clearTimeout(expiry)
  requestId=""
  el("total").replaceChildren()
  el("notice").replaceChildren()
  quote.disabled=!cart.length
  quote.textContent="Check price"
  const lines=el("lines")
  lines.textContent=cart.length?"":"Choose an item to start."
  cart.forEach((line,index)=>{
    const product=products.find(p=>p.id===line.productId)!
    const row=node("div","","row")
    const names=product.modifiers.filter(m=>line.modifiers.includes(m.id)).map(m=>m.name)
    row.append(node("span",line.quantity+" × "+[product.name,...names].join(" + ")),
      button("Remove",()=>{cart.splice(index,1);ticket()}))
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
      box.value=m.id
      label.prepend(box)
      card.append(label)
    }
    card.append(button("Add to ticket",()=>{
      const modifiers=Array.from(card.querySelectorAll<HTMLInputElement>(":checked"),b=>b.value)
      const line=cart.find(l=>l.productId===p.id&&JSON.stringify(l.modifiers)===JSON.stringify(modifiers))
      if(modifiers.length>10||(line?line.quantity>=99:cart.length>=50)){
        el("notice").textContent="Ticket limit reached. Reduce the selection."
        return
      }
      if(line)line.quantity++
      else cart.push({productId:p.id,quantity:1,modifiers})
      ticket()
    }))
    list.append(card)
  }
  if(!list.childElementCount)list.textContent="No matching items."
}
quote.onclick=async()=>{
  const current=++epoch
  quote.disabled=true
  requestId ||= crypto.randomUUID()
  el("notice").textContent=""
  try{
    const q=await call({requestId,shiftId:shift,items:cart})
    if(current!==epoch)return
    const remaining=Date.parse(q.expiresAt)-Date.now()
    if(q.requestId!==requestId||q.shiftId!==shift||q.currency!=="MYR"||
       !Number.isSafeInteger(q.totalSen)||q.totalSen<=0||!(remaining>0))throw Error("invalid")
    quote.textContent="Price confirmed"
    el("total").textContent="Quoted total · "+formatSen(q.totalSen)
    expiry=window.setTimeout(ticket,Math.min(remaining,300000))
  }catch(error){
    if(current!==epoch)return
    if(error instanceof Error&&["401","403","409","scope","invalid"].includes(error.message)){
      reset()
      el("notice").textContent="Price unavailable. Reconnect to verify your shift and menu."
    }else{
      quote.disabled=false
      quote.textContent="Retry price check"
      el("notice").textContent="Price unconfirmed. Retry this ticket."
    }
  }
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
    ticket()
    el("shiftLabel").textContent="SHIFT · "+shift
    el("login").hidden=true
    el("workspace").hidden=el("lock").hidden=false
  }catch{
    if(current!==epoch)return
    reset()
    el("notice").textContent="Menu unavailable. Check staff access and station enrollment."
  }
}
if(!import.meta.env.VITE_TAUKEI_STAFF_HOST)throw Error("Staff host required")
el("site").textContent=site
el("lock").onclick=reset
input("search").oninput=menu
addEventListener("pagehide",reset)
reset()
