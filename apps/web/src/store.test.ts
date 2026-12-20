import {describe,expect,it} from "vitest"
import {
  clearStaffToken,emptyCashierState,hasUnresolvedLegacyState,inspectCashierState,
  inspectEndpointPin,loadCashierState,loadStaffToken,saveCashierState,saveEndpointPin,saveStaffToken,
  stateStorageKey,tokenStorageKey,
} from "./store"
import {
  LEGACY_STORAGE_KEY,LEGACY_V2_STATE_KEY_PREFIX,scopeStorageKey,
  type CashierState,type KeyValueStore,type PendingSale,SaleResponse,
} from "./types"

const target="http://till.local"
const installationId="site-a"

function memoryStorage():KeyValueStore&{values:Map<string,string>} {
  const values=new Map<string,string>()
  return {
    values,
    getItem:key=>values.get(key)??null,
    setItem:(key,value)=>{values.set(key,value)},
    removeItem:key=>{values.delete(key)},
    get length(){return values.size},
    key:index=>[...values.keys()][index]??null,
  }
}

const sale:SaleResponse={
  saleId:"sale-1",receiptId:"receipt-1",orderId:"order-1",orderNumber:"1",businessDate:"2026-12-20",
  totalSen:1500,tenderedSen:2000,changeSen:500,status:"paid",
  lines:[{
    lineNumber:1,productId:"nasi-lemak-ayam",name:"Nasi Lemak Ayam",quantity:1,
    unitPriceSen:1500,modifiers:[{id:"extra-ayam",name:"Extra Ayam",priceSen:300}],lineTotalSen:1500,
  }],
}

const pending:PendingSale={
  target,installationId,brandName:"Warung Alpha",checkoutId:"checkout-1",
  idempotencyKey:"idempotency-key-0001",
  request:{
    checkoutId:"checkout-1",shiftId:"shift-synthetic-001",
    items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
    payment:{method:"cash",tenderedSen:2000},
  },
  phase:"checking",startedAt:"2026-12-20T02:00:00.000Z",originalReply:null,
}

function state(overrides:Partial<CashierState>={}):CashierState {
  return {...emptyCashierState(target,installationId),...overrides}
}

describe("target and installation scoped cashier storage",()=>{
  it("keeps empty states apart by target and installation",()=>{
    const storage=memoryStorage()
    expect(loadCashierState(storage,target,installationId)).toEqual(emptyCashierState(target,installationId))
    expect(stateStorageKey(target,"site-a")).not.toBe(stateStorageKey(target,"site-b"))
    expect(stateStorageKey("http://other.local","site-a")).not.toBe(stateStorageKey(target,"site-a"))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(false)
  })

  it("round-trips a checkout intent under its encoded scope key",()=>{
    const storage=memoryStorage()
    const saved=state({pending})
    saveCashierState(storage,saved)
    expect(storage.values.has(stateStorageKey(target,installationId))).toBe(true)
    expect(loadCashierState(storage,target,installationId)).toEqual(saved)
    expect(loadCashierState(storage,target,"site-b")).toEqual(emptyCashierState(target,"site-b"))
  })

  it("keeps a server reply with the intent for later identity comparison",()=>{
    const storage=memoryStorage()
    const saved=state({pending:{...pending,originalReply:sale},failure:{kind:"timeout",message:"No reply"}})
    saveCashierState(storage,saved)
    expect(loadCashierState(storage,target,installationId)).toEqual(saved)
  })

  it("marks malformed, wrong-scope, or invalid-key data corrupt",()=>{
    const storage=memoryStorage()
    storage.setItem(stateStorageKey(target,installationId),"{not-json")
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({pending:{...pending,idempotencyKey:"short"}})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({installationId:"site-b"})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({target:"http://other.local"})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify({...state({pending}),version:2}))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)
  })

  it("never accepts both a receipt and a pending intent or an unbound receipt brand",()=>{
    const storage=memoryStorage()
    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({pending,receipt:sale,receiptBrandName:"Warung Alpha"})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({receipt:sale})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({receiptBrandName:"Warung Alpha"})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)

    storage.setItem(stateStorageKey(target,installationId),JSON.stringify(state({failure:{kind:"network",message:"Offline"}})))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)
  })

  it("stores a complete receipt with its original brand",()=>{
    const storage=memoryStorage()
    const saved=state({receipt:sale,receiptBrandName:"Warung Alpha"})
    saveCashierState(storage,saved)
    expect(loadCashierState(storage,target,installationId)).toEqual(saved)
    storage.setItem(stateStorageKey(target,installationId),JSON.stringify({...saved,receipt:{receiptId:"only"}}))
    expect(inspectCashierState(storage,target,installationId).corrupt).toBe(true)
  })

  it("binds the endpoint identity pin to one target and rejects corrupt pins",()=>{
    const storage=memoryStorage()
    expect(inspectEndpointPin(storage,target)).toEqual({installationId:null,corrupt:false})
    saveEndpointPin(storage,target,installationId)
    expect(inspectEndpointPin(storage,target)).toEqual({installationId,corrupt:false})
    expect(inspectEndpointPin(storage,"http://other.local")).toEqual({installationId:null,corrupt:false})
    saveEndpointPin(storage,target,"site-b")
    expect(inspectEndpointPin(storage,target)).toEqual({installationId:"site-b",corrupt:false})
    storage.setItem(`taukei.cashier.pin.v3:${encodeURIComponent(target)}`,"{bad")
    expect(inspectEndpointPin(storage,target).corrupt).toBe(true)
  })

  it("blocks v1 records with a pending sale or receipt and any pending, receipt-bearing, or corrupt v2 state",()=>{
    const storage=memoryStorage()
    storage.setItem(LEGACY_STORAGE_KEY,JSON.stringify({version:1,pending,receipt:null,failure:null}))
    expect(hasUnresolvedLegacyState(storage)).toBe(true)
    storage.setItem(LEGACY_STORAGE_KEY,JSON.stringify({version:1,pending:null,receipt:sale,failure:null}))
    expect(hasUnresolvedLegacyState(storage)).toBe(true)

    storage.setItem(LEGACY_STORAGE_KEY,JSON.stringify({version:1,pending:null,receipt:null,failure:null}))
    expect(hasUnresolvedLegacyState(storage)).toBe(false)
    const v2key=`${LEGACY_V2_STATE_KEY_PREFIX}${encodeURIComponent("site-a")}`
    storage.setItem(v2key,JSON.stringify({version:2,installationId:"site-a",pending,receipt:null,failure:null}))
    expect(hasUnresolvedLegacyState(storage)).toBe(true)
    storage.setItem(v2key,JSON.stringify({version:2,installationId:"site-a",pending:null,receipt:sale,failure:null}))
    expect(hasUnresolvedLegacyState(storage)).toBe(true)
    storage.setItem(v2key,JSON.stringify({version:2,installationId:"site-a",pending:null,receipt:null,failure:null}))
    expect(hasUnresolvedLegacyState(storage)).toBe(false)
    storage.setItem(v2key,"{bad")
    expect(hasUnresolvedLegacyState(storage)).toBe(true)
    storage.removeItem(v2key)
    storage.setItem(scopeStorageKey("taukei.cashier.token.v2:","site-a","site-a"),"token-only")
    expect(hasUnresolvedLegacyState(storage)).toBe(false)
  })
})

describe("target and installation scoped staff token storage",()=>{
  it("loads, trims, scopes and clears tokens without crossing targets",()=>{
    const storage=memoryStorage()
    saveStaffToken(storage,target,installationId,"  staff-token  ")
    expect(loadStaffToken(storage,target,installationId)).toBe("staff-token")
    expect(loadStaffToken(storage,target,"site-b")).toBe("")
    expect(loadStaffToken(storage,"http://other.local",installationId)).toBe("")
    expect(storage.values.get(tokenStorageKey(target,installationId))).toBe("  staff-token  ")
    clearStaffToken(storage,target,installationId)
    expect(loadStaffToken(storage,target,installationId)).toBe("")
  })
})
