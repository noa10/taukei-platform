import {describe,expect,it} from "vitest"
import {CashierApiError,CashierRequestCancelled,createCashierApi} from "./api"
import type {SaleResponse} from "./types"

const sale:SaleResponse={
  saleId:"sale-1",
  receiptId:"receipt-1",
  orderId:"order-1",
  orderNumber:"1",
  businessDate:"2026-12-20",
  totalSen:1500,
  tenderedSen:2000,
  changeSen:500,
  status:"paid",
  lines:[{
    lineNumber:1,
    productId:"nasi-lemak-ayam",
    name:"Nasi Lemak Ayam",
    quantity:1,
    unitPriceSen:1500,
    modifiers:[{id:"extra-ayam",name:"Extra Ayam",priceSen:300}],
    lineTotalSen:1500,
  }],
}

const request={checkoutId:"checkout-1",shiftId:"shift-synthetic-001",items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],payment:{method:"cash" as const,tenderedSen:2000}}

function jsonResponse(body:unknown,status=200):Response {
  return new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json"}})
}

function stalledJsonResponse(init?:RequestInit,status=201):Response {
  const body=new ReadableStream<Uint8Array>({
    start(controller){
      init?.signal?.addEventListener("abort",()=>{
        controller.error(new DOMException("Aborted","AbortError"))
      },{once:true})
    },
  })
  return new Response(body,{status,headers:{"Content-Type":"application/json"}})
}

describe("cashier API",()=>{
  it("sends the original checkout, bearer token and idempotency key",async()=>{
    const calls:Array<{url:string;init:RequestInit}>= []
    const fetchImpl=(async(input:RequestInfo|URL,init?:RequestInit)=>{
      calls.push({url:String(input),init:init??{}})
      return jsonResponse(sale,201)
    }) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl})
    const result=await api.createSale("staff-token",request,"idempotency-key-0001")
    expect(result).toEqual(sale)
    const captured=calls[0]
    expect(captured.url).toBe("http://till.local/api/v1/sales")
    expect(captured.init.method).toBe("POST")
    const headers=new Headers(captured.init.headers)
    expect(headers.get("authorization")).toBe("Bearer staff-token")
    expect(headers.get("idempotency-key")).toBe("idempotency-key-0001")
    expect(headers.get("content-type")).toBe("application/json")
    expect(JSON.parse(String(captured.init.body))).toEqual(request)
  })

  it("returns null only for a typed CHECKOUT_NOT_FOUND response",async()=>{
    const notFound=(async()=>jsonResponse({
      code:"CHECKOUT_NOT_FOUND",
      message:"No committed checkout exists for this caller",
      statusCode:404,
    },404)) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:notFound})
    await expect(api.getCheckout("staff-token","checkout-1")).resolves.toBeNull()

    const wrongRoute=(async()=>new Response(null,{status:404})) as typeof fetch
    const wrongApi=createCashierApi({baseUrl:"http://till.local",fetchImpl:wrongRoute})
    await expect(wrongApi.getCheckout("staff-token","checkout-1")).rejects.toMatchObject({
      failure:{kind:"http",status:404},
    })

    const wrongCode=(async()=>jsonResponse({
      code:"CHECKOUT_ALREADY_PAID",
      message:"Not a missing-checkout response",
      statusCode:404,
    },404)) as typeof fetch
    const wrongCodeApi=createCashierApi({baseUrl:"http://till.local",fetchImpl:wrongCode})
    await expect(wrongCodeApi.getCheckout("staff-token","checkout-1")).rejects.toMatchObject({
      failure:{kind:"http",status:404,code:"CHECKOUT_ALREADY_PAID"},
    })
  })

  it("does not treat a non-404 response with CHECKOUT_NOT_FOUND as a missing checkout",async()=>{
    for(const status of [401,409,500]){
      const fetchImpl=(async()=>jsonResponse({
        code:"CHECKOUT_NOT_FOUND",
        message:"Wrong status for a missing-checkout result",
        statusCode:status,
      },status)) as typeof fetch
      const api=createCashierApi({baseUrl:"http://till.local",fetchImpl})
      await expect(api.getCheckout("staff-token","checkout-1")).rejects.toMatchObject({
        failure:{kind:status===401?"auth":"http",status,code:"CHECKOUT_NOT_FOUND"},
      })
    }
  })

  it("preserves API conflict details for reconciliation",async()=>{
    const fetchImpl=(async()=>jsonResponse({code:"CHECKOUT_ALREADY_PAID",message:"Checkout is already paid",statusCode:409},409)) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl})
    try {
      await api.createSale("staff-token",request,"idempotency-key-0001")
      throw new Error("Expected a conflict")
    }catch(error){
      expect(error).toBeInstanceOf(CashierApiError)
      expect((error as CashierApiError).failure).toMatchObject({
        kind:"http",
        status:409,
        code:"CHECKOUT_ALREADY_PAID",
        message:"Checkout is already paid",
      })
    }
  })

  it("distinguishes an aborted timeout from a network failure",async()=>{
    const timeoutFetch=(async(_input:RequestInfo|URL,init?:RequestInit)=>{
      return await new Promise<Response>((_resolve,reject)=>{
        init?.signal?.addEventListener("abort",()=>reject(new DOMException("Aborted","AbortError")),{once:true})
      })
    }) as typeof fetch
    const timeoutApi=createCashierApi({baseUrl:"http://till.local",fetchImpl:timeoutFetch,timeoutMs:5})
    await expect(timeoutApi.createSale("staff-token",request,"idempotency-key-0001")).rejects.toMatchObject({
      failure:{kind:"timeout"},
    })

    const offlineFetch=(async()=>{throw new Error("offline")}) as typeof fetch
    const offlineApi=createCashierApi({baseUrl:"http://till.local",fetchImpl:offlineFetch})
    await expect(offlineApi.createSale("staff-token",request,"idempotency-key-0001")).rejects.toMatchObject({
      failure:{kind:"network"},
    })
  })

  it("preserves a successful checkout header when the receipt body stalls",async()=>{
    const api=createCashierApi({baseUrl:"http://till.local",timeoutMs:20,
      fetchImpl:async(_input,init)=>stalledJsonResponse(init,200)})
    await expect(api.getCheckout("staff-token",request.checkoutId)).rejects.toMatchObject({
      failure:{kind:"invalid-response"},
    })
  })

  it("preserves successful sale headers when the response body stalls",async()=>{
    let headersArrived=false
    const fetchImpl=(async(_input:RequestInfo|URL,init?:RequestInit)=>{
      headersArrived=true
      return stalledJsonResponse(init)
    }) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl,timeoutMs:30})
    const startedAt=Date.now()
    await expect(api.createSale("staff-token",request,"idempotency-key-0001")).rejects.toMatchObject({
      failure:{kind:"invalid-response"},
    })
    expect(headersArrived).toBe(true)
    expect(Date.now()-startedAt).toBeGreaterThanOrEqual(20)
  })

  it("cancels a request when the controller invalidates its operation",async()=>{
    const fetchImpl=(async(_input:RequestInfo|URL,init?:RequestInit)=>{
      return stalledJsonResponse(init)
    }) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl,timeoutMs:1_000})
    const controller=new AbortController()
    const pending=api.createSale("staff-token",request,"idempotency-key-0001",controller.signal)
    setTimeout(()=>controller.abort(),10)
    await expect(pending).rejects.toBeInstanceOf(CashierRequestCancelled)
  })

  it("rejects an interrupted or incomplete receipt",async()=>{
    const fetchImpl=(async()=>jsonResponse({...sale,changeSen:0},201)) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl})
    await expect(api.createSale("staff-token",request,"idempotency-key-0001")).rejects.toMatchObject({
      failure:{kind:"invalid-response"},
    })
  })

  it("reads readiness without sending the staff token",async()=>{
    const calls:RequestInit[]=[]
    const fetchImpl=(async(_input:RequestInfo|URL,init?:RequestInit)=>{
      calls.push(init??{})
      return jsonResponse({service:"api",status:"ready",installationId:"a",brandName:"Synthetic a"})
    }) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl})
    await expect(api.health()).resolves.toEqual({
      service:"api",
      status:"ready",
      installationId:"a",
      brandName:"Synthetic a",
    })
    expect(new Headers(calls[0].headers).get("authorization")).toBeNull()
  })

  it("rejects readiness data without an installation identity",async()=>{
    const fetchImpl=(async()=>jsonResponse({service:"api",status:"ready",brandName:"Unscoped"})) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl})
    await expect(api.health()).rejects.toMatchObject({failure:{kind:"invalid-response"}})
  })

  it("requires an explicit HTTP origin and pins every request to it without ambient credentials or redirects",async()=>{
    expect(()=>createCashierApi()).toThrow("explicit HTTP origin")
    expect(()=>createCashierApi({baseUrl:"file:///tmp/till"})).toThrow("HTTP or HTTPS")
    const calls:Array<{url:string;init:RequestInit}>= []
    const fetchImpl=(async(input:RequestInfo|URL,init?:RequestInit)=>{
      calls.push({url:String(input),init:init??{}})
      return jsonResponse({service:"api",status:"ready",installationId:"a",brandName:"Synthetic a"})
    }) as typeof fetch
    const api=createCashierApi({baseUrl:"http://till.local/" ,fetchImpl})
    expect(api.target).toBe("http://till.local")
    await api.health()
    expect(calls[0].url).toBe("http://till.local/api/v1/health/ready")
    expect(calls[0].init.credentials).toBe("omit")
    expect(calls[0].init.redirect).toBe("error")
  })
})

describe("cashier preflight",()=>{
  const identity={staffId:"staff-cashier-a",merchantId:"merchant-synthetic",role:"cashier",
    outletId:"outlet-synthetic",installationId:"a",shiftId:"shift-synthetic-001"}
  for(const key of Object.keys(identity)){
    it("rejects an unexpected "+key,async()=>{
      const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:async()=>jsonResponse({...identity,[key]:"other"})})
      expect(await api.verifyCashier("token","a",identity.shiftId)).toBe(false)
    })
  }
  it("does not treat a checkout miss as authorization",async()=>{
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:async()=>jsonResponse({code:"CHECKOUT_NOT_FOUND"},404)})
    await expect(api.verifyCashier("token","a",identity.shiftId)).rejects.toThrow()
  })
})

describe("cash intent evidence",()=>{
  it.each([200,202,204,206])("holds unexpected successful sale status %s",async status=>{
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:async()=>new Response(null,{status})})
    await expect(api.createSale("token",request,"idempotency-key-0001")).rejects.toMatchObject({failure:{kind:"invalid-response"}})
  })
  it.each(["prepared","inspection"] as const)("preserves interrupted successful intent %s evidence",async mode=>{
    const status=mode==="prepared"?201:200
    const api=createCashierApi({baseUrl:"http://till.local",timeoutMs:20,fetchImpl:async(_input,init)=>stalledJsonResponse(init,status)})
    const signal=new AbortController().signal
    const result=mode==="prepared"
      ?api.prepareIntent!("token",request,"idempotency-key-0001","site-a",signal)
      :api.checkIntent!("token",request,"idempotency-key-0001","site-a",signal,"original")
    await expect(result).rejects.toMatchObject({failure:{kind:"invalid-response",code:"INTENT_CONFLICT"}})
  })
  it.each([201,202,204,206])("holds unexpected successful lookup status %s",async status=>{
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:async()=>new Response(null,{status})})
    await expect(api.getCheckout("token","checkout-1")).rejects.toMatchObject({failure:{kind:"invalid-response"}})
  })
  const key="idempotency-key-0001",site="site-a",signal=new AbortController().signal
  const intent={revision:"original",checkoutId:request.checkoutId,installationId:site,cashier:"staff-cashier-a",shiftId:request.shiftId,tenderedSen:2000,state:"prepared"}
  it.each(["prepared","released"] as const)("accepts matching %s intent",async state=>{
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:(async()=>jsonResponse({...intent,state})) as typeof fetch})
    await expect(api.checkIntent!("token",request,key,site,signal,"original")).resolves.toBe(state)
    if(state==="prepared")await expect(api.checkIntent!("token",request,key,site,signal,"other")).rejects.toMatchObject({failure:{code:"INTENT_CONFLICT"}})
  })
  it.each([{...intent,state:"committed"},{...intent,state:"unknown"},{...intent,cashier:"other"},{...intent,checkoutId:"wrong"},null,[]])("rejects contradictory or malformed intent %j",async body=>{
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:(async()=>jsonResponse(body)) as typeof fetch})
    await expect(api.checkIntent!("token",request,key,site,signal)).rejects.toMatchObject({failure:{kind:"invalid-response",code:"INTENT_CONFLICT"}})
  })
  it("rejects malformed 201 prepare and malformed 200 lookup without allowing release",async()=>{
    const api=createCashierApi({baseUrl:"http://till.local",fetchImpl:(async()=>new Response("{",{status:201})) as typeof fetch})
    await expect(api.prepareIntent!("token",request,key,site,signal)).rejects.toMatchObject({failure:{code:"INTENT_CONFLICT"}})
    const lookup=createCashierApi({baseUrl:"http://till.local",fetchImpl:(async()=>new Response("{",{status:200})) as typeof fetch})
    await expect(lookup.getCheckout("token","checkout-1")).rejects.toMatchObject({failure:{kind:"invalid-response"}})
  })
})
