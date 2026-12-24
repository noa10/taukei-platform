import {
  SLICE_TOTAL_SEN,
  type CashierFailure,type CreateSaleRequest,type PendingSale,type SaleReceiptLine,type SaleResponse,
} from "./types"

export function isRecord(value:unknown):value is Record<string,unknown> {
  return typeof value==="object"&&value!==null
}

function isNonNegativeInteger(value:unknown):value is number {
  return Number.isSafeInteger(value)&&(value as number)>=0
}

function isPositiveInteger(value:unknown):value is number {
  return Number.isSafeInteger(value)&&(value as number)>0
}

function isNonEmptyString(value:unknown):value is string {
  return typeof value==="string"&&value.length>0
}

function isModifier(value:unknown):value is SaleReceiptLine["modifiers"][number] {
  return isRecord(value)&&isNonEmptyString(value.id)&&isNonEmptyString(value.name)&&isNonNegativeInteger(value.priceSen)
}

function isReceiptLine(value:unknown):value is SaleReceiptLine {
  if(!isRecord(value)||!isPositiveInteger(value.lineNumber)||!isPositiveInteger(value.quantity))return false
  if(!isNonEmptyString(value.productId)||!isNonEmptyString(value.name))return false
  if(!isNonNegativeInteger(value.unitPriceSen)||!isNonNegativeInteger(value.lineTotalSen))return false
  if(!Array.isArray(value.modifiers)||!value.modifiers.every(isModifier))return false
  const modifierTotal=value.modifiers.reduce((sum,modifier)=>sum+modifier.priceSen,0)
  if(modifierTotal>value.unitPriceSen)return false
  return value.lineTotalSen===value.unitPriceSen*value.quantity
}

export function isSaleResponse(value:unknown):value is SaleResponse {
  if(!isRecord(value)||value.status!=="paid")return false
  const required=["saleId","receiptId","orderId","orderNumber","businessDate"]
  if(!required.every(key=>isNonEmptyString(value[key])))return false
  if(!isNonNegativeInteger(value.totalSen)||!isNonNegativeInteger(value.tenderedSen)||!isNonNegativeInteger(value.changeSen))return false
  if(!Array.isArray(value.lines)||value.lines.length===0||!value.lines.every(isReceiptLine))return false
  const lineTotal=(value.lines as SaleReceiptLine[]).reduce((sum,line)=>sum+line.lineTotalSen,0)
  return value.totalSen===lineTotal
    &&value.tenderedSen>=value.totalSen
    &&value.changeSen===value.tenderedSen-value.totalSen
}

export function isCreateSaleRequest(value:unknown):value is CreateSaleRequest {
  if(!isRecord(value)||!isNonEmptyString(value.checkoutId)||!isNonEmptyString(value.shiftId))return false
  if(!Array.isArray(value.items)||value.items.length===0)return false
  const itemsValid=value.items.every(item=>{
    if(!isRecord(item)||!isNonEmptyString(item.productId)||!isPositiveInteger(item.quantity))return false
    if(item.modifierIds===undefined)return true
    return Array.isArray(item.modifierIds)&&item.modifierIds.every(isNonEmptyString)
  })
  if(!itemsValid||!isRecord(value.payment))return false
  return value.payment.method==="cash"&&isNonNegativeInteger(value.payment.tenderedSen)
}

export function isPendingSale(value:unknown):value is PendingSale {
  if(!isRecord(value)||!isNonEmptyString(value.target)||!isNonEmptyString(value.installationId))return false
  if(!isNonEmptyString(value.brandName)||!isNonEmptyString(value.checkoutId))return false
  if(typeof value.idempotencyKey!=="string"||value.idempotencyKey.length<16||value.idempotencyKey.length>200)return false
  if(value.retryConsumed!==undefined&&value.retryConsumed!==true)return false
  if(value.inspectingReceipt!==undefined&&value.inspectingReceipt!==true)return false
  if(value.revision!==undefined&&(typeof value.revision!=="string"||!value.revision||value.revision.length>128))return false
  if(value.cancelledBeforeCash!==undefined&&value.cancelledBeforeCash!==true)return false
  if(value.awaitingCash!==undefined&&typeof value.awaitingCash!=="boolean")return false
  if(value.preCashConflict!==undefined&&(value.awaitingCash!==true||value.phase!=="reconciliation"||!isCashierFailure(value.preCashConflict)))return false
  if(value.phase!=="sending"&&value.phase!=="checking"&&value.phase!=="reconciliation")return false
  if(typeof value.startedAt!=="string"||Number.isNaN(Date.parse(value.startedAt)))return false
  if(value.originalReply!==null&&!isSaleResponse(value.originalReply))return false
  return isCreateSaleRequest(value.request)&&value.request.checkoutId===value.checkoutId
}

export function isCashierFailure(value:unknown):value is CashierFailure {
  if(!isRecord(value)||typeof value.message!=="string")return false
  if(!["http","network","timeout","invalid-response","validation","auth","storage"].includes(value.kind as string))return false
  if(value.code!==undefined&&typeof value.code!=="string")return false
  if(value.status!==undefined&&!Number.isInteger(value.status))return false
  return true
}

export function matchesPendingSale(pending:PendingSale,sale:SaleResponse):boolean {
  if(!isSaleResponse(sale))return false
  if(sale.totalSen!==SLICE_TOTAL_SEN)return false
  if(sale.tenderedSen!==pending.request.payment.tenderedSen)return false
  if(sale.lines.length!==pending.request.items.length)return false
  return pending.request.items.every((item,index)=>{
    const line=sale.lines[index]
    if(!line||line.productId!==item.productId||line.quantity!==item.quantity)return false
    if(line.unitPriceSen!==SLICE_TOTAL_SEN||line.modifiers.some(m=>m.priceSen!==300))return false
    const expected=[...(item.modifierIds??[])].sort()
    const actual=line.modifiers.map(modifier=>modifier.id).sort()
    return expected.length===actual.length&&expected.every((id,modifierIndex)=>id===actual[modifierIndex])
  })
}

function canonicalModifiers(line:SaleReceiptLine):string {
  return JSON.stringify(
    [...line.modifiers]
      .sort((left,right)=>left.id.localeCompare(right.id))
      .map(modifier=>[modifier.id,modifier.name,modifier.priceSen]),
  )
}

export function receiptsEqual(left:SaleResponse,right:SaleResponse):boolean {
  if(!isSaleResponse(left)||!isSaleResponse(right))return false
  if(left.saleId!==right.saleId||left.receiptId!==right.receiptId||left.orderId!==right.orderId)return false
  if(left.orderNumber!==right.orderNumber||left.businessDate!==right.businessDate)return false
  if(left.totalSen!==right.totalSen||left.tenderedSen!==right.tenderedSen||left.changeSen!==right.changeSen)
    return false
  if(left.lines.length!==right.lines.length)return false
  return left.lines.every((line,index)=>{
    const other=right.lines[index]
    if(!other||line.lineNumber!==other.lineNumber||line.productId!==other.productId||line.name!==other.name)
      return false
    if(line.quantity!==other.quantity||line.unitPriceSen!==other.unitPriceSen
      ||line.lineTotalSen!==other.lineTotalSen)
      return false
    return canonicalModifiers(line)===canonicalModifiers(other)
  })
}
