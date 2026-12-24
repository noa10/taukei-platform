import type {ApiErrorBody,CreateSaleRequest,SaleReceiptLine,SaleResponse} from "@taukei/contracts"

export const STATE_KEY_PREFIX="taukei.cashier.v3:"
export const TOKEN_KEY_PREFIX="taukei.cashier.token.v3:"
export const ENDPOINT_PIN_KEY_PREFIX="taukei.cashier.pin.v3:"
export const LEGACY_STORAGE_KEY="taukei.cashier.v1"
export const LEGACY_V2_STATE_KEY_PREFIX="taukei.cashier.v2:"
export const SHIFT_ID="shift-synthetic-001"
export const SLICE_TOTAL_SEN=1_500

export interface CashierScope {
  target:string
  installationId:string
}

export function scopeStorageKey(prefix:string,target:string,installationId:string):string {
  return `${prefix}${encodeURIComponent(JSON.stringify([target,installationId]))}`
}

export function endpointPinStorageKey(target:string):string {
  return `${ENDPOINT_PIN_KEY_PREFIX}${encodeURIComponent(target)}`
}

export type PendingPhase="sending"|"checking"|"reconciliation"
export type TokenStatus="none"|"unverified"|"verifying"|"verified"|"invalid"|"unavailable"

export interface PendingSale {
  target:string
  installationId:string
  brandName:string
  checkoutId:string
  idempotencyKey:string
  request:CreateSaleRequest
  revision?:string
  inspectingReceipt?:true
  retryConsumed?:true
  cancelledBeforeCash?:true
  awaitingCash?:boolean
  /** Durable contradiction observed before cash confirmation; never release automatically. */
  preCashConflict?:CashierFailure
  phase:PendingPhase
  startedAt:string
  originalReply:SaleResponse|null
}

export interface CashierFailure {
  kind:"http"|"network"|"timeout"|"invalid-response"|"validation"|"auth"|"storage"
  code?:string
  message:string
  status?:number
}

export interface CashierState {
  version:3
  target:string
  installationId:string
  pending:PendingSale|null
  receipt:SaleResponse|null
  receiptBrandName:string|null
  failure:CashierFailure|null
}

export interface HealthInfo {
  service:"api"
  status:"ready"
  installationId:string
  brandName:string
}

export interface CashierSnapshot {
  state:CashierState
  target:string
  expectedInstallationId:string|null
  installationId:string|null
  tokenSet:boolean
  tokenStatus:TokenStatus
  apiReady:boolean
  busy:boolean
  health:HealthInfo|null
  healthError:string|null
  blocked:boolean
  canRetryCreation:boolean
  receiptUnsaved:boolean
  sessionError:string|null
  coordinationError:string|null
}

export interface KeyValueStore {
  getItem(key:string):string|null
  setItem(key:string,value:string):void
  removeItem(key:string):void
  readonly length?:number
  key?(index:number):string|null
}

export type {ApiErrorBody,CreateSaleRequest,SaleReceiptLine,SaleResponse}
