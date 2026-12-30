import {it,expect} from "vitest"
import {estimateTicket,verifiedLines} from "./station-quote"

it("estimates different variants and products in integer sen",()=>{
  const tea={id:"tea",name:"Tea",priceSen:205,modifiers:[]}
  expect(estimateTicket([
    {productId:"rice",quantity:2,modifiers:["egg"]},
    {productId:"rice",quantity:1,modifiers:[]},
    {productId:"tea",quantity:3,modifiers:[]},
  ],[rice,tea])).toEqual({lineTotals:[1300,500,615],totalSen:2415})
})
it("refuses unavailable products or modifiers even during quote recovery",()=>{
  for(const product of [{...rice,available:false},{...rice,modifiers:[{...egg,available:false}]}]){
    expect(()=>verifiedLines([line],[product],1300)).toThrow()
    expect(()=>estimateTicket([{productId:"rice",quantity:2,modifiers:["egg"]}],[product])).toThrow()
  }
})
it("rejects out-of-range estimates and invalid modifier choices",()=>{
  const item={productId:"rice",quantity:1,modifiers:["egg"]}
  for(const patch of [{quantity:100},{quantity:0},{modifiers:["egg","egg"]},{modifiers:["salt"]}])
    expect(()=>estimateTicket([{...item,...patch}],[rice])).toThrow()
  expect(()=>estimateTicket(Array(51).fill(item),[rice])).toThrow()
  expect(()=>estimateTicket([item],[{...rice,priceSen:2147483647}])).toThrow()
})

const egg={id:"egg",name:"Egg",priceSen:150}
const rice={id:"rice",name:"Rice",priceSen:500,modifiers:[egg]}
const line={...rice,quantity:2,lineSen:1300}
it("recovers only matching items and prices",()=>{
  expect(verifiedLines([line],[rice],1300)).toEqual([{productId:"rice",quantity:2,modifiers:["egg"]}])
})
it("refuses missing, repriced, duplicated or inconsistent items",()=>{
  for(const patch of [{id:"tea"},{name:"New"},{priceSen:501},{modifiers:[egg,egg]},
    {modifiers:[{...egg,priceSen:160}]},{quantity:1.5},{lineSen:1299}]){
    expect(()=>verifiedLines([{...line,...patch}],[rice],1300)).toThrow()
  }
  expect(()=>verifiedLines([line],[rice],1400)).toThrow()
})
it("rejects invalid unit prices even if catalog and quote totals agree",()=>{
  for(const priceSen of [-1,0.5,Number.MAX_SAFE_INTEGER+1]){
    const product={...rice,priceSen}
    const amount=2*(priceSen+egg.priceSen)
    expect(()=>verifiedLines([{...product,quantity:2,lineSen:amount}],[product],amount)).toThrow()
    const modified={...rice,modifiers:[{...egg,priceSen}]}
    const withEgg=2*(rice.priceSen+priceSen)
    expect(()=>verifiedLines([{...modified,quantity:2,lineSen:withEgg}],[modified],withEgg)).toThrow()
  }
})
