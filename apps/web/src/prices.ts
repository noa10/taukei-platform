import "./staff-entry"
import "./station.css"
import {formatSen,parseCashToSen} from "./money"
import type {Product,Choice} from "./station-quote"

const el=(id:string)=>document.getElementById(id)!
const site=import.meta.env.VITE_TAUKEI_INSTALLATION_ID
const token=el("token") as HTMLInputElement
let bearer="",epoch=0
el("site").textContent=site
function lock(){
  epoch++
  bearer=token.value=""
  el("editor").hidden=el("lock").hidden=true
  el("products").replaceChildren()
  el("inventory").replaceChildren()
  newProduct.reset()
  el("add").removeAttribute("open")
  el("notice").textContent=""
  el("login").hidden=false
}
function field(product:Product,choice:Choice){
  const card=document.createElement("article")
  const title=document.createElement("strong")
  const name=choice===product?product.name:product.name+" + "+choice.name
  title.textContent=name
  const price=document.createElement("span")
  price.textContent=(choice===product?"Current · ":"Add-on · ")+formatSen(choice.priceSen)
  const input=document.createElement("input")
  input.setAttribute("aria-label","Price for "+name)
  input.inputMode="decimal"
  input.className="pos-field"
  input.placeholder="New price in RM"
  const save=document.createElement("button")
  save.className="pos-button pos-primary"
  save.textContent="Save price"
  save.disabled=true
  input.oninput=()=>{
    const value=parseCashToSen(input.value)
    save.disabled=value===null||value===choice.priceSen
    save.textContent=save.disabled?"Save price":"Save "+formatSen(value!)
  }
  save.onclick=()=>{
    const priceSen=parseCashToSen(input.value)
    if(priceSen===null||priceSen===choice.priceSen)return
    void load({productId:product.id,modifierId:choice===product?null:choice.id,
      expectedSen:choice.priceSen,priceSen})
  }
  card.append(title,price,input,save)
  return card
}
type Item={id:string,name:string,category:string,available:boolean,revision:number}
function itemCard(item:Item){
  const card=document.createElement("article")
  const title=document.createElement("strong")
  title.textContent=item.name
  const category=document.createElement("input")
  category.className="pos-field"
  category.maxLength=48
  category.setAttribute("aria-label","Category for "+item.name)
  category.value=item.category
  const save=document.createElement("button")
  save.className="pos-button"
  save.textContent="Save category"
  save.disabled=true
  category.oninput=()=>{save.disabled=!category.value.trim()||category.value.trim()===item.category}
  const toggle=document.createElement("button")
  toggle.className="pos-button pos-primary"
  toggle.textContent=item.available?"Mark unavailable":"Make available"
  const publish=(available:boolean,next:string)=>load({productId:item.id,revision:item.revision,category:next,available},"menu")
  save.onclick=()=>publish(item.available,category.value.trim())
  toggle.onclick=()=>publish(!item.available,item.category)
  const status=document.createElement("span")
  status.textContent=item.available?"Available":"Unavailable"
  card.append(title,status,category,save,toggle)
  return card
}
const newProduct=el("newProduct") as HTMLFormElement
newProduct.onsubmit=e=>{
  e.preventDefault()
  const value=(id:string)=>(el(id) as HTMLInputElement).value.trim()
  const priceSen=parseCashToSen(value("amount"))
  if(!priceSen||!value("name")||!value("category")){
    el("notice").textContent="Enter a name, category and positive price."
    return
  }
  void load({productId:crypto.randomUUID(),name:value("name"),category:value("category"),priceSen,available:false},"menu")
}
async function load(update?:object,path=update?"price":"prices"){
  const current=++epoch
  el("login").hidden=true
  el("lock").hidden=false
  el("editor").inert=true
  el("notice").textContent=update?"Saving…":"Loading…"
  try{
    const response=await fetch("/api/v1/catalog/"+path,{
      method:update?"POST":"GET",credentials:"omit",cache:"no-store",redirect:"error",
      signal:AbortSignal.timeout(10000),body:JSON.stringify(update),
      headers:{Authorization:"Bearer "+bearer,"Content-Type":"application/json"}
    })
    if(!response.ok)throw Error(String(response.status))
    const data=await response.json()
    if(current!==epoch)return
    if(data.installationId!==site||data.outletId!=="outlet-"+site)throw Error("scope")
    const cards=data.products.flatMap((p:Product)=>[field(p,p),...p.modifiers.map(m=>field(p,m))])
    el("products").replaceChildren(...cards)
    el("inventory").replaceChildren(...data.inventory.map(itemCard))
    el("editor").inert=false
    newProduct.reset()
    el("add").removeAttribute("open")
    el("editor").hidden=false
    el("notice").textContent=update?"Menu saved.":data.inventory.length?"":"No published items."
  }catch(e){
    if(current!==epoch)return
    lock()
    el("notice").textContent=e instanceof Error&&e.message==="409"?
      "Menu changed. Sign in to review the current menu.":update?
      "Save unconfirmed. Sign in and check the price before retrying.":"Owner access unavailable."
  }
}
el("login").onsubmit=e=>{
  e.preventDefault()
  bearer=token.value.trim()
  token.value=""
  void load()
}
el("lock").onclick=lock
addEventListener("pagehide",lock)
lock()
