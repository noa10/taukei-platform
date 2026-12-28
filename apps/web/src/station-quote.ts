export type Choice={id:string,name:string,priceSen:number}
export type Product=Choice & {modifiers:Choice[]}
export type Line={productId:string,quantity:number,modifiers:string[]}

const maxLines=50, maxQuantity=99, maxModifiers=10
function invalid():never{throw Error("invalid")}
function record(value:unknown):value is Record<string,unknown>{
  return typeof value==="object"&&value!==null&&!Array.isArray(value)
}
function money(value:unknown):value is number{
  return typeof value==="number"&&Number.isSafeInteger(value)&&value>=0
}
function quantityValue(value:unknown):value is number{
  return typeof value==="number"&&Number.isSafeInteger(value)&&value>=1&&value<=maxQuantity
}

// A restored ticket can only be edited using the same menu and prices it displayed.
export function verifiedLines(items:unknown,products:Product[],total:number):Line[]{
  if(!Array.isArray(items)||!items.length||items.length>maxLines)invalid()
  const rawItems:unknown[]=items
  let sum=0
  const lines=rawItems.map(raw=>{
    if(!record(raw))invalid()
    const id=raw.id,name=raw.name,quantity=raw.quantity,modifiers=raw.modifiers,lineSen=raw.lineSen
    const p=products.find(p=>p.id===id)
    if(!p||!money(p.priceSen)||p.name!==name||p.priceSen!==raw.priceSen||!Array.isArray(p.modifiers)||
      !quantityValue(quantity)||
      !Array.isArray(modifiers)||modifiers.length>maxModifiers)invalid()
    let unit=p.priceSen
    const rawModifiers:unknown[]=modifiers
    const selected=rawModifiers.map(rawModifier=>{
      if(!record(rawModifier))invalid()
      const choice=p.modifiers.find(c=>c.id===rawModifier.id)
      if(!choice||!money(choice.priceSen)||choice.name!==rawModifier.name||choice.priceSen!==rawModifier.priceSen)invalid()
      unit+=choice.priceSen
      return choice.id
    })
    if(!money(lineSen)||new Set(selected).size!==selected.length||unit*quantity!==lineSen)invalid()
    sum+=lineSen
    if(!Number.isSafeInteger(sum))invalid()
    return {productId:p.id,quantity,modifiers:selected}
  })
  if(!Number.isSafeInteger(total)||total<=0||sum!==total)invalid()
  return lines
}
