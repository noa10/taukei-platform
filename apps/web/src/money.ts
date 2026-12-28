const RINGGIT=/^(?:RM\s*)?(\d{1,3}(?:,\d{3})*|\d+)(?:\.(\d{1,2}))?$/i
const MAX_SEN=2_000_000_000

export function parseCashToSen(input:string):number|null {
  return parseAmount(input,MAX_SEN)
}

export function parseStationCash(input:string):number|null {
  return parseAmount(input,2_147_483_647)
}

function parseAmount(input:string,limit:number):number|null {
  const match=RINGGIT.exec(input.trim())
  if(!match)return null
  const ringgit=Number(match[1].replaceAll(",",""))
  const sen=ringgit*100+Number((match[2]??"").padEnd(2,"0")||"0")
  return Number.isSafeInteger(sen)&&sen<=limit?sen:null
}

export function formatSen(sen:number):string {
  const whole=Math.trunc(sen/100)
  const fraction=String(Math.abs(sen)%100).padStart(2,"0")
  const sign=sen<0?"-":""
  const magnitude=Math.abs(whole).toString().replace(/\B(?=(\d{3})+(?!\d))/g,",")
  return `${sign}RM${magnitude}.${fraction}`
}
