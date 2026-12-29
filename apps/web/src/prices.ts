import "./staff-entry"
import "./station.css"
import {formatSen,parseStationCash} from "./money"
import type {Product,Choice} from "./station-quote"

const el=(id:string)=>document.getElementById(id)!
const site=import.meta.env.VITE_TAUKEI_INSTALLATION_ID
const token=el("token") as HTMLInputElement
let bearer="",epoch=0
el("site").textContent=site
const inspection=el("inspection") as HTMLFormElement
const file=el("record") as HTMLInputElement
const outcome=el("observed") as HTMLSelectElement
const submit=inspection.querySelector("button")!
const result=el("result")
el("paper").hidden=import.meta.env.VITE_TAUKEI_CASH_LAB!=="synthetic"
type Report={orderNumber:string,requestId:string,shiftId:string,target:string,kind:string,attempt:string}
let report:Report|undefined
let revision=0
function resetInspection(){
  revision++
  report=undefined
  inspection.reset()
  outcome.disabled=false
  submit.disabled=true
  inspection.inert=false
  result.textContent=el("match").textContent=""
  el("paper").removeAttribute("open")
}
el("paper").ontoggle=()=>{
  if(!(el("paper") as HTMLDetailsElement).open)resetInspection()
  else el("lock").hidden=false
}
file.onchange=async()=>{
  const seq=++revision
  report=undefined
  submit.disabled=true
  outcome.disabled=false
  outcome.value=""
  el("match").textContent=result.textContent=""
  try{
    const input=file.files?.[0]
    if(!input||input.size>1024)throw Error()
    const data=JSON.parse(await input.text())
    if(seq!==revision)return
    const {orderNumber,requestId,shiftId,target,kind,attempt}=data
    if(typeof orderNumber!=="string"||!/^[1-9][0-9]{0,18}$/.test(orderNumber)||data.site!==site||!["receipt","kitchen"].includes(kind)||
      typeof shiftId!=="string"||!/^[-a-zA-Z0-9_]{1,100}$/.test(shiftId)||
      ![requestId,target,attempt].every(v=>typeof v==="string"&&/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(v)))throw Error()
    report={orderNumber,requestId,shiftId,target,kind,attempt}
    el("match").textContent=(kind==="receipt"?"Receipt REF ":"Kitchen order "+orderNumber+" · ID ending ")+
      target.slice(-12)+" · Shift "+shiftId+" · Attempt "+attempt.slice(-12)
    submit.disabled=false
  }catch{
    if(seq===revision)result.textContent="Choose a valid attempt file for this station."
  }
}
inspection.onsubmit=async e=>{
  e.preventDefault()
  const reviewer=el("reviewer") as HTMLInputElement
  if(!report||!reviewer.value.trim()||inspection.inert||el("paper").hidden)return
  const seq=revision
  const body={...report,observed:outcome.value}
  inspection.inert=true
  outcome.disabled=true
  result.textContent="Recording…"
  try{
    const response=await fetch("/api/v1/catalog/inspection",{
      method:"POST",credentials:"omit",cache:"no-store",redirect:"error",
      signal:AbortSignal.timeout(10000),body:JSON.stringify(body),
      headers:{Authorization:"Bearer "+reviewer.value.trim(),"Content-Type":"application/json"}
    })
    if(seq!==revision)return
    if(response.status===401||response.status===403||response.status===421){lock();el("notice").textContent="Inspection denied. Keep the attempt file for review. Do not reprint.";return}
    if(response.status===409){submit.disabled=true;reviewer.value="";result.textContent="Conflict. Hold for review. Do not reprint.";return}
    if(!response.ok)throw Error()
    const ack=await response.json()
    if(seq!==revision)return
    if(ack.kind!==body.kind||ack.target!==body.target||ack.attempt!==body.attempt||
       ack.observed!==body.observed||!ack.checkedAt)throw Error()
    result.textContent="Recorded "+ack.observed+" · "+ack.checkedAt
    submit.disabled=true
    reviewer.value=""
  }catch{
    if(seq===revision)result.textContent="Unconfirmed. Retry only the same report. Do not reprint."
  }finally{
    if(seq===revision)inspection.inert=false
  }
}
function lock(){
  resetInspection()
  epoch++
  bearer=token.value=""
  el("editor").hidden=el("lock").hidden=true
  el("products").replaceChildren()
  el("inventory").replaceChildren()
  newProduct.reset()
  el("add").removeAttribute("open")
  el("notice").textContent=""
  el("login").hidden=false
  el("paper").hidden=import.meta.env.VITE_TAUKEI_CASH_LAB!=="synthetic"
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
  save.setAttribute("aria-label","Save price for "+name)
  save.textContent="Save price"
  save.disabled=true
  input.oninput=()=>{
    const value=parseStationCash(input.value)
    save.disabled=value===null||value===choice.priceSen
    save.textContent=save.disabled?"Save price":"Save "+formatSen(value!)
    save.setAttribute("aria-label",save.textContent+" for "+name)
  }
  save.onclick=()=>{
    const priceSen=parseStationCash(input.value)
    if(priceSen===null||priceSen===choice.priceSen)return
    void load({productId:product.id,modifierId:choice===product?null:choice.id,
      expectedSen:choice.priceSen,priceSen})
  }
  card.append(title,price,input,save)
  return card
}
type Item={id:string,priceSen:number,name:string,category:string,available:boolean,revision:number}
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
  for(const button of [save,toggle])button.setAttribute("aria-label",button.textContent+" · "+item.name)
  card.append(title,status,category,save,toggle)
  return card
}
const createKey="taukei.pendingProduct."+site
const newProduct=el("newProduct") as HTMLFormElement
newProduct.onsubmit=e=>{
  e.preventDefault()
  const value=(id:string)=>(el(id) as HTMLInputElement).value.trim()
  const priceSen=parseStationCash(value("amount"))
  if(!priceSen||!value("name")||!value("category")){
    el("notice").textContent="Enter a name, category and positive price."
    return
  }
  // A lost reply may follow a committed insert. Only retry with the same
  // identity until an authenticated inventory read resolves it.
  const stored=sessionStorage.getItem(createKey)
  const productId=stored?JSON.parse(stored).productId:crypto.randomUUID()
  const intent={productId,name:value("name"),category:value("category"),priceSen,available:false}
  const serialized=JSON.stringify(intent)
  if(stored!==null&&stored!==serialized){
    el("notice").textContent="Unconfirmed product. Restore the original details before retrying."
    return
  }
  sessionStorage.setItem(createKey,serialized)
  void load(intent,"menu")
}
async function load(update?:object,path=update?"price":"prices"){
  const current=++epoch
  el("paper").hidden=true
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
    const pending=sessionStorage.getItem(createKey)
    const intent=pending&&JSON.parse(pending)
    const recovered=intent&&data.inventory.find((item:Item)=>item.id===intent.productId)
    if(recovered&&(recovered.name!==intent.name||recovered.category!==intent.category||
      recovered.priceSen!==intent.priceSen||recovered.available!==false)){
      throw Error("creation conflict")
    }
    if(recovered)sessionStorage.removeItem(createKey)
    el("editor").inert=false
    newProduct.reset()
    el("add").removeAttribute("open")
    if(intent&&!recovered){
      for(const [id,value] of [["name",intent.name],["category",intent.category],["amount",formatSen(intent.priceSen)]])
        (el(id) as HTMLInputElement).value=value
      el("add").setAttribute("open","")
    }
    el("editor").hidden=false
    el("notice").textContent=recovered&&!update?"Product already saved · "+recovered.name:
      pending&&!recovered?"Product unconfirmed. Retry the original item only.":update?"Menu saved.":data.inventory.length?"":"No published items."
  }catch(e){
    if(current!==epoch)return
    lock()
    el("notice").textContent=e instanceof Error&&e.message==="creation conflict"?
      "Product details conflict. Hold for owner review.":e instanceof Error&&e.message==="409"?
      "Menu changed. Sign in to review the current menu.":update?
      "Save unconfirmed. Sign in and check the price before retrying.":"Owner access unavailable."
  }
}
el("login").onsubmit=e=>{
  e.preventDefault()
  resetInspection()
  bearer=token.value.trim()
  token.value=""
  void load()
}
el("lock").onclick=lock
addEventListener("pagehide",lock)
lock()
