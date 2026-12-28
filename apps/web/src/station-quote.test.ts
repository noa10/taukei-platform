import {it,expect} from "vitest"
import {verifiedLines} from "./station-quote"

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
