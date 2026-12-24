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
  return /^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$/.test(value)
}
