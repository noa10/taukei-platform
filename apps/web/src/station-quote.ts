export type Choice={id:string,name:string,priceSen:number,available?:boolean}
export type Product=Choice & {category?:string,modifiers:Choice[]}
export type Line={productId:string,quantity:number,modifiers:string[]}

export const maxLines=50, maxQuantity=99, maxModifiers=10
function invalid():never{throw Error("invalid")}
function record(value:unknown):value is Record<string,unknown>{
  return typeof value==="object"&&value!==null&&!Array.isArray(value)
}
function money(value:unknown):value is number{
  return typeof value==="number"&&Number.isSafeInteger(value)&&value>=0&&value<=2147483647
}
function quantityValue(value:unknown):value is number{
  return typeof value==="number"&&Number.isSafeInteger(value)&&value>=1&&value<=maxQuantity
}

// Estimates are display-only. Only a verified server quote enables tender.
export function estimateTicket(lines:Line[],products:Product[]){
  if(lines.length>maxLines)invalid()
  let totalSen=0
  const lineTotals=lines.map(line=>{
    const product=products.find(p=>p.id===line.productId)
    if(!product||product.available===false||!money(product.priceSen)||!quantityValue(line.quantity)||
       line.modifiers.length>maxModifiers||new Set(line.modifiers).size!==line.modifiers.length)invalid()
    let unit=product.priceSen
    for(const id of line.modifiers){
      const choice=product.modifiers.find(m=>m.id===id)
      if(!choice||choice.available===false||!money(choice.priceSen))invalid()
      unit+=choice.priceSen
    }
    const amount=unit*line.quantity
    totalSen+=amount
    if(!money(totalSen))invalid()
    return amount
  })
  return {totalSen,lineTotals}
}

// A restored ticket can only be edited using the same menu and prices it displayed.
export function verifiedLines(items:unknown,products:Product[],total:number):Line[]{
  if(!Array.isArray(items)||!items.length||items.length>maxLines)invalid()
  const rawItems:unknown[]=items
  const lines=rawItems.map(raw=>{
    if(!record(raw))invalid()
    const {id,name,quantity,modifiers}=raw
    const p=products.find(p=>p.id===id)
    if(!p||p.name!==name||p.priceSen!==raw.priceSen||!Array.isArray(p.modifiers)||
      !quantityValue(quantity)||!Array.isArray(modifiers)||modifiers.length>maxModifiers)invalid()
    const rawModifiers:unknown[]=modifiers
    const selected=rawModifiers.map(rawModifier=>{
      if(!record(rawModifier))invalid()
      const choice=p.modifiers.find(c=>c.id===rawModifier.id)
      if(!choice||choice.name!==rawModifier.name||choice.priceSen!==rawModifier.priceSen)invalid()
      return choice.id
    })
    return {productId:p.id,quantity,modifiers:selected}
  })
  const {totalSen,lineTotals}=estimateTicket(lines,products)
  if(total<=0||totalSen!==total||rawItems.some((raw,i)=>!record(raw)||raw.lineSen!==lineTotals[i]))invalid()
  return lines
}
