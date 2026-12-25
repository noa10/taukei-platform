import {parseCashToSen,formatSen} from "./money"
import {isRecord} from "./validation"

export function businessDay(now:Date):string {
  const date = new Intl.DateTimeFormat("sv-SE",{timeZone:"Asia/Kuala_Lumpur"}).format(now)
  return date
}

export function validDay(day:string):boolean {
  if(!/^(?!0000)\d{4}-\d{2}-\d{2}$/.test(day))return false
  const date = new Date(day+"T00:00:00Z")
  return Number.isFinite(date.getTime()) && date.toISOString().startsWith(day)
}

function amount(value:unknown):value is number {
  return typeof value==="number" && Number.isSafeInteger(value) && value>=0
}

export function summary(data:unknown,day:string) {
  if(!validDay(day)||!isRecord(data)||data.businessDate!==day)throw Error("Invalid business date")
  const {saleCount,totalSen,tenderedSen,changeSen}=data
  if(!amount(saleCount)||!amount(totalSen)||!amount(tenderedSen)||!amount(changeSen)
    ||tenderedSen-totalSen!==changeSen || (saleCount===0 && tenderedSen!==0))
    throw Error("Invalid totals")
  return {saleCount,totalSen,tenderedSen,changeSen}
}

export function validId(value:string):boolean {
  return /^[A-Za-z0-9_-]{1,128}$/.test(value)
}

export function checkedIntent(data:unknown,id:string,installation:string) {
  if(!isRecord(data)||data.checkoutId!==id||data.installationId!==installation
    ||typeof data.revision!=="string"||!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(data.revision)
    ||typeof data.cashier!=="string"||!validId(data.cashier)||typeof data.shiftId!=="string"||!validId(data.shiftId)
    ||typeof data.preparedAt!=="string"||!data.preparedAt.includes("T")||!Number.isFinite(Date.parse(data.preparedAt))
    ||!amount(data.tenderedSen)||!(data.state==="prepared"||data.state==="released"||data.state==="committed"))
    throw Error("Invalid checkout intent evidence")
  let audit:{manager:string;releasedAt:string;reason:string}|undefined
  if(data.state==="released"){
    const a=data.audit
    if(!isRecord(a)||typeof a.manager!=="string"||!validId(a.manager)
      ||typeof a.releasedAt!=="string"||!Number.isFinite(Date.parse(a.releasedAt))
      ||typeof a.reason!=="string"||a.reason.trim().length<8||a.reason.length>240)throw Error("Invalid release evidence")
    audit={manager:a.manager,releasedAt:a.releasedAt,reason:a.reason}
  }
  return {checkoutId:id,installationId:installation,revision:data.revision,cashier:data.cashier,
    shiftId:data.shiftId,preparedAt:data.preparedAt,tenderedSen:data.tenderedSen,state:data.state,audit}
}

export function cashCheck(value:string,expected:number):string {
  if(!value.trim())return ""
  const counted=parseCashToSen(value)
  if(counted===null)return "Enter a valid cash amount with up to two decimal places."
  const delta=counted-expected
  if(delta===0)return "Count matches recorded sales."
  return (delta<0?"Short by ":"Over by ")+formatSen(Math.abs(delta))+". Recount and investigate before closing."
}
