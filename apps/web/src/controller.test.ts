import {describe,expect,it} from "vitest"
import {CashierApiError,type CashierApi} from "./api"
import {CashierController} from "./controller"
import type {CashierCoordinator} from "./coordination"
import {
  inspectEndpointPin,loadCashierState,loadStaffToken,saveCashierState,saveStaffToken,
  stateStorageKey,
} from "./store"
import {
  LEGACY_STORAGE_KEY,STATE_KEY_PREFIX,TOKEN_KEY_PREFIX,endpointPinStorageKey,
  type CashierFailure,type CashierState,type CreateSaleRequest,type HealthInfo,type KeyValueStore,
  type PendingSale,type SaleResponse,
} from "./types"

const TARGET="http://till.local"
const SCOPE="site-a"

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

function deferred<T>() {
  let resolve!: (value:T|PromiseLike<T>)=>void
  let reject!: (reason?:unknown)=>void
  const promise=new Promise<T>((resolvePromise,rejectPromise)=>{resolve=resolvePromise;reject=rejectPromise})
  return {promise,resolve,reject}
}

async function waitFor(condition:()=>boolean,timeout=1_000):Promise<void> {
  const started=Date.now()
  while(!condition()){
    if(Date.now()-started>timeout)throw new Error("Timed out waiting for test condition")
    await new Promise(resolve=>setTimeout(resolve,2))
  }
}

class MemoryCoordinator implements CashierCoordinator {
  private readonly tails=new Map<string,Promise<void>>()
  private readonly listeners=new Set<(target:string,installationId:string)=>void>()

  async runExclusive<T>(target:string,installationId:string,task:()=>Promise<T>):Promise<T> {
    const key=JSON.stringify([target,installationId])
    const previous=this.tails.get(key)??Promise.resolve()
    let release!:()=>void
    const current=new Promise<void>(resolve=>{release=resolve})
    const queued=previous.then(()=>current)
    this.tails.set(key,queued)
    await previous
    try {
      return await task()
    }finally{
      release()
      if(this.tails.get(key)===queued)this.tails.delete(key)
    }
  }

  subscribe(listener:(target:string,installationId:string)=>void):()=>void {
    this.listeners.add(listener)
    return()=>{this.listeners.delete(listener)}
  }

  notify(target=TARGET,installationId=SCOPE):void {
    for(const listener of [...this.listeners])listener(target,installationId)
  }
}

const healthA:HealthInfo={service:"api",status:"ready",installationId:"site-a",brandName:"Warung Alpha"}
const healthB:HealthInfo={service:"api",status:"ready",installationId:"site-b",brandName:"Warung Beta"}

const sale:SaleResponse={
  saleId:"sale-1",receiptId:"receipt-1",orderId:"order-1",orderNumber:"1",businessDate:"2026-12-20",
  totalSen:1500,tenderedSen:2000,changeSen:500,status:"paid",
  lines:[{
    lineNumber:1,productId:"nasi-lemak-ayam",name:"Nasi Lemak Ayam",quantity:1,
    unitPriceSen:1500,modifiers:[{id:"extra-ayam",name:"Extra Ayam",priceSen:300}],lineTotalSen:1500,
  }],
}

class FakeApi implements CashierApi {
  readonly target:string
  createCalls:Array<{token:string;request:CreateSaleRequest;key:string}>= []
  lookupCalls:Array<{token:string;checkoutId:string}>= []
  probeCalls:Array<{token:string}>= []
  healthCalls=0
  createResult:()=>Promise<SaleResponse>=async()=>sale
  checkoutResult:()=>Promise<SaleResponse|null>=async()=>sale
  probeResult:()=>Promise<SaleResponse|null>=async()=>null
  healthResult:()=>Promise<HealthInfo>=async()=>healthA

  constructor(target=TARGET){this.target=target}

  async createSale(token:string,request:CreateSaleRequest,key:string):Promise<SaleResponse> {
    this.createCalls.push({token,request,key})
    return this.createResult()
  }

  async verifyCashier(token:string) {
    this.probeCalls.push({token})
    return (await this.probeResult())===null
  }
  async getCheckout(token:string,checkoutId:string):Promise<SaleResponse|null> {
    this.lookupCalls.push({token,checkoutId})
    return this.checkoutResult()
  }

  async health():Promise<HealthInfo> {
    this.healthCalls+=1
    return this.healthResult()
  }
}

function ids(...values:string[]):()=>string {
  let index=0
  return()=>{
    const value=values[index]
    index+=1
    if(!value)throw new Error("No test id left")
    return value
  }
}

function controllerFor(
  api:FakeApi,
  storage:KeyValueStore=memoryStorage(),
  coordinator:CashierCoordinator=new MemoryCoordinator(),
  nextIds=ids("checkout-00000001","idempotency-key-0001"),
  expectedInstallationId:string|null=SCOPE,
) {
  return new CashierController({
    storage,api,coordinator,expectedInstallationId,
    now:()=>new Date("2026-12-20T02:00:00.000Z"),
    nextId:nextIds,
  })
}

function savedState(storage:KeyValueStore,target=TARGET,installationId=SCOPE):CashierState|null {
  const raw=storage.getItem(stateStorageKey(target,installationId))
  return raw===null?null:JSON.parse(raw) as CashierState
}

function pendingA():PendingSale {
  return {
    target:TARGET,installationId:SCOPE,brandName:"Warung Alpha",
    checkoutId:"checkout-00000001",idempotencyKey:"idempotency-key-0001",
    request:{
      checkoutId:"checkout-00000001",shiftId:"shift-synthetic-001",
      items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
      payment:{method:"cash",tenderedSen:2000},
    },
    awaitingCash:false,phase:"checking",startedAt:"2026-12-20T02:00:00.000Z",originalReply:null,
  }
}

describe("pinned backend identity and storage scope",()=>{
  it("binds the target to its first verified installation before loading pending data",async()=>{
    const storage=memoryStorage()
    saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,pending:pendingA(),receipt:null,receiptBrandName:null,failure:null})
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    const api=new FakeApi()
    const health=deferred<HealthInfo>()
    api.healthResult=async()=>api.healthCalls===1?health.promise:healthA
    const controller=controllerFor(api,storage)
    expect(controller.snapshot().target).toBe(TARGET)
    expect(controller.snapshot().installationId).toBeNull()
    expect(controller.snapshot().state.pending).toBeNull()
    const initializing=controller.init()
    await waitFor(()=>api.healthCalls===1)
    expect(controller.snapshot().installationId).toBeNull()
    expect(controller.snapshot().state.pending).toBeNull()
    expect(controller.snapshot().tokenSet).toBe(false)
    health.resolve(healthA)
    await initializing
    expect(controller.snapshot().installationId).toBe(SCOPE)
    expect(inspectEndpointPin(storage,TARGET)).toEqual({installationId:SCOPE,corrupt:false})
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(controller.snapshot().state.receiptBrandName).toBe("Warung Alpha")
    expect(api.lookupCalls).toEqual([{token:"staff-token",checkoutId:"checkout-00000001"}])
  })

  it("takes no payment without an explicit expected installation",async()=>{
    const api=new FakeApi()
    const controller=controllerFor(api,memoryStorage(),new MemoryCoordinator(),undefined,null)
    await controller.init()
    expect(controller.snapshot().installationId).toBeNull()
    expect(controller.snapshot().healthError).toContain("VITE_TAUKEI_INSTALLATION_ID")
    await expect(controller.connect("staff-token")).resolves.toBe(false)
    await controller.submitCash("20.00")
    expect(api.createCalls).toHaveLength(0)
  })

  it("rejects a different installation behind the same pinned target",async()=>{
    const storage=memoryStorage()
    await controllerFor(new FakeApi(),storage).init()
    const apiB=new FakeApi()
    apiB.healthResult=async()=>healthB
    const second=controllerFor(apiB,storage,new MemoryCoordinator(),undefined,"site-b")
    await second.init()
    expect(second.snapshot().installationId).toBeNull()
    expect(second.snapshot().apiReady).toBe(false)
    expect(second.snapshot().healthError).toContain("pinned to site-a")
    await expect(second.connect("staff-token")).resolves.toBe(false)
    expect(apiB.createCalls).toHaveLength(0)
    expect(apiB.probeCalls).toHaveLength(0)
  })

  it("rejects a corrupt stored backend pin even when health looks right",async()=>{
    const storage=memoryStorage()
    storage.setItem(endpointPinStorageKey(TARGET),"{bad")
    const api=new FakeApi()
    const controller=controllerFor(api,storage)
    await controller.init()
    expect(controller.snapshot().healthError).toContain("could not be read")
    expect(controller.snapshot().installationId).toBeNull()
    await expect(controller.connect("staff-token")).resolves.toBe(false)
    expect(api.probeCalls).toHaveLength(0)
  })

  it("keeps pending data separated when the configured target changes",async()=>{
    const storage=memoryStorage()
    const apiA=new FakeApi()
    apiA.checkoutResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
    const first=controllerFor(apiA,storage)
    await first.connect("staff-token-a")
    await first.submitCash("20.00")
    expect(savedState(storage)?.pending?.phase).toBe("checking")

    const apiB=new FakeApi("http://other.local")
    apiB.healthResult=async()=>healthB
    const second=controllerFor(apiB,storage,new MemoryCoordinator(),undefined,"site-b")
    await second.init()
    expect(second.snapshot().target).toBe("http://other.local")
    expect(second.snapshot().state.pending).toBeNull()
    expect(second.snapshot().tokenSet).toBe(false)
    expect(apiB.lookupCalls).toHaveLength(0)
    expect(savedState(storage)?.pending?.checkoutId).toBe("checkout-00000001")
  })
})

describe("session and durable checkout intent",()=>{
  it("does not mark a stored token verified until the authenticated probe accepts it",async()=>{
    const storage=memoryStorage()
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    const api=new FakeApi()
    const probe=deferred<SaleResponse|null>()
    api.probeResult=()=>probe.promise
    const controller=controllerFor(api,storage)
    const initializing=controller.init()
    await waitFor(()=>api.probeCalls.length===1)
    expect(controller.snapshot().tokenStatus).toBe("verifying")
    expect(controller.snapshot().apiReady).toBe(true)
    expect(api.createCalls).toHaveLength(0)
    probe.resolve(null)
    await initializing
    expect(controller.snapshot().tokenStatus).toBe("verified")
    expect(controller.snapshot().sessionError).toBeNull()
  })

  it("clears a rejected token and never sends a sale with it",async()=>{
    const api=new FakeApi()
    api.probeResult=async()=>{throw new CashierApiError({kind:"auth",status:401,message:"Invalid session"})}
    const storage=memoryStorage()
    const controller=controllerFor(api,storage)
    const verification=controller.connect("bad-token")
    await waitFor(()=>api.probeCalls.length===1)
    expect(loadStaffToken(storage,TARGET,SCOPE)).toBe("")
    await expect(verification).resolves.toBe(false)
    expect(controller.snapshot().tokenStatus).toBe("invalid")
    expect(controller.snapshot().tokenSet).toBe(false)
    expect(controller.snapshot().sessionError).toContain("rejected")
    expect(loadStaffToken(storage,TARGET,SCOPE)).toBe("")
    await controller.submitCash("20.00")
    expect(api.createCalls).toHaveLength(0)
  })

  it("stores a token only after acceptance and refuses payment when that write fails",async()=>{
    const api=new FakeApi()
    const gate=deferred<SaleResponse|null>()
    api.probeResult=()=>gate.promise
    const storage=memoryStorage()
    const controller=controllerFor(api,storage)
    const connection=controller.connect("staff-token")
    await waitFor(()=>api.probeCalls.length===1)
    expect(controller.snapshot().tokenStatus).toBe("verifying")
    expect(loadStaffToken(storage,TARGET,SCOPE)).toBe("")
    gate.resolve(null)
    await expect(connection).resolves.toBe(true)
    expect(loadStaffToken(storage,TARGET,SCOPE)).toBe("staff-token")

    const unwritable:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(key.startsWith(TOKEN_KEY_PREFIX))throw new Error("quota")
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length!},
      key:index=>storage.key?.(index)??null,
    }
    const secondApi=new FakeApi()
    const second=controllerFor(secondApi,unwritable)
    await expect(second.connect("another-token")).resolves.toBe(false)
    expect(second.snapshot().tokenSet).toBe(false)
    expect(second.snapshot().sessionError).toContain("could not store")
    await second.submitCash("20.00")
    expect(secondApi.createCalls).toHaveLength(0)
  })

  it("persists target, installation, brand, request and key before sending, and needs authenticated lookup for the receipt",async()=>{
    const api=new FakeApi()
    const gate=deferred<SaleResponse>()
    api.createResult=()=>gate.promise
    const storage=memoryStorage()
    const controller=controllerFor(api,storage)
    await controller.connect("staff-token")
    const submission=controller.submitCash("20.00")
    await waitFor(()=>api.createCalls.length===1)
    expect(api.lookupCalls).toHaveLength(0)
    const persisted=savedState(storage)
    expect(persisted).toMatchObject({version:3,target:TARGET,installationId:SCOPE,receipt:null,failure:null})
    expect(persisted?.pending).toMatchObject({
      target:TARGET,installationId:SCOPE,brandName:"Warung Alpha",
      checkoutId:"checkout-00000001",idempotencyKey:"idempotency-key-0001",phase:"sending",originalReply:null,
    })
    expect(persisted?.pending?.request).toEqual({
      checkoutId:"checkout-00000001",shiftId:"shift-synthetic-001",
      items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
      payment:{method:"cash",tenderedSen:2000},
    })
    expect(api.createCalls[0]).toMatchObject({token:"staff-token",key:"idempotency-key-0001"})
    gate.resolve(sale)
    await submission
    expect(api.lookupCalls).toEqual([{token:"staff-token",checkoutId:"checkout-00000001"}])
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(controller.snapshot().state.receiptBrandName).toBe("Warung Alpha")
    expect(savedState(storage)?.pending).toBeNull()
  })

  it("never applies a receipt when POST reply and authenticated lookup differ, and never auto-clears reconciliation later",async()=>{
    const api=new FakeApi()
    api.checkoutResult=async()=>({...sale,receiptId:"receipt-other"})
    const storage=memoryStorage()
    const controller=controllerFor(api,storage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    let snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.failure?.code).toBe("RECEIPT_IDENTITY_MISMATCH")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")

    api.checkoutResult=async()=>sale
    await controller.recoverPending()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(api.createCalls).toHaveLength(1)
    expect(api.lookupCalls).toHaveLength(2)
  })

  it("holds a saved 201 reply for reconciliation when its authenticated lookup returns 404, without retrying POST",async()=>{
    const api=new FakeApi()
    api.checkoutResult=async()=>null
    const storage=memoryStorage()
    const controller=controllerFor(api,storage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    let snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    expect(savedState(storage)?.pending?.originalReply).toEqual(sale)
    expect(api.createCalls).toHaveLength(1)

    api.checkoutResult=async()=>sale
    await controller.recoverPending()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(api.createCalls).toHaveLength(1)
    expect(api.lookupCalls).toHaveLength(2)
  })

  it("keeps the checkout locked on timeout and recovers the original receipt",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
    const controller=controllerFor(api)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().state.pending?.phase).toBe("checking")
    expect(controller.snapshot().state.failure?.kind).toBe("timeout")
    expect(controller.snapshot().canRetryCreation).toBe(false)
    api.checkoutResult=async()=>sale
    await controller.recoverPending()
    expect(controller.snapshot().state.pending).toBeNull()
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(api.createCalls).toHaveLength(1)
    expect(api.lookupCalls).toHaveLength(1)
  })

  it("recovers automatically after reload without sending a second sale",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"network",message:"Connection dropped"})}
    const storage=memoryStorage()
    const first=controllerFor(api,storage)
    await first.connect("staff-token")
    await first.submitCash("20.00")
    expect(api.createCalls).toHaveLength(1)

    api.checkoutResult=async()=>sale
    const reloaded=controllerFor(api,storage)
    await reloaded.init()
    expect(reloaded.snapshot().state.receipt).toEqual(sale)
    expect(api.createCalls).toHaveLength(1)
    expect(api.lookupCalls).toHaveLength(1)
  })

  it("does not auto-apply a receipt from an unprovable sending checkpoint left by a crash",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,receipt:null,receiptBrandName:null,failure:null,
      pending:{...pendingA(),phase:"sending",originalReply:null},
    })
    const controller=controllerFor(api,storage)
    await controller.init()
    let snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(api.createCalls).toHaveLength(0)
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    api.checkoutResult=async()=>sale
    await controller.recoverPending()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(api.createCalls).toHaveLength(0)
  })

  it("can finish recovery after a crash that followed a saved original POST reply",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,receipt:null,receiptBrandName:null,failure:null,
      pending:{...pendingA(),phase:"sending",originalReply:sale},
    })
    const controller=controllerFor(api,storage)
    await controller.init()
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(controller.snapshot().state.pending).toBeNull()
    expect(controller.snapshot().state.receiptBrandName).toBe("Warung Alpha")
    expect(api.createCalls).toHaveLength(0)
    expect(api.lookupCalls).toHaveLength(1)
  })

  it("ignores a stale sale reply after the saved token changes",async()=>{
    const api=new FakeApi()
    const gate=deferred<SaleResponse>()
    api.createResult=()=>gate.promise
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const controller=controllerFor(api,storage,coordinator)
    await controller.connect("staff-token")
    const submission=controller.submitCash("20.00")
    await waitFor(()=>api.createCalls.length===1)
    saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
    coordinator.notify()
    expect(controller.snapshot().tokenStatus).toBe("unverified")
    expect(controller.snapshot().state.pending?.phase).toBe("sending")
    gate.resolve(sale)
    await submission
    expect(controller.snapshot().state.receipt).toBeNull()
    expect(controller.snapshot().state.pending?.phase).toBe("sending")
    expect(savedState(storage)?.receipt).toBeNull()
    expect(api.lookupCalls).toHaveLength(0)
  })

  it("never applies or clears a checkout on a shape-mismatched POST reply",async()=>{
    const api=new FakeApi()
    const mismatched={...sale,tenderedSen:3000,changeSen:1500}
    api.createResult=async()=>mismatched
    const storage=memoryStorage()
    const controller=controllerFor(api,storage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    const snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.checkoutId).toBe("checkout-00000001")
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(mismatched)
    expect(snapshot.state.failure?.kind).toBe("invalid-response")
    expect(snapshot.state.failure?.code).toBe("RECEIPT_MISMATCH")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(savedState(storage)?.pending?.checkoutId).toBe("checkout-00000001")
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    expect(api.lookupCalls).toHaveLength(0)
  })
})

describe("browser coordination and reconciliation",()=>{
  it("serializes two tabs so only one checkout intent is minted and both converge on the receipt",async()=>{
    const api=new FakeApi()
    const gate=deferred<SaleResponse>()
    api.createResult=()=>gate.promise
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const first=controllerFor(api,storage,coordinator,ids("checkout-tab-one","idempotency-key-tab-one"))
    const second=controllerFor(api,storage,coordinator,ids("checkout-tab-two","idempotency-key-tab-two"))
    await first.connect("staff-token")
    await second.connect("staff-token")
    const firstSubmission=first.submitCash("20.00")
    const secondSubmission=second.submitCash("20.00")
    await waitFor(()=>api.createCalls.length===1)
    await new Promise(resolve=>setTimeout(resolve,10))
    expect(api.createCalls).toHaveLength(1)
    expect(api.createCalls[0].key).toBe("idempotency-key-tab-one")
    gate.resolve(sale)
    await Promise.all([firstSubmission,secondSubmission])
    expect(api.createCalls).toHaveLength(1)
    expect(first.snapshot().state.receipt).toEqual(sale)
    expect(second.snapshot().state.receipt).toEqual(sale)
    expect(savedState(storage)?.receipt).toEqual(sale)
  })

  it("syncs a committed receipt to an idle tab after an external storage update",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const first=controllerFor(api,storage,coordinator,ids("checkout-active","idempotency-key-active"))
    const second=controllerFor(api,storage,coordinator,ids("checkout-idle","idempotency-key-idle"))
    await first.connect("staff-token")
    await second.connect("staff-token")
    await first.submitCash("20.00")
    expect(second.snapshot().state.receipt).toBeNull()
    coordinator.notify()
    expect(second.snapshot().state.receipt).toEqual(sale)
  })

  it("fails closed without a shared browser lock and sends neither health-pinned payment nor probe",async()=>{
    const api=new FakeApi()
    const coordinator:CashierCoordinator={
      runExclusive:async()=>{throw new Error("Web Locks unavailable")},
      subscribe:()=>()=>{},
    }
    const controller=controllerFor(api,memoryStorage(),coordinator)
    await controller.init()
    expect(controller.snapshot().coordinationError).toContain("shared browser lock")
    expect(controller.snapshot().apiReady).toBe(false)
    await expect(controller.connect("staff-token")).resolves.toBe(false)
    await controller.submitCash("20.00")
    expect(controller.snapshot().tokenSet).toBe(false)
    expect(api.probeCalls).toHaveLength(0)
    expect(api.createCalls).toHaveLength(0)
  })

  it("restricts an interrupted payment to lookup after a new login",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
    const controller=controllerFor(api)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    api.checkoutResult=async()=>null
    await controller.recoverPending()
    expect(controller.snapshot().canRetryCreation).toBe(true)
    await controller.disconnect()
    await controller.connect("replacement-token")
    await controller.recoverPending()
    expect(controller.snapshot().canRetryCreation).toBe(false)
    await controller.retrySavedSale()
    expect(api.createCalls).toHaveLength(1)
  })

  it("retries only a confirmed missing checkout with the identical request and key",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
    const controller=controllerFor(api)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    const original=controller.snapshot().state.pending
    api.checkoutResult=async()=>null
    await controller.recoverPending()
    expect(controller.snapshot().canRetryCreation).toBe(true)

    api.createResult=async()=>sale
    api.checkoutResult=async()=>sale
    await controller.retrySavedSale()
    expect(api.createCalls).toHaveLength(2)
    expect(api.createCalls[1].request).toEqual(original?.request)
    expect(api.createCalls[1].key).toBe(original?.idempotencyKey)
    expect(controller.snapshot().state.receipt).toEqual(sale)
  })

  it("marks a conflict as reconciliation and never offers a fresh retry",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"http",status:409,code:"CHECKOUT_ALREADY_PAID",message:"Already paid"})}
    const controller=controllerFor(api)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(controller.snapshot().canRetryCreation).toBe(false)
    api.checkoutResult=async()=>null
    await controller.recoverPending()
    expect(controller.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(controller.snapshot().state.failure?.code).toBe("CHECKOUT_ALREADY_PAID")
    expect(controller.snapshot().canRetryCreation).toBe(false)
    expect(api.createCalls).toHaveLength(1)
  })

  it("keeps the payment intent when recovery cannot verify backend readiness",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
    const controller=controllerFor(api)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    api.healthResult=async()=>{throw new CashierApiError({kind:"network",message:"Offline"})}
    await controller.recoverPending()
    expect(controller.snapshot().state.pending?.phase).toBe("checking")
    expect(controller.snapshot().state.receipt).toBeNull()
    expect(controller.snapshot().state.failure?.kind).toBe("network")
    expect(controller.snapshot().apiReady).toBe(false)
    expect(api.createCalls).toHaveLength(1)
    expect(api.lookupCalls).toHaveLength(0)
  })
})

describe("durable failure handling and payment form",()=>{
  it("locks the till when saved payment data is unreadable",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    storage.setItem(stateStorageKey(TARGET,SCOPE),"{bad-json")
    const controller=controllerFor(api,storage)
    await controller.init()
    expect(controller.snapshot().blocked).toBe(true)
    await controller.submitCash("20.00")
    expect(api.createCalls).toHaveLength(0)
  })

  it("locks the till when an earlier build left an unscoped pending payment",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    storage.setItem(LEGACY_STORAGE_KEY,JSON.stringify({version:1,pending:pendingA(),receipt:null,failure:null}))
    const controller=controllerFor(api,storage)
    await controller.init()
    expect(controller.snapshot().blocked).toBe(true)
    expect(controller.snapshot().state.failure?.message).toContain("unscoped")
    expect(api.lookupCalls).toHaveLength(0)
    expect(api.createCalls).toHaveLength(0)
  })

  it("does not send when the checkout intent cannot be saved locally",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const failingStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(key.startsWith(STATE_KEY_PREFIX))throw new Error("quota")
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length!},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,failingStorage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(api.createCalls).toHaveLength(0)
    expect(controller.snapshot().state.failure?.kind).toBe("storage")
    expect(loadCashierState(storage,TARGET,SCOPE).pending).toBeNull()
  })

  it("keeps an arrived receipt on screen when storage fails, blocks another sale, and retries saving only the receipt",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    let failReceiptWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(failReceiptWrite&&key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length!},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,selectiveStorage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    let snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.checkoutId).toBe("checkout-00000001")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.state.failure?.kind).toBe("storage")
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.originalReply).toEqual(sale)
    await controller.resetForNewSale()
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(api.createCalls).toHaveLength(1)

    failReceiptWrite=false
    await controller.retrySaveReceipt()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending).toBeNull()
    expect(snapshot.state.receiptBrandName).toBe("Warung Alpha")
    expect(snapshot.receiptUnsaved).toBe(false)
    expect(snapshot.state.failure).toBeNull()
    expect(savedState(storage)?.pending).toBeNull()
    expect(api.createCalls).toHaveLength(1)
  })

  it("locks in memory instead of downgrading a reconciliation that could not be persisted",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"http",status:409,code:"CHECKOUT_ALREADY_PAID",message:"Already paid"})}
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    let rejectReconciliation=true
    const failingStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(rejectReconciliation&&key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.pending?.phase==="reconciliation")throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length!},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,failingStorage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    let snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toBeNull()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.failure?.kind).toBe("storage")
    expect(snapshot.state.failure?.message).toContain("safe payment state")
    expect(snapshot.canRetryCreation).toBe(false)
    await controller.recoverPending()
    await controller.submitCash("20.00")
    expect(api.createCalls).toHaveLength(1)
    expect(savedState(storage)?.pending?.phase).toBe("sending")

    rejectReconciliation=false
    coordinator.notify()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toBeNull()
    expect(snapshot.canRetryCreation).toBe(false)
    await controller.checkHealth()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.canRetryCreation).toBe(false)
    await controller.submitCash("20.00")
    expect(api.createCalls).toHaveLength(1)
    expect(savedState(storage)?.pending?.phase).toBe("sending")

    const reloadApi=new FakeApi()
    const reloaded=controllerFor(reloadApi,storage)
    await reloaded.init()
    expect(reloaded.snapshot().blocked).toBe(false)
    expect(reloaded.snapshot().state.receipt).toBeNull()
    expect(reloaded.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(reloaded.snapshot().state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(reloadApi.createCalls).toHaveLength(0)
  })

  it("keeps an unwritten reconciliation hold and unsaved receipt across refresh and Retry Save",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    let failReceiptWrite=true
    let failReconciliationWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(failReceiptWrite&&parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
          if(failReconciliationWrite&&parsed.pending?.phase==="reconciliation")throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,selectiveStorage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().receiptUnsaved).toBe(true)

    api.checkoutResult=async()=>null
    await controller.recoverPending()
    let snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.receiptBrandName).toBe("Warung Alpha")
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.state.failure?.kind).toBe("storage")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("checking")
    expect(api.createCalls).toHaveLength(1)

    failReconciliationWrite=false
    coordinator.notify()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.canRetryCreation).toBe(false)
    await controller.retrySaveReceipt()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("checking")
    expect(api.createCalls).toHaveLength(1)

    await controller.resetForNewSale()
    await controller.checkHealth()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(savedState(storage)?.receipt).toBeNull()
    expect(api.createCalls).toHaveLength(1)

    const reloadApi=new FakeApi()
    reloadApi.checkoutResult=async()=>null
    const reloaded=controllerFor(reloadApi,storage)
    await reloaded.init()
    expect(reloaded.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(reloaded.snapshot().state.pending?.originalReply).toEqual(sale)
    expect(reloaded.snapshot().state.receipt).toBeNull()
    expect(reloaded.snapshot().canRetryCreation).toBe(false)
    expect(reloadApi.createCalls).toHaveLength(0)

    const unrelated={...sale,receiptId:"receipt-other",saleId:"sale-other",orderId:"order-other",orderNumber:"42"}
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,pending:null,
      receipt:unrelated,receiptBrandName:"Warung Alpha",failure:null,
    })
    coordinator.notify()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.canRetryCreation).toBe(false)
    await controller.resetForNewSale()
    await controller.retrySaveReceipt()
    expect(controller.snapshot().blocked).toBe(true)
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(savedState(storage)?.receipt).toEqual(unrelated)
    expect(api.createCalls).toHaveLength(1)

    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,pending:null,
      receipt:sale,receiptBrandName:"Warung Alpha",failure:null,
    })
    coordinator.notify()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(false)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending).toBeNull()
    await controller.resetForNewSale()
    expect(controller.snapshot().state.receipt).toBeNull()
  })

  it("keeps a hold with GET evidence across an unrelated receipt",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    let failReceiptWrite=true
    let failReconciliationWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(failReceiptWrite&&parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
          if(failReconciliationWrite&&parsed.pending?.phase==="reconciliation")throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,pending:pendingA(),
      receipt:null,receiptBrandName:null,failure:null,
    })
    const controller=controllerFor(api,selectiveStorage,coordinator)
    await controller.init()
    expect(controller.snapshot().receiptUnsaved).toBe(true)
    expect(controller.snapshot().state.pending?.originalReply).toEqual(sale)

    api.checkoutResult=async()=>null
    await controller.recoverPending()
    let snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.receiptUnsaved).toBe(true)

    const unrelated={...sale,receiptId:"receipt-other",saleId:"sale-other",orderId:"order-other",orderNumber:"42"}
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,pending:null,
      receipt:unrelated,receiptBrandName:"Warung Alpha",failure:null,
    })
    coordinator.notify()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.canRetryCreation).toBe(false)
    await controller.resetForNewSale()
    expect(controller.snapshot().blocked).toBe(true)
    expect(savedState(storage)?.receipt).toEqual(unrelated)
    expect(api.createCalls).toHaveLength(0)
  })

  it("keeps a cold reload lookup-only when an unsaved receipt and its hold could not be written",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    let failReceiptWrite=true
    let failReconciliationWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(failReceiptWrite&&parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
          if(failReconciliationWrite&&parsed.pending?.phase==="reconciliation")throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,pending:pendingA(),
      receipt:null,receiptBrandName:null,failure:null,
    })
    const controller=controllerFor(api,selectiveStorage)
    await controller.init()
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(controller.snapshot().receiptUnsaved).toBe(true)
    expect(controller.snapshot().state.pending?.originalReply).toEqual(sale)

    api.checkoutResult=async()=>null
    await controller.recoverPending()
    expect(controller.snapshot().blocked).toBe(true)
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(controller.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(savedState(storage)?.pending?.phase).toBe("checking")
    expect(savedState(storage)?.failure?.kind).toBe("storage")
    expect(api.createCalls).toHaveLength(0)

    const reloadApi=new FakeApi()
    reloadApi.checkoutResult=async()=>null
    const reloaded=controllerFor(reloadApi,selectiveStorage)
    await reloaded.init()
    const snapshot=reloaded.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(reloadApi.lookupCalls).toHaveLength(0) // Cannot persist the inspection hold.
    expect(reloadApi.createCalls).toHaveLength(0)
    await reloaded.retrySavedSale()
    await reloaded.submitCash("20.00")
    expect(reloadApi.createCalls).toHaveLength(0)
    expect(savedState(storage)?.pending?.phase).toBe("checking")
  })

  it("keeps a cold-loaded checking record lookup-only when its lookup has no payment record",async()=>{
    const failures:CashierFailure[]=[
      {kind:"http",status:404,code:"CHECKOUT_NOT_FOUND",message:"No committed payment was found yet."},
      {kind:"network",message:"The reply was lost."},
    ]
    for(const priorFailure of failures){
      const api=new FakeApi()
      api.checkoutResult=async()=>null
      const storage=memoryStorage()
      saveStaffToken(storage,TARGET,SCOPE,"staff-token")
      saveCashierState(storage,{
        version:3,target:TARGET,installationId:SCOPE,
        pending:{...pendingA(),phase:"checking",originalReply:null},
        receipt:null,receiptBrandName:null,failure:priorFailure,
      })
      const controller=controllerFor(api,storage)
      await controller.init()
      const snapshot=controller.snapshot()
      expect(snapshot.state.pending?.phase).toBe("reconciliation")
      expect(snapshot.state.pending?.originalReply).toBeNull()
      expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
      expect(snapshot.canRetryCreation).toBe(false)
      expect(api.lookupCalls).toHaveLength(1)
      expect(api.createCalls).toHaveLength(0)
      expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
      await controller.retrySavedSale()
      await controller.submitCash("20.00")
      expect(api.createCalls).toHaveLength(0)
    }
  })

  it("never displays a saved reply when persisting its reconciliation hold fails",async()=>{
    const api=new FakeApi()
    api.checkoutResult=async()=>null
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.pending?.phase==="reconciliation")throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,selectiveStorage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    let snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.receiptUnsaved).toBe(false)

    coordinator.notify()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    await controller.resetForNewSale()
    await controller.retrySaveReceipt()
    expect(controller.snapshot().state.receipt).toBeNull()
    expect(savedState(storage)?.receipt).toBeNull()
    expect(api.createCalls).toHaveLength(1)
  })

  it("preserves an unsaved visible receipt across recovery and keeps its reconciliation hold",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    let failReceiptWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(failReceiptWrite&&key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length!},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,selectiveStorage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().receiptUnsaved).toBe(true)

    api.checkoutResult=async()=>null
    await controller.recoverPending()
    let snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.receiptBrandName).toBe("Warung Alpha")
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.canRetryCreation).toBe(false)
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    expect(savedState(storage)?.pending?.originalReply).toEqual(sale)

    await controller.resetForNewSale()
    expect(controller.snapshot().state.receipt).toEqual(sale)
    failReceiptWrite=false
    await controller.retrySaveReceipt()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    expect(api.createCalls).toHaveLength(1)
  })

  it("keeps a visible unsaved receipt locked when storage becomes unreadable",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    let failReceiptWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(failReceiptWrite&&key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,selectiveStorage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().receiptUnsaved).toBe(true)

    storage.setItem(stateStorageKey(TARGET,SCOPE),"{bad-json")
    coordinator.notify()
    let snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.receiptBrandName).toBe("Warung Alpha")
    expect(snapshot.state.pending?.checkoutId).toBe("checkout-00000001")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.state.failure?.message).toContain("could not be read")
    await controller.retrySaveReceipt()
    await controller.resetForNewSale()
    snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(storage.getItem(stateStorageKey(TARGET,SCOPE))).toBe("{bad-json")
    expect(api.createCalls).toHaveLength(1)
  })

  it("holds a recovery lookup whose total does not match the saved RM15 quote",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const wrongTotal={
      ...sale,
      totalSen:1200,
      tenderedSen:2000,
      changeSen:800,
      lines:[{...sale.lines[0],unitPriceSen:1200,lineTotalSen:1200}],
    }
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,
      target:TARGET,
      installationId:SCOPE,
      pending:{...pendingA(),phase:"checking",originalReply:sale},
      receipt:null,
      receiptBrandName:null,
      failure:null,
    })
    api.checkoutResult=async()=>wrongTotal
    const controller=controllerFor(api,storage)
    await controller.init()
    const snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toBeNull()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.failure?.code).toBe("RECEIPT_MISMATCH")
    expect(snapshot.canRetryCreation).toBe(false)
    expect(api.createCalls).toHaveLength(0)
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
  })

  it("does not write a pending failure from a superseded token verification",async()=>{
    const api=new FakeApi()
    const probe=deferred<SaleResponse|null>()
    api.probeResult=()=>probe.promise
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,
      target:TARGET,
      installationId:SCOPE,
      pending:pendingA(),
      receipt:null,
      receiptBrandName:null,
      failure:null,
    })
    const controller=controllerFor(api,storage,coordinator)
    const initializing=controller.init()
    await waitFor(()=>api.probeCalls.length===1)
    saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
    coordinator.notify()
    probe.reject(new CashierApiError({kind:"network",message:"probe lost"}))
    await initializing
    const snapshot=controller.snapshot()
    expect(snapshot.state.pending?.phase).toBe("checking")
    expect(snapshot.state.pending?.originalReply).toBeNull()
    expect(snapshot.state.failure).toBeNull()
    expect(snapshot.tokenStatus).toBe("unverified")
    expect(savedState(storage)?.failure).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("checking")
  })

  it("does not let a queued reset clear a newer receipt",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const controller=controllerFor(api,storage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().state.receipt).toEqual(sale)

    const gate=deferred<void>()
    const blocker=coordinator.runExclusive(TARGET,SCOPE,async()=>{await gate.promise})
    const reset=controller.resetForNewSale()
    await waitFor(()=>controller.snapshot().busy)
    const newer={...sale,receiptId:"receipt-newer",saleId:"sale-newer",orderId:"order-newer",orderNumber:"2"}
    saveCashierState(storage,{
      version:3,
      target:TARGET,
      installationId:SCOPE,
      pending:null,
      receipt:newer,
      receiptBrandName:"Warung Alpha",
      failure:null,
    })
    gate.resolve()
    await blocker
    await reset
    expect(controller.snapshot().state.receipt).toEqual(newer)
    expect(savedState(storage)?.receipt).toEqual(newer)
  })

  it("keeps an unsaved receipt visible and non-actionable when a recovery write fails",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    let failMode:"receipt"|"all"|null="receipt"
    const failingStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(failMode!==null&&key.startsWith(STATE_KEY_PREFIX)){
          if(failMode==="all")throw new Error("quota")
          const parsed=JSON.parse(value) as CashierState
          if(parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,failingStorage)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().receiptUnsaved).toBe(true)

    failMode="all"
    await controller.recoverPending()
    const snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(true)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.receiptBrandName).toBe("Warung Alpha")
    expect(snapshot.state.pending).not.toBeNull()
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.state.failure?.kind).toBe("storage")
    expect(snapshot.state.failure?.message).toContain("safe payment state")
    expect(snapshot.canRetryCreation).toBe(false)

    await controller.retrySaveReceipt()
    await controller.resetForNewSale()
    await controller.recoverPending()
    expect(controller.snapshot().state.receipt).toEqual(sale)
    expect(controller.snapshot().blocked).toBe(true)
    expect(api.createCalls).toHaveLength(1)
    expect(savedState(storage)?.receipt).toBeNull()
  })

  it("holds a visible unsaved receipt when its lookup is missing, even without a POST reply",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    let failReceiptWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(failReceiptWrite&&key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,
      pending:{...pendingA(),phase:"checking",originalReply:null},
      receipt:null,receiptBrandName:null,failure:null,
    })
    const controller=controllerFor(api,selectiveStorage)
    await controller.init()
    let snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.state.failure?.kind).toBe("storage")

    api.checkoutResult=async()=>null
    await controller.recoverPending()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.failure?.code).toBe("RECONCILIATION_REQUIRED")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.canRetryCreation).toBe(false)
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")

    failReceiptWrite=false
    await controller.retrySaveReceipt()
    snapshot=controller.snapshot()
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    expect(api.createCalls).toHaveLength(0)
  })

  it("never reposts an older V3 saved reply even when it was marked CHECKOUT_NOT_FOUND",async()=>{
    const api=new FakeApi()
    api.checkoutResult=async()=>null
    const storage=memoryStorage()
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,
      pending:{...pendingA(),phase:"checking",originalReply:sale},
      receipt:null,receiptBrandName:null,
      failure:{kind:"http",status:404,code:"CHECKOUT_NOT_FOUND",message:"No committed payment was found yet."},
    })
    const controller=controllerFor(api,storage)
    await controller.init()
    const snapshot=controller.snapshot()
    expect(snapshot.canRetryCreation).toBe(false)
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toEqual(sale)
    expect(snapshot.state.receipt).toBeNull()
    expect(api.createCalls).toHaveLength(0)
    await controller.retrySavedSale()
    expect(api.createCalls).toHaveLength(0)
    expect(controller.snapshot().state.pending?.originalReply).toEqual(sale)
  })

  it("offers no creation retry for a matching error code on a non-404 or transport failure",async()=>{
    const failures:CashierFailure[]=[
      {kind:"http",status:500,code:"CHECKOUT_NOT_FOUND",message:"The server failed."},
      {kind:"network",code:"CHECKOUT_NOT_FOUND",message:"The connection was interrupted."},
    ]
    for(const failure of failures){
      const api=new FakeApi()
      api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
      const controller=controllerFor(api)
      await controller.connect("staff-token")
      await controller.submitCash("20.00")
      api.checkoutResult=async()=>{throw new CashierApiError(failure)}
      await controller.recoverPending()
      const snapshot=controller.snapshot()
      expect(snapshot.state.pending?.phase).toBe("checking")
      expect(snapshot.state.pending?.originalReply).toBeNull()
      expect(snapshot.state.failure?.code).toBe("CHECKOUT_NOT_FOUND")
      expect(snapshot.state.failure?.kind).toBe(failure.kind)
      expect(snapshot.canRetryCreation).toBe(false)
      await controller.retrySavedSale()
      expect(api.createCalls).toHaveLength(1)
    }
  })

  it("does not save or send a checkout when verification is invalidated before persistence",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const controller=controllerFor(api,storage,coordinator)
    await controller.connect("staff-token")
    saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
    coordinator.notify()
    expect(controller.snapshot().tokenStatus).toBe("unverified")

    let fired=false
    const unsubscribe=controller.subscribe(snapshot=>{
      if(fired||!snapshot.busy||snapshot.tokenStatus!=="verified")return
      fired=true
      saveCashierState(storage,{
        version:3,target:TARGET,installationId:SCOPE,pending:pendingA(),receipt:null,receiptBrandName:null,failure:null,
      })
      coordinator.notify()
    })
    await controller.submitCash("20.00")
    unsubscribe()
    expect(fired).toBe(true)
    expect(api.createCalls).toHaveLength(0)
    expect(controller.snapshot().state.pending).toEqual(pendingA())
    expect(savedState(storage)?.pending).toEqual(pendingA())
    expect(savedState(storage)?.pending?.phase).not.toBe("sending")
  })

  it("does not POST a persisted checkout after its session is invalidated",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const controller=controllerFor(api,storage,coordinator)
    await controller.connect("staff-token")

    let fired=false
    const unsubscribe=controller.subscribe(snapshot=>{
      if(fired||!snapshot.busy||snapshot.state.pending?.phase!=="sending")return
      fired=true
      saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
      coordinator.notify()
    })
    await controller.submitCash("20.00")
    unsubscribe()
    expect(fired).toBe(true)
    expect(api.createCalls).toHaveLength(0)
    expect(controller.snapshot().tokenStatus).toBe("unverified")
    expect(controller.snapshot().state.pending?.phase).toBe("sending")
    expect(savedState(storage)?.pending?.phase).toBe("sending")
    expect(savedState(storage)?.pending?.originalReply).toBeNull()
  })

  it("does not commit or send a creation retry when verification is invalidated after success",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
    api.checkoutResult=async()=>null
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const controller=controllerFor(api,storage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    await controller.recoverPending()
    expect(controller.snapshot().canRetryCreation).toBe(true)
    expect(api.lookupCalls).toHaveLength(1)
    saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
    coordinator.notify()
    expect(controller.snapshot().tokenStatus).toBe("unverified")

    let fired=false
    const unsubscribe=controller.subscribe(snapshot=>{
      if(fired||!snapshot.busy||snapshot.tokenStatus!=="verified")return
      fired=true
      saveCashierState(storage,{
        version:3,target:TARGET,installationId:SCOPE,
        pending:{...pendingA(),phase:"reconciliation"},
        receipt:null,receiptBrandName:null,
        failure:{kind:"http",status:409,code:"RECONCILIATION_REQUIRED",message:"External hold"},
      })
      coordinator.notify()
    })
    await controller.retrySavedSale()
    unsubscribe()
    expect(fired).toBe(true)
    expect(api.createCalls).toHaveLength(1)
    const snapshot=controller.snapshot()
    expect(snapshot.state.pending?.phase).toBe("reconciliation")
    expect(snapshot.state.pending?.originalReply).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    expect(savedState(storage)?.failure?.message).toBe("External hold")
  })

  it("does not write startup recovery transitions after the operation is superseded",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,
      pending:{...pendingA(),phase:"sending",originalReply:null},
      receipt:null,receiptBrandName:null,failure:null,
    })
    const controller=controllerFor(api,storage,coordinator)
    let fired=false
    const unsubscribe=controller.subscribe(snapshot=>{
      if(fired||!snapshot.busy||!snapshot.apiReady)return
      fired=true
      saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
      coordinator.notify()
    })
    await controller.init()
    unsubscribe()
    expect(fired).toBe(true)
    expect(savedState(storage)?.pending?.phase).toBe("sending")
    expect(savedState(storage)?.pending?.originalReply).toBeNull()
    expect(savedState(storage)?.failure).toBeNull()
    expect(controller.snapshot().tokenStatus).toBe("unverified")
    expect(api.lookupCalls).toHaveLength(0)
    expect(api.createCalls).toHaveLength(0)
  })

  it("does not overwrite a concurrent refresh with a second startup transition",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    const original={...pendingA(),phase:"sending" as const,originalReply:sale}
    saveCashierState(storage,{
      version:3,target:TARGET,installationId:SCOPE,pending:original,
      receipt:null,receiptBrandName:null,failure:null,
    })
    const controller=controllerFor(api,storage,coordinator)
    let fired=false
    const unsubscribe=controller.subscribe(snapshot=>{
      if(fired||!snapshot.busy||snapshot.state.pending?.phase!=="checking")return
      fired=true
      saveCashierState(storage,{
        version:3,target:TARGET,installationId:SCOPE,
        pending:{...original,phase:"checking"},receipt:null,receiptBrandName:null,
        failure:{kind:"network",message:"Concurrent refresh"},
      })
      coordinator.notify()
    })
    await controller.init()
    unsubscribe()
    expect(fired).toBe(true)
    expect(savedState(storage)?.failure?.message).toBe("Concurrent refresh")
    expect(controller.snapshot().tokenStatus).toBe("none")
    expect(api.lookupCalls).toHaveLength(0)
    expect(api.createCalls).toHaveLength(0)
  })

  it("does not save a receipt from a Retry Save operation superseded during its health check",async()=>{
    const api=new FakeApi()
    const storage=memoryStorage()
    const coordinator=new MemoryCoordinator()
    let failReceiptWrite=true
    const selectiveStorage:KeyValueStore={
      getItem:key=>storage.getItem(key),
      setItem:(key,value)=>{
        if(failReceiptWrite&&key.startsWith(STATE_KEY_PREFIX)){
          const parsed=JSON.parse(value) as CashierState
          if(parsed.receipt!==null&&parsed.pending===null)throw new Error("quota")
        }
        storage.setItem(key,value)
      },
      removeItem:key=>storage.removeItem(key),
      get length(){return storage.length},
      key:index=>storage.key?.(index)??null,
    }
    const controller=controllerFor(api,selectiveStorage,coordinator)
    await controller.connect("staff-token")
    await controller.submitCash("20.00")
    expect(controller.snapshot().receiptUnsaved).toBe(true)

    failReceiptWrite=false
    const healthCallsBefore=api.healthCalls
    let fired=false
    const unsubscribe=controller.subscribe(snapshot=>{
      if(fired||!snapshot.busy||api.healthCalls<=healthCallsBefore||snapshot.health?.installationId!==SCOPE)return
      fired=true
      saveStaffToken(storage,TARGET,SCOPE,"replacement-token")
      coordinator.notify()
    })
    await controller.retrySaveReceipt()
    unsubscribe()
    expect(fired).toBe(true)
    const snapshot=controller.snapshot()
    expect(snapshot.blocked).toBe(false)
    expect(snapshot.state.receipt).toEqual(sale)
    expect(snapshot.state.pending?.checkoutId).toBe("checkout-00000001")
    expect(snapshot.receiptUnsaved).toBe(true)
    expect(snapshot.tokenStatus).toBe("unverified")
    expect(savedState(storage)?.receipt).toBeNull()
    expect(savedState(storage)?.pending?.phase).toBe("sending")
    expect(savedState(storage)?.pending?.originalReply).toEqual(sale)
    expect(api.createCalls).toHaveLength(1)
  })

  it("validates the amount before sending",async()=>{
    const api=new FakeApi()
    const controller=controllerFor(api)
    await controller.connect("staff-token")
    await controller.submitCash("15.999")
    expect(controller.snapshot().state.failure?.kind).toBe("validation")
    await controller.submitCash("10.00")
    expect(controller.snapshot().state.failure?.message).toContain("RM15.00")
    expect(api.createCalls).toHaveLength(0)
  })
})

class IntentFakeApi extends FakeApi {
  intentStatus:"prepared"|"released"|"unknown"="prepared"
  prepareResult:()=>Promise<void>=async()=>{}
  preparedRevision:string|undefined="prepared-revision"
  async prepareIntent(){await this.prepareResult();return this.preparedRevision}
  async checkIntent(){return this.intentStatus}
}
describe("pre-cash conflicting evidence is durable",()=>{
  it("retains a pre-lookup hold when saving the receipt conflict fails",async()=>{
    const storage=memoryStorage()
    const api=new IntentFakeApi()
    const pending={...pendingA(),awaitingCash:true}
    saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,pending,receipt:null,receiptBrandName:null,failure:null})
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    const save=storage.setItem
    api.checkoutResult=async()=>{storage.setItem=()=>{throw Error("disk full")};return sale}
    await controllerFor(api,storage).init()
    storage.setItem=save
    api.checkoutResult=async()=>null
    api.intentStatus="released"
    const cold=controllerFor(api,storage)
    await cold.init()
    expect(cold.snapshot().state.pending?.preCashConflict).toBeTruthy()
    expect(cold.snapshot().canRetryCreation).toBe(false)
    expect(api.createCalls).toHaveLength(0)
  })
  it("holds cash without posting if released during the prompt",async()=>{
    const api=new IntentFakeApi()
    const till=controllerFor(api,memoryStorage())
    await till.connect("staff-token")
    await till.submitCash("20.00",()=>{api.intentStatus="released";return true})
    expect(api.createCalls).toHaveLength(0)
    expect(till.snapshot().state.pending?.awaitingCash).toBe(false)
    expect(till.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(till.snapshot().canRetryCreation).toBe(false)
  })
  it.each([false,true])("keeps unexpected paid evidence across transient errors and cold reload (mismatch=%s)",async mismatch=>{
    const storage=memoryStorage()
    const api=new IntentFakeApi()
    const pending={...pendingA(),awaitingCash:true}
    saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,pending,receipt:null,receiptBrandName:null,failure:null})
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    api.checkoutResult=async()=>mismatch?{...sale,totalSen:1600}:sale
    const first=controllerFor(api,storage)
    await first.init()
    expect(first.snapshot().state.receipt).toBeNull()
    expect(first.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(first.snapshot().canRetryCreation).toBe(false)
    api.checkoutResult=async()=>{throw new CashierApiError({kind:"network",message:"temporary"})}
    await first.recoverPending()
    api.checkoutResult=async()=>null
    api.intentStatus="released"
    const reloaded=controllerFor(api,storage)
    await reloaded.init()
    expect(reloaded.snapshot().state.pending?.checkoutId).toBe(pending.checkoutId)
    expect(reloaded.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(reloaded.snapshot().state.receipt).toBeNull()
    expect(reloaded.snapshot().canRetryCreation).toBe(false)
    await reloaded.retrySavedSale()
    expect(api.createCalls).toHaveLength(0)
  })

  it("never displays Paid after uncertain preparation before cash confirmation",async()=>{
    const api=new IntentFakeApi()
    api.prepareResult=async()=>{throw new CashierApiError({kind:"network",message:"prepare response lost"})}
    const storage=memoryStorage()
    const till=controllerFor(api,storage)
    await till.connect("staff-token")
    let prompted=0
    await till.submitCash("20.00",()=>{prompted++;return true})
    expect(prompted).toBe(0)
    expect(till.snapshot().state.pending?.awaitingCash).toBe(true)
    await till.recoverPending()
    expect(till.snapshot().state.receipt).toBeNull()
    expect(till.snapshot().state.pending?.phase).toBe("reconciliation")
    api.checkoutResult=async()=>null
    api.intentStatus="released"
    await till.recoverPending()
    expect(till.snapshot().state.pending).not.toBeNull()
    expect(till.snapshot().canRetryCreation).toBe(false)
    expect(api.createCalls).toHaveLength(0)
  })

  it("holds a dismissed prompt through manager release and restart",async()=>{
    const api=new IntentFakeApi()
    api.checkoutResult=async()=>null
    const storage=memoryStorage(),till=controllerFor(api,storage)
    await till.connect("staff-token")
    await till.submitCash("20.00",()=>false)
    expect(till.snapshot().state.pending?.awaitingCash).toBe(true)
    api.intentStatus="released"
    await till.recoverPending()
    expect(till.snapshot().state.pending?.phase).toBe("reconciliation")
    const cold=controllerFor(api,storage)
    await cold.init()
    expect(cold.snapshot().state.pending?.preCashConflict).toBeTruthy()
    expect(cold.snapshot().canRetryCreation).toBe(false)
    expect(till.snapshot().state.receipt).toBeNull()
    expect(api.createCalls).toHaveLength(0)
  })
})

it("latches a malformed positive readback before cash, even after a valid manager release",async()=>{
  const storage=memoryStorage(),api=new IntentFakeApi()
  saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,pending:{...pendingA(),awaitingCash:true},receipt:null,receiptBrandName:null,failure:null})
  saveStaffToken(storage,TARGET,SCOPE,"staff-token")
  api.checkoutResult=async()=>{throw new CashierApiError({kind:"invalid-response",message:"malformed positive receipt"})}
  const till=controllerFor(api,storage)
  await till.init()
  expect(savedState(storage)?.pending?.preCashConflict?.kind).toBe("invalid-response")
  api.checkoutResult=async()=>null;api.intentStatus="released"
  await till.recoverPending()
  expect(till.snapshot().state.pending?.phase).toBe("reconciliation")
  expect(till.snapshot().state.receipt).toBeNull()
  expect(till.snapshot().canRetryCreation).toBe(false)
  expect(api.createCalls).toHaveLength(0)
})

it("retains a legacy generic hold across a miss and manager release",async()=>{
  const storage=memoryStorage()
  const api=new IntentFakeApi()
  api.checkoutResult=async()=>null
  api.intentStatus="released"
  saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,
    pending:{...pendingA(),phase:"reconciliation",awaitingCash:true},
    receipt:null,receiptBrandName:null,failure:{kind:"http",code:"RECONCILIATION_REQUIRED",message:"Manager review"}})
  saveStaffToken(storage,TARGET,SCOPE,"staff-token")
  for(let i=0;i<2;i++){
    const cold=controllerFor(api,storage)
    await cold.init()
    expect(cold.snapshot().state.pending?.preCashConflict).toBeTruthy()
    expect(cold.snapshot().canRetryCreation).toBe(false)
  }
  expect(api.createCalls).toHaveLength(0)
})

it("skips the cash prompt if preparation arrived after release",async()=>{
  const api=new IntentFakeApi()
  api.prepareResult=async()=>{api.intentStatus="released"}
  const till=controllerFor(api)
  await till.connect("staff-token")
  let prompts=0
  await till.submitCash("20.00",()=>{prompts++;return true})
  expect(prompts).toBe(0)
  expect(api.createCalls).toHaveLength(0)
  expect(till.snapshot().state.pending).not.toBeNull()
})

it("consumes the sole retry before another timeout and repeated misses",async()=>{
  const api=new FakeApi()
  api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
  api.checkoutResult=async()=>null
  const storage=memoryStorage()
  const till=controllerFor(api,storage)
  await till.connect("staff-token")
  await till.submitCash("20.00")
  for(let i=0;i<3;i++){
    await till.recoverPending()
    await till.retrySavedSale()
  }
  expect(till.snapshot().canRetryCreation).toBe(false)
  const cold=controllerFor(api,storage)
  await cold.init()
  expect(cold.snapshot().state.pending?.retryConsumed).toBe(true)
  await cold.retrySavedSale()
  expect(api.createCalls).toHaveLength(2)
})

it("does not authorize Paid from a legacy record without a custody marker",async()=>{
  const storage=memoryStorage()
  const api=new IntentFakeApi()
  api.checkoutResult=async()=>sale
  const pending=pendingA()
  delete pending.awaitingCash
  saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,pending,
    receipt:null,receiptBrandName:null,failure:null})
  saveStaffToken(storage,TARGET,SCOPE,"staff-token")
  const cold=controllerFor(api,storage)
  await cold.init()
  expect(cold.snapshot().state.receipt).toBeNull()
  expect(cold.snapshot().state.pending?.phase).toBe("reconciliation")
  expect(api.createCalls).toHaveLength(0)
})

it("cannot clear interrupted cash custody after a failed confirmation write",async()=>{
  const api=new IntentFakeApi()
  const storage=memoryStorage()
  const till=controllerFor(api,storage)
  await till.connect("staff-token")
  const save=storage.setItem
  await till.submitCash("20.00",()=>{
    storage.setItem=()=>{throw Error("disk full")}
    return true
  })
  storage.setItem=save
  api.checkoutResult=async()=>null
  api.intentStatus="released"
  const cold=controllerFor(api,storage)
  await cold.init()
  expect(cold.snapshot().state.pending?.preCashConflict).toBeTruthy()
  expect(api.createCalls).toHaveLength(0)
})

it("keeps a cash-confirmed contradiction held if the conflict write fails",async()=>{
  const storage=memoryStorage(),api=new FakeApi()
  saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,
    pending:{...pendingA(),awaitingCash:false,originalReply:sale},
    receipt:null,receiptBrandName:null,failure:null})
  saveStaffToken(storage,TARGET,SCOPE,"staff-token")
  const save=storage.setItem
  api.checkoutResult=async()=>{
    storage.setItem=()=>{throw Error("out of space")}
    return {...sale,receiptId:"different"}
  }
  await controllerFor(api,storage).init()
  storage.setItem=save
  expect(savedState(storage)?.pending?.inspectingReceipt).toBe(true)
  api.checkoutResult=async()=>sale
  const cold=controllerFor(api,storage)
  await cold.init()
  expect(cold.snapshot().state.pending?.phase).toBe("reconciliation")
  expect(cold.snapshot().state.receipt).toBeNull()
  expect(cold.snapshot().canRetryCreation).toBe(false)
})

it("does not overwrite a newer receipt when a stale tab loses connectivity",async()=>{
  const storage=memoryStorage(),api=new FakeApi()
  api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
  const till=controllerFor(api,storage)
  await till.connect("staff-token")
  await till.submitCash("20.00")
  saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,
    pending:null,receipt:sale,receiptBrandName:"Warung Alpha",failure:null})
  api.healthResult=async()=>{throw new CashierApiError({kind:"network",message:"Offline"})}
  await till.recoverPending()
  expect(savedState(storage)?.receipt).toEqual(sale)
  expect(savedState(storage)?.pending).toBeNull()
})

it("does not resend when receipt inspection is interrupted by a delayed storage notification",async()=>{
  const storage=memoryStorage(),api=new IntentFakeApi(),coordinator=new MemoryCoordinator()
  api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
  api.checkoutResult=async()=>null
  const till=controllerFor(api,storage,coordinator)
  await till.connect("staff-token")
  await till.submitCash("20.00",()=>true)
  await till.recoverPending()
  expect(till.snapshot().canRetryCreation).toBe(true)
  expect(savedState(storage)?.failure?.code).toBe("CHECKOUT_NOT_FOUND")
  const lookup=deferred<SaleResponse|null>()
  const before=api.lookupCalls.length
  api.checkoutResult=async()=>lookup.promise
  const checking=till.recoverPending()
  await waitFor(()=>api.lookupCalls.length===before+1)
  expect(savedState(storage)?.pending?.inspectingReceipt).toBe(true)
  // A queued same-scope storage notification reloads the durable inspection
  // while its original owning operation is still awaiting the receipt.
  coordinator.notify()
  lookup.resolve(sale)
  await checking
  const interrupted=till.snapshot()
  await till.retrySavedSale()
  await till.retrySaveReceipt()
  await till.submitCash("20.00",()=>true)
  expect(api.createCalls).toHaveLength(1)
  expect(interrupted.state.pending?.phase).toBe("reconciliation")
  expect(interrupted.state.receipt).toBeNull()
  expect(interrupted.canRetryCreation).toBe(false)
  expect(savedState(storage)?.pending?.inspectingReceipt).toBe(true)
  const cold=controllerFor(api,storage)
  await cold.init()
  expect(cold.snapshot().state.pending?.phase).toBe("reconciliation")
  expect(cold.snapshot().state.receipt).toBeNull()
  expect(cold.snapshot().canRetryCreation).toBe(false)
  expect(api.createCalls).toHaveLength(1)
})

it("requires a nonempty preparation revision before prompting for cash",async()=>{
  const storage=memoryStorage(),api=new IntentFakeApi()
  api.preparedRevision=undefined
  const till=controllerFor(api,storage)
  await till.connect("staff-token")
  let prompts=0
  await till.submitCash("20.00",()=>{prompts++;return true})
  expect(prompts).toBe(0)
  expect(api.createCalls).toHaveLength(0)
  expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
  expect(savedState(storage)?.pending?.revision).toBeUndefined()
})

it("persists the preparation revision before the handover prompt",async()=>{
  const storage=memoryStorage(),api=new IntentFakeApi()
  const till=controllerFor(api,storage)
  await till.connect("staff-token")
  let prompts=0
  await till.submitCash("20.00",()=>{
    prompts++
    expect(savedState(storage)?.pending?.revision).toBe(api.preparedRevision)
    return false
  })
  expect(prompts).toBe(1)
  expect(api.createCalls).toHaveLength(0)
})

it("does not prompt for cash if the preparation revision cannot be persisted",async()=>{
  const storage=memoryStorage(),api=new IntentFakeApi()
  const till=controllerFor(api,storage)
  await till.connect("staff-token")
  const save=storage.setItem
  api.prepareResult=async()=>{storage.setItem=()=>{throw Error("out of space")}}
  let prompts=0
  await till.submitCash("20.00",()=>{prompts++;return true})
  storage.setItem=save
  expect(prompts).toBe(0)
  expect(api.createCalls).toHaveLength(0)
  expect(till.snapshot().blocked).toBe(true)
  expect(savedState(storage)?.pending?.revision).toBeUndefined()
})

describe("GET-only receipt evidence",()=>{
  it.each(["failed save","failed save and witness","changed price"] as const)("holds a %s across restart",async mode=>{
    const storage=memoryStorage(),api=new IntentFakeApi()
    saveCashierState(storage,{version:3,target:TARGET,installationId:SCOPE,pending:pendingA(),receipt:null,receiptBrandName:null,failure:null})
    saveStaffToken(storage,TARGET,SCOPE,"staff-token")
    const save=storage.setItem
    storage.setItem=(key,value)=>{
      if(key.startsWith(STATE_KEY_PREFIX)){
        const state=JSON.parse(value) as CashierState
        if(state.receipt||(mode==="failed save and witness"&&state.pending?.originalReply))throw Error("quota")
      }
      save(key,value)
    }
    api.checkoutResult=async()=>mode==="changed price"?{
      ...sale,lines:sale.lines.map(line=>({...line,modifiers:line.modifiers.map(modifier=>({...modifier,priceSen:250}))}))
    }:sale
    const first=controllerFor(api,storage)
    await first.init()
    storage.setItem=save
    if(mode==="changed price"){
      expect(first.snapshot().state.receipt).toBeNull()
      expect(savedState(storage)?.pending?.phase).toBe("reconciliation")
    }else{
      expect(first.snapshot().receiptUnsaved).toBe(true)
      expect(first.snapshot().state.pending?.originalReply).toEqual(sale)
      if(mode==="failed save")expect(savedState(storage)?.pending?.originalReply).toEqual(sale)
      else{
        expect(savedState(storage)?.pending?.originalReply).toBeNull()
        expect(savedState(storage)?.pending?.inspectingReceipt).toBe(true)
      }
    }
    api.checkoutResult=async()=>({...sale,receiptId:"receipt-other"})
    const cold=controllerFor(api,storage)
    await cold.init()
    expect(cold.snapshot().state.receipt).toBeNull()
    expect(cold.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(cold.snapshot().canRetryCreation).toBe(false)
    await cold.retrySavedSale()
    await cold.retrySaveReceipt()
    await cold.submitCash("20.00",()=>true)
    expect(api.createCalls).toHaveLength(0)
    expect(api.lookupCalls).toHaveLength(2)
    expect(savedState(storage)?.receipt).toBeNull()
  })

  it("holds a sale reply with a changed modifier price even when the total is RM15",async()=>{
    const api=new FakeApi()
    api.createResult=async()=>({...sale,lines:sale.lines.map(line=>({...line,modifiers:line.modifiers.map(modifier=>({...modifier,priceSen:250}))}))})
    const till=controllerFor(api)
    await till.connect("staff-token")
    await till.submitCash("20.00")
    expect(till.snapshot().state.receipt).toBeNull()
    expect(till.snapshot().state.pending?.phase).toBe("reconciliation")
    expect(till.snapshot().canRetryCreation).toBe(false)
    expect(api.lookupCalls).toHaveLength(0)
    expect(api.createCalls).toHaveLength(1)
  })
})

it("fences the original tab before another tab publishes a replacement token",async()=>{
  const storage=memoryStorage()
  const api=new FakeApi()
  api.createResult=async()=>{throw new CashierApiError({kind:"timeout",message:"No reply"})}
  const original=controllerFor(api,storage)
  await original.connect("staff-token")
  await original.submitCash("20.00")
  api.checkoutResult=async()=>null
  await original.recoverPending()
  expect(original.snapshot().canRetryCreation).toBe(true)
  const write=storage.setItem.bind(storage)
  let fenced=false
  storage.setItem=(key,value)=>{
    if(key.startsWith(TOKEN_KEY_PREFIX))fenced=savedState(storage)?.pending?.retryConsumed===true
    write(key,value)
  }
  const replacement=controllerFor(api,storage)
  await replacement.connect("replacement-token")
  expect(fenced).toBe(true)
  await original.retrySavedSale()
  expect(api.createCalls).toHaveLength(1)
})

it("a POST 404 never substitutes for a checkout GET",async()=>{
  const api=new FakeApi()
  api.createResult=async()=>{throw new CashierApiError({kind:"http",status:404,code:"CHECKOUT_NOT_FOUND",message:"Missing"})}
  const till=controllerFor(api)
  await till.connect("staff-token")
  await till.submitCash("20.00")
  expect(till.snapshot().canRetryCreation).toBe(false)
  await till.retrySavedSale()
  expect(api.createCalls).toHaveLength(1)
})
