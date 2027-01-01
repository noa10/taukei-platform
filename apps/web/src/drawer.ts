import {parseStationCash} from './money'
import {validId} from './review'
import {isRecord} from './validation'

function sen(n:unknown):n is number {
  return typeof n==='number'&&Number.isSafeInteger(n)&&n>=0&&n<=2147483647
}

export function checkedDrawer(data:unknown,installationId:string,shiftId:string){
  if(!isRecord(data)||data.installationId!==installationId||data.shiftId!==shiftId)throw Error('Wrong drawer')
  const {observed,openingSen,webSen,counterSen,cashSalesSen,movementSen,expectedSen,state,countedSen,varianceSen,eventId}=data
  if(typeof observed!=='string'||!/^\d{1,19}:\d{1,19}$/.test(observed)||!sen(openingSen)||!sen(webSen)||!sen(counterSen)||
    !sen(cashSalesSen)||webSen+counterSen!==cashSalesSen||typeof movementSen!=='number'||!Number.isSafeInteger(movementSen)||
    !sen(expectedSen)||openingSen+cashSalesSen+movementSen!==expectedSen)throw Error('Invalid balance')
  const base={installationId,shiftId,observed,openingSen,webSen,counterSen,cashSalesSen,movementSen,expectedSen,eventId}
  if(state==='open'&&countedSen===undefined&&varianceSen===undefined)return {...base,state,countedSen,varianceSen} as const
  if((state!=='balanced'&&state!=='hold'&&state!=='resolved')||!sen(countedSen)||typeof varianceSen!=='number'||
    countedSen-expectedSen!==varianceSen||(state==='balanced')!==(varianceSen===0))throw Error('Invalid close')
  return {...base,state,countedSen,varianceSen} as const
}

export function drawerEvent(drawer:ReturnType<typeof checkedDrawer>,float:string,value:string,action:string,note:string){
  const amount=parseStationCash(value)
  const reason=note.trim()
  if(drawer.state!=='open'||parseStationCash(float)!==drawer.openingSen)throw Error('Opening float differs. Stop and investigate.')
  if(!['in','out','count'].includes(action)||amount===null||reason.length<8||reason.length>240||reason.includes('\0'))throw Error('Check amount and evidence.')
  const amountSen=action==='out'?-amount:amount
  if(action!=='count'&&(!amountSen||!sen(drawer.expectedSen+amountSen)))throw Error('Movement must be nonzero and leave a valid balance.')
  return {installationId:drawer.installationId,observed:drawer.observed,eventId:crypto.randomUUID(),kind:action==='count'?'count':'movement',amountSen,reason}
}

export function checkedHistory(rows:unknown,totals:{saleCount:number,totalSen:number,tenderedSen:number,changeSen:number}){
  if(!Array.isArray(rows)||rows.length!==totals.saleCount)throw Error('Incomplete history')
  const seen=new Set<string>()
  let sales=0,tendered=0,change=0
  const transactions=rows.map((row:unknown)=>{
    if(!isRecord(row))throw Error('Invalid transaction')
    const {receiptId,orderNumber,cashierId,paidAt,totalSen,tenderedSen,changeSen}=row
    if(typeof receiptId!=='string'||!validId(receiptId)||seen.has(receiptId)||typeof orderNumber!=='string'||!/^\d+$/.test(orderNumber)||
      typeof cashierId!=='string'||!cashierId||typeof paidAt!=='string'||!Number.isFinite(Date.parse(paidAt))||
      !sen(totalSen)||!sen(tenderedSen)||!sen(changeSen)||tenderedSen-totalSen!==changeSen)throw Error('Invalid transaction')
    seen.add(receiptId)
    sales+=totalSen;tendered+=tenderedSen;change+=changeSen
    return {receiptId,orderNumber,cashierId,paidAt,totalSen,tenderedSen,changeSen}
  })
  if(sales!==totals.totalSen||tendered!==totals.tenderedSen||change!==totals.changeSen)throw Error('History differs from totals')
  return transactions
}
