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
