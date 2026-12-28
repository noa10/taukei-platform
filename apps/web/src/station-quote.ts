export type Choice={id:string,name:string,priceSen:number}
export type Product=Choice & {modifiers:Choice[]}
export type Line={productId:string,quantity:number,modifiers:string[]}

// A restored ticket can only be edited using the same menu and prices it displayed.
export function verifiedLines(items:unknown,products:Product[],total:number):Line[]{
  if(!Array.isArray(items)||!items.length||items.length>50)throw Error("invalid")
  let sum=0
  const lines=items.map(i=>{
    const p=products.find(p=>p.id===i?.id)
    if(!p||!Number.isSafeInteger(p.priceSen)||p.priceSen<0||p.name!==i.name||p.priceSen!==i.priceSen||!Number.isSafeInteger(i.quantity)||
      i.quantity<1||i.quantity>99||!Array.isArray(i.modifiers)||i.modifiers.length>10)throw Error("invalid")
    let unit=p.priceSen
    const modifiers=i.modifiers.map((m:Choice)=>{
      const choice=p.modifiers.find(c=>c.id===m?.id)
      if(!choice||!Number.isSafeInteger(choice.priceSen)||choice.priceSen<0||choice.name!==m.name||choice.priceSen!==m.priceSen)throw Error("invalid")
      unit+=choice.priceSen
      return choice.id
    })
    if(new Set(modifiers).size!==modifiers.length||unit*i.quantity!==i.lineSen)throw Error("invalid")
    sum+=i.lineSen
    return {productId:p.id,quantity:i.quantity,modifiers}
  })
  if(!Number.isSafeInteger(total)||total<=0||sum!==total)throw Error("invalid")
  return lines
}
