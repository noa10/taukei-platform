import {
  LEGACY_STORAGE_KEY,LEGACY_V2_STATE_KEY_PREFIX,STATE_KEY_PREFIX,TOKEN_KEY_PREFIX,
  endpointPinStorageKey,scopeStorageKey,type CashierState,KeyValueStore,
} from "./types"
import {isCashierFailure,isPendingSale,isRecord,isSaleResponse} from "./validation"

export function stateStorageKey(target:string,installationId:string):string {
  return scopeStorageKey(STATE_KEY_PREFIX,target,installationId)
}

export function tokenStorageKey(target:string,installationId:string):string {
  return scopeStorageKey(TOKEN_KEY_PREFIX,target,installationId)
}

export function emptyCashierState(target:string,installationId:string):CashierState {
  return {version:3,target,installationId,pending:null,receipt:null,receiptBrandName:null,failure:null}
}

export interface CashierStateInspection {
  state:CashierState
  corrupt:boolean
}

export function inspectCashierState(
  storage:KeyValueStore,target:string,installationId:string,
):CashierStateInspection {
  const empty=emptyCashierState(target,installationId)
  if(!target||!installationId)return {state:empty,corrupt:true}
  let raw:string|null
  try {
    raw=storage.getItem(stateStorageKey(target,installationId))
  } catch {
    return {state:empty,corrupt:true}
  }
  if(raw===null)return {state:empty,corrupt:false}
  let parsed:unknown
  try {
    parsed=JSON.parse(raw)
  } catch {
    return {state:empty,corrupt:true}
  }
  if(!isRecord(parsed)||parsed.version!==3||parsed.target!==target||parsed.installationId!==installationId)
    return {state:empty,corrupt:true}
  const receipt=parsed.receipt??null
  const pending=parsed.pending??null
  const failure=parsed.failure??null
  const brand=parsed.receiptBrandName??null
  if(receipt!==null&&!isSaleResponse(receipt))
    return {state:empty,corrupt:true}
  if(pending!==null&&(!isPendingSale(pending)
    ||pending.target!==target||pending.installationId!==installationId))
    return {state:empty,corrupt:true}
  if(failure!==null&&!isCashierFailure(failure))
    return {state:empty,corrupt:true}
  if(receipt!==null&&pending!==null)
    return {state:empty,corrupt:true}
  if(receipt!==null&&(typeof brand!=="string"||brand.length===0))
    return {state:empty,corrupt:true}
  if(receipt===null&&brand!==null)
    return {state:empty,corrupt:true}
  if(pending===null&&failure!==null)
    return {state:empty,corrupt:true}
  return {
    state:{
      version:3,
      target,
      installationId,
      pending:pending===null?null:pending as CashierState["pending"],
      receipt:receipt===null?null:receipt as CashierState["receipt"],
      receiptBrandName:brand===null?null:brand as string,
      failure:failure===null?null:failure as CashierState["failure"],
    },
    corrupt:false,
  }
}

export function loadCashierState(storage:KeyValueStore,target:string,installationId:string):CashierState {
  return inspectCashierState(storage,target,installationId).state
}

export function saveCashierState(storage:KeyValueStore,state:CashierState):void {
  if(!state.target||!state.installationId||state.version!==3)
    throw new Error("Invalid till state scope.")
  storage.setItem(stateStorageKey(state.target,state.installationId),JSON.stringify(state))
}

export interface EndpointPinInspection {
  installationId:string|null
  corrupt:boolean
}

export function inspectEndpointPin(storage:KeyValueStore,target:string):EndpointPinInspection {
  if(!target)return {installationId:null,corrupt:true}
  let raw:string|null
  try {
    raw=storage.getItem(endpointPinStorageKey(target))
  } catch {
    return {installationId:null,corrupt:true}
  }
  if(raw===null)return {installationId:null,corrupt:false}
  try {
    const parsed:unknown=JSON.parse(raw)
    if(!isRecord(parsed)||parsed.version!==1||parsed.target!==target
      ||typeof parsed.installationId!=="string"||parsed.installationId.length===0)
      return {installationId:null,corrupt:true}
    return {installationId:parsed.installationId,corrupt:false}
  } catch {
    return {installationId:null,corrupt:true}
  }
}

export function saveEndpointPin(storage:KeyValueStore,target:string,installationId:string):void {
  storage.setItem(endpointPinStorageKey(target),JSON.stringify({version:1,target,installationId}))
}

function legacyV1Unresolved(storage:KeyValueStore):boolean {
  try {
    const raw=storage.getItem(LEGACY_STORAGE_KEY)
    if(raw===null)return false
    const parsed:unknown=JSON.parse(raw)
    if(!isRecord(parsed))return true
    return parsed.pending!==null||parsed.receipt!==null
  } catch {
    return true
  }
}

function legacyV2Unresolved(storage:KeyValueStore):boolean {
  const length=storage.length
  if(typeof length!=="number"||typeof storage.key!=="function")return false
  for(let index=0;index<length;index+=1){
    let key:string|null
    try {
      key=storage.key(index)
    } catch {
      return true
    }
    if(key===null||!key.startsWith(LEGACY_V2_STATE_KEY_PREFIX))continue
    try {
      const parsed:unknown=JSON.parse(storage.getItem(key)??"")
      if(!isRecord(parsed)||parsed.version!==2)return true
      if((parsed.pending??null)!==null||(parsed.receipt??null)!==null)return true
    } catch {
      return true
    }
  }
  return false
}

export function hasUnresolvedLegacyState(storage:KeyValueStore):boolean {
  return legacyV1Unresolved(storage)||legacyV2Unresolved(storage)
}

export function loadStaffToken(storage:KeyValueStore,target:string,installationId:string):string {
  try {
    return storage.getItem(tokenStorageKey(target,installationId))?.trim()??""
  } catch {
    return ""
  }
}

export function saveStaffToken(storage:KeyValueStore,target:string,installationId:string,token:string):void {
  storage.setItem(tokenStorageKey(target,installationId),token)
}

export function clearStaffToken(storage:KeyValueStore,target:string,installationId:string):void {
  storage.removeItem(tokenStorageKey(target,installationId))
}
