import type {
  CashierFailure,CreateSaleRequest,HealthInfo,SaleResponse,
} from "./types"
import {isRecord,isSaleResponse} from "./validation"

export {isSaleResponse}

export const DEFAULT_TIMEOUT_MS=8_000

const TIMEOUT_MESSAGE="The till did not hear back in time. It must check the saved payment before collecting again."
const NETWORK_MESSAGE="The till could not reach the API. It must check the saved payment before collecting again."

export class CashierRequestCancelled extends Error {
  constructor(){
    super("The till request was superseded.")
    this.name="CashierRequestCancelled"
  }
}

export class CashierApiError extends Error {
  readonly failure:CashierFailure
  constructor(failure:CashierFailure) {
    super(failure.message)
    this.name="CashierApiError"
    this.failure=failure
  }
}

export interface CashierApi {
  readonly target:string
  checkIntent?(token:string,sale:CreateSaleRequest,key:string,installation:string,signal:AbortSignal,revision?:string):Promise<"prepared"|"released"|"unknown">
  prepareIntent?(token:string,sale:CreateSaleRequest,key:string,installation:string,signal:AbortSignal):Promise<void|string>
  createSale(staffToken:string,request:CreateSaleRequest,idempotencyKey:string,signal?:AbortSignal):Promise<SaleResponse>
  verifyCashier(token:string,installation:string,shift:string|null,signal?:AbortSignal):Promise<boolean>
  getCheckout(staffToken:string,checkoutId:string,signal?:AbortSignal):Promise<SaleResponse|null>
  health(signal?:AbortSignal):Promise<HealthInfo>
}

export interface ApiClientOptions {
  baseUrl?:string
  fetchImpl?:typeof fetch
  timeoutMs?:number
}

function url(baseUrl:string,path:string):string {
  return baseUrl?`${baseUrl.replace(/\/+$/,"")}${path}`:path
}

function resolveTarget(baseUrl?:string):string {
  const configured=baseUrl?.trim()
    ||(typeof window!=="undefined"&&window.location?.origin?window.location.origin:"")
  if(!configured)throw new Error("The till API target must be an explicit HTTP origin.")
  let parsed:URL
  try {
    parsed=new URL(configured)
  } catch {
    throw new Error("The till API target must be an explicit HTTP origin.")
  }
  if(parsed.protocol!=="http:"&&parsed.protocol!=="https:")
    throw new Error("The till API target must use HTTP or HTTPS.")
  return parsed.href.replace(/\/+$/,"")
}

async function readFailure(response:Response):Promise<CashierFailure> {
  const status=response.status
  try {
    const body:unknown=await response.json()
    if(isRecord(body)&&typeof body.code==="string"&&typeof body.message==="string")
      return {kind:status===401||status===403?"auth":"http",status,code:body.code,message:body.message}
  } catch {
    // The generic status below remains safe when the server sends no JSON body.
  }
  return {kind:status===401||status===403?"auth":"http",status,message:`The till API returned HTTP ${status}.`}
}

export function createCashierApi(options:ApiClientOptions={}):CashierApi {
  const baseUrl=resolveTarget(options.baseUrl)
  if(!Number.isFinite(options.timeoutMs??DEFAULT_TIMEOUT_MS)||(options.timeoutMs??DEFAULT_TIMEOUT_MS)<=0)
    throw new Error("The till API timeout must be a positive number.")
  const timeoutMs=options.timeoutMs??DEFAULT_TIMEOUT_MS
  const send=options.fetchImpl??globalThis.fetch.bind(globalThis)

  async function request<T>(
    path:string,
    init:RequestInit,
    staffToken:string|undefined,
    externalSignal:AbortSignal|undefined,
    consume:(response:Response)=>Promise<T>,
  ):Promise<T>{
    if(externalSignal?.aborted)throw new CashierRequestCancelled()
    const controller=new AbortController()
    let timedOut=false
    const onAbort=()=>controller.abort()
    externalSignal?.addEventListener("abort",onAbort,{once:true})
    const timer=setTimeout(()=>{
      timedOut=true
      controller.abort()
    },timeoutMs)
    const headers=new Headers(init.headers)
    if(staffToken)headers.set("Authorization",`Bearer ${staffToken}`)
    try {
      const response=await send(url(baseUrl,path),{
        ...init,headers,credentials:"omit",redirect:"error",signal:controller.signal,
      })
      const result=await consume(response)
      if(externalSignal?.aborted)throw new CashierRequestCancelled()
      if(timedOut)throw new CashierApiError({kind:"timeout",message:TIMEOUT_MESSAGE})
      return result
    } catch(error) {
      if(externalSignal?.aborted)throw new CashierRequestCancelled()
      if(error instanceof CashierApiError&&error.failure.kind==="invalid-response")throw error
      if(timedOut)throw new CashierApiError({kind:"timeout",message:TIMEOUT_MESSAGE})
      if(error instanceof CashierApiError||error instanceof CashierRequestCancelled)throw error
      throw new CashierApiError({kind:"network",message:NETWORK_MESSAGE})
    } finally {
      clearTimeout(timer)
      externalSignal?.removeEventListener("abort",onAbort)
    }
  }

  async function readSale(response:Response):Promise<SaleResponse> {
    let body:unknown
    try {
      body=await response.json()
    } catch {
      throw new CashierApiError({kind:"invalid-response",message:"The sale response was interrupted. The till must check the saved payment."})
    }
    if(!isSaleResponse(body))
      throw new CashierApiError({kind:"invalid-response",message:"The sale response could not be verified. The till must check the saved payment."})
    return body
  }

  return {
    target:baseUrl,
    async checkIntent(token,sale,key,installation,signal,revision){
      return request("/api/v1/cash/intents/"+encodeURIComponent(sale.checkoutId),{
        method:"GET",cache:"no-store",headers:{"Idempotency-Key":key},
      },token,signal,async response=>{
        if(response.ok&&response.status!==200)throw new CashierApiError({kind:"invalid-response",message:"Unexpected intent status."})
        if(response.status!==200)return "unknown"
        const conflict=()=>new CashierApiError({kind:"invalid-response",code:"INTENT_CONFLICT",message:"Conflicting checkout intent evidence. Keep this checkout held."})
        let data:unknown
        try{data=await response.json()}catch{throw conflict()}
        if(!isRecord(data)||data.checkoutId!==sale.checkoutId||data.installationId!==installation||
          data.cashier!=="staff-cashier-a"||data.tenderedSen!==sale.payment.tenderedSen||data.shiftId!==sale.shiftId||
          (data.state==="prepared"&&(!revision||data.revision!==revision))||
          (data.state!=="prepared"&&data.state!=="released"))throw conflict()
        return data.state
      })
    },
    async prepareIntent(token,sale,key,installation,signal){
      return request("/api/v1/cash/intents",{
        method:"POST",headers:{"Content-Type":"application/json","Idempotency-Key":key},
        body:JSON.stringify(sale),
      },token,signal,async response=>{
        if(response.ok&&response.status!==201)throw new CashierApiError({kind:"invalid-response",message:"Unexpected preparation status."})
        if(response.status!==201)throw new CashierApiError(await readFailure(response))
        const conflict=()=>new CashierApiError({kind:"invalid-response",code:"INTENT_CONFLICT",message:"Conflicting checkout preparation evidence. Keep this checkout held."})
        let data:unknown
        try{data=await response.json()}catch{throw conflict()}
        if(!isRecord(data)||data.checkoutId!==sale.checkoutId||data.installationId!==installation||
          data.cashier!=="staff-cashier-a"||data.state!=="prepared"||data.tenderedSen!==sale.payment.tenderedSen||
          data.shiftId!==sale.shiftId||typeof data.revision!=="string"||!data.revision||data.revision.length>128)throw conflict()
        return data.revision
      })
    },
    async createSale(staffToken,requestBody,idempotencyKey,signal) {
      return request("/api/v1/sales",{
        method:"POST",
        headers:{"Content-Type":"application/json","Idempotency-Key":idempotencyKey},
        body:JSON.stringify(requestBody),
      },staffToken,signal,async response=>{
        if(response.status===201)return readSale(response)
        if(response.ok)throw new CashierApiError({kind:"invalid-response",message:"Unexpected sale status. Ask a manager to reconcile."})
        throw new CashierApiError(await readFailure(response))
      })
    },

    async verifyCashier(token,installation,shift,signal) {
      const path=shift ? `/api/v1/cash/shift/${encodeURIComponent(shift)}` : "/api/v1/auth/identity"
      return request(path,{method:"GET",cache:"no-store"},token,signal,async response=>{
        if(response.status!==200)throw new CashierApiError(await readFailure(response))
        const identity:unknown=await response.json()
        return isRecord(identity)&&identity.installationId===installation
          &&identity.role==="cashier"&&identity.staffId==="staff-cashier-a"
          &&identity.merchantId==="merchant-synthetic"&&identity.outletId==="outlet-synthetic"
          &&(shift===null||identity.shiftId===shift)
      })
    },

    async getCheckout(staffToken,checkoutId,signal) {
      return request(`/api/v1/checkouts/${encodeURIComponent(checkoutId)}`,{method:"GET",cache:"no-store"},staffToken,signal,async response=>{
        if(response.status===200)return readSale(response)
        if(response.ok)throw new CashierApiError({kind:"invalid-response",message:"Unexpected receipt status. Ask a manager to reconcile."})
        const failure=await readFailure(response)
        if(failure.kind==="http"&&failure.status===404&&failure.code==="CHECKOUT_NOT_FOUND")return null
        throw new CashierApiError(failure)
      })
    },

    async health(signal) {
      return request("/api/v1/health/ready",{method:"GET"},undefined,signal,async response=>{
        if(!response.ok)throw new CashierApiError(await readFailure(response))
        let body:unknown
        try {
          body=await response.json()
        } catch {
          throw new CashierApiError({kind:"invalid-response",message:"The till API health response could not be read."})
        }
        if(!isRecord(body)||body.service!=="api"||body.status!=="ready"
          ||typeof body.installationId!=="string"||body.installationId.length===0
          ||typeof body.brandName!=="string"||body.brandName.length===0)
          throw new CashierApiError({kind:"invalid-response",message:"The till API health response could not be read."})
        return {service:"api",status:"ready",installationId:body.installationId,brandName:body.brandName}
      })
    },
  }
}
