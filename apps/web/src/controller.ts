import {CashierApiError,CashierRequestCancelled,createCashierApi,type CashierApi} from "./api"
import {createDefaultCoordinator,type CashierCoordinator} from "./coordination"
import {formatSen,parseCashToSen} from "./money"
import {
  clearStaffToken,emptyCashierState,hasUnresolvedLegacyState,inspectCashierState,
  inspectEndpointPin,loadStaffToken,saveCashierState,saveEndpointPin,saveStaffToken,
} from "./store"
import {
  SHIFT_ID,SLICE_TOTAL_SEN,
  type CashierFailure,CashierSnapshot,CashierState,CreateSaleRequest,HealthInfo,KeyValueStore,
  type PendingPhase,PendingSale,SaleResponse,TokenStatus,
} from "./types"
import {matchesPendingSale,receiptsEqual} from "./validation"

export {SLICE_TOTAL_SEN} from "./types"
const STORAGE_FAILURE_MESSAGE="The till could not save this checkout. No payment request was sent."
const STORAGE_RECEIPT_MESSAGE="The receipt arrived, but this browser could not store it. Keep this screen open and retry saving it, or check the original payment. Do not start a new sale."
const STORAGE_REPLY_MESSAGE="The payment reply arrived but could not be saved. Keep this screen open; the till will only apply a receipt if the authenticated original-checkout lookup matches it."
const LOCKED_MESSAGE="The saved payment data on this till could not be read. Do not collect cash until a manager reconciles it."
const LOCKED_LEGACY_MESSAGE="An earlier till build saved an unscoped or unscoped-version payment. Do not collect cash until a manager reconciles it and clears this browser's till data."
const LOCK_FAILURE_MESSAGE="The till could not open its shared browser lock. Payment and recovery are paused."
const CHECKOUT_MISMATCH_MESSAGE="The API returned a receipt that does not match this saved checkout. It was not applied; check the saved payment before collecting cash."
const IDENTITY_MISMATCH_MESSAGE="The API's payment reply did not match its authenticated original-checkout lookup. Neither receipt was applied; do not collect cash again until this is reconciled."
const SAVED_REPLY_NOT_FOUND_MESSAGE="A payment reply was saved, but the authenticated original-checkout lookup found no record. The saved reply is preserved, but it cannot be applied automatically. Do not collect cash again; a manager must reconcile this payment."
const UNSAVED_RECEIPT_NOT_FOUND_MESSAGE="A receipt is visible on this till, but the authenticated original-checkout lookup found no payment record. Keep the receipt visible; do not collect cash again until a manager reconciles it."
const RECONCILIATION_FOUND_MESSAGE="A payment record was found for this checkout, but this saved sale previously conflicted or was rejected. Its receipt cannot be applied automatically. Do not collect cash again; a manager must reconcile the original sale."
const COLD_LOOKUP_MESSAGE="This saved checkout was loaded from browser storage. Its authenticated lookup found no payment record, so it cannot be retried from this reloaded till. Do not collect cash again until a manager reconciles the saved checkout."
const STORAGE_TRANSITION_MESSAGE="The till could not save a safe payment state. Keep this screen open, do not collect cash again, and ask a manager to reconcile the saved checkout."
const INTERRUPTED_INSPECTION_MESSAGE="Interrupted receipt inspection. Manager review required."


export interface CashierControllerOptions {
  storage:KeyValueStore
  api?:CashierApi
  coordinator?:CashierCoordinator
  expectedInstallationId?:string|null
  now?:()=>Date
  nextId?:()=>string
}

interface Operation {
  id:number
  controller:AbortController
  signal:AbortSignal
}

interface UnwrittenReconciliation {
  installationId:string
  pending:PendingSale
  failure:CashierFailure|null
}

type PendingKey=Pick<PendingSale,"installationId"|"checkoutId"|"idempotencyKey">

function samePendingKey(left:PendingKey|null,right:PendingKey|null):boolean {
  return Boolean(left&&right
    &&left.installationId===right.installationId
    &&left.checkoutId===right.checkoutId
    &&left.idempotencyKey===right.idempotencyKey)
}

function failureFromError(error:unknown):CashierFailure {
  if(error instanceof CashierApiError)return error.failure
  return {kind:"network",message:"The till could not reach the API. Check the saved payment before collecting again."}
}

function preCashConflictEvidence(failure:CashierFailure|null):CashierFailure|undefined {
  if(!failure)return undefined
  return failure.status===409||(failure.kind==="invalid-response"&&!failure.code)
    ||["RECEIPT_MISMATCH","RECEIPT_IDENTITY_MISMATCH","PRE_CASH_RECEIPT","INTENT_CONFLICT"].includes(failure.code??"")?failure:undefined
}

function samePendingIdentity(left:PendingSale,right:PendingSale):boolean {
  return left.target===right.target
    &&left.installationId===right.installationId
    &&left.checkoutId===right.checkoutId
    &&left.idempotencyKey===right.idempotencyKey
    &&left.brandName===right.brandName
    &&left.startedAt===right.startedAt
    &&JSON.stringify(left.request)===JSON.stringify(right.request)
}

export class CashierController {
  private readonly storage:KeyValueStore
  private readonly api:CashierApi
  private readonly coordinator:CashierCoordinator
  private readonly now:()=>Date
  private readonly nextId:()=>string
  private readonly unsubscribe:()=>void
  private readonly target:string
  private readonly expectedInstallationId:string|null
  private state:CashierState
  private installationId:string|null=null
  private token=""
  private tokenStatus:TokenStatus="none"
  private blocked=false
  private unwrittenReconciliation:UnwrittenReconciliation|null=null
  private verifiedMiss:PendingKey|null=null
  private sessionPending:PendingKey|null=null
  private lookupOnlyPending:PendingKey|null=null
  private busy=false
  private health:HealthInfo|null=null
  private healthError:string|null=null
  private sessionError:string|null=null
  private lockError:string|null=null
  private opSeq=0
  private activeController:AbortController|null=null
  private readonly listeners=new Set<(snapshot:CashierSnapshot)=>void>()

  private get tokenSet():boolean {
    return this.token.length>0
  }

  constructor(options:CashierControllerOptions) {
    this.storage=options.storage
    this.api=options.api??createCashierApi()
    this.target=this.api.target
    this.expectedInstallationId=options.expectedInstallationId?.trim()||null
    this.coordinator=options.coordinator??createDefaultCoordinator()
    this.now=options.now??(()=>new Date())
    this.nextId=options.nextId??(()=>globalThis.crypto.randomUUID())
    this.state=emptyCashierState(this.target,"")
    this.unsubscribe=this.coordinator.subscribe((target,installationId)=>{
      this.handleExternalChange(target,installationId)
    })
  }

  dispose():void {
    this.unsubscribe()
    this.invalidateOperation()
    this.listeners.clear()
  }

  snapshot():CashierSnapshot {
    const pending=this.state.pending
    const installed=this.installationId
    return {
      state:{...this.state},
      target:this.target,
      expectedInstallationId:this.expectedInstallationId,
      installationId:installed,
      tokenSet:this.tokenSet,
      tokenStatus:this.tokenStatus,
      apiReady:Boolean(this.health&&installed&&this.health.installationId===installed),
      busy:this.busy,
      health:this.health,
      healthError:this.healthError,
      blocked:this.blocked,
      canRetryCreation:this.retryCreationAllowed(),
      receiptUnsaved:Boolean(this.state.receipt&&pending),
      sessionError:this.sessionError,
      coordinationError:this.lockError,
    }
  }

  subscribe(listener:(snapshot:CashierSnapshot)=>void):()=>void {
    this.listeners.add(listener)
    return()=>{this.listeners.delete(listener)}
  }

  private emit():void {
    const snapshot=this.snapshot()
    for(const listener of [...this.listeners])listener(snapshot)
  }

  private beginOperation():Operation {
    this.activeController?.abort()
    const controller=new AbortController()
    this.activeController=controller
    return {id:++this.opSeq,controller,signal:controller.signal}
  }

  private isCurrent(opId:number):boolean {
    return opId===this.opSeq
  }

  private verifiedSessionMatches(op:Operation,installationId:string,token:string):boolean {
    return this.isCurrent(op.id)
      &&this.installationId===installationId
      &&this.token===token
      &&this.tokenStatus==="verified"
      &&Boolean(this.health&&this.health.installationId===installationId)
  }

  private operationOwnsInstallation(op:Operation,installationId:string):boolean {
    return this.isCurrent(op.id)&&this.installationId===installationId
  }

  private invalidateOperation():void {
    this.opSeq+=1
    this.activeController?.abort()
    this.activeController=null
  }

  private finishOperation(op:Operation):void {
    if(this.activeController===op.controller)this.activeController=null
  }

  private persist(next:CashierState):boolean {
    try {
      saveCashierState(this.storage,next)
      return true
    } catch {
      return false
    }
  }

  private blockInMemory(message:string):void {
    this.blocked=true
    const held=this.unwrittenReconciliation
    const base=held
      ?this.pendingStateForDisk(held.pending,held.failure)
      :this.state
    const unsavedReceipt=this.state.receipt
    const unsavedBrand=this.state.receiptBrandName
    const unsavedPending=this.state.pending
    const keepUnsavedReceipt=Boolean(unsavedReceipt&&unsavedBrand&&unsavedPending&&base.pending
      &&samePendingIdentity(unsavedPending,base.pending))
    this.state=base.pending||base.receipt
      ?{
        ...base,
        receipt:keepUnsavedReceipt?unsavedReceipt:base.receipt,
        receiptBrandName:keepUnsavedReceipt?unsavedBrand:base.receiptBrandName,
        failure:{kind:"storage",message},
      }
      :{
        ...emptyCashierState(this.target,this.installationId??""),
        failure:{kind:"storage",message},
      }
    this.emit()
  }

  private retryCreationAllowed():boolean {
    const pending=this.state.pending
    const failure=this.state.failure
    return Boolean(
      pending
      &&samePendingKey(this.verifiedMiss,this.pendingKey(pending))
      &&!pending.retryConsumed
      &&!pending.inspectingReceipt
      &&pending.phase==="checking"
      &&pending.originalReply===null
      &&!pending.awaitingCash
      &&!pending.preCashConflict
      &&!this.isLookupOnly(pending)
      &&failure?.kind==="http"
      &&failure.status===404
      &&failure.code==="CHECKOUT_NOT_FOUND"
      &&!this.state.receipt
      &&!this.blocked,
    )
  }

  private pendingKey(pending:PendingSale):PendingKey {
    return {installationId:pending.installationId,checkoutId:pending.checkoutId,idempotencyKey:pending.idempotencyKey}
  }

  private isLookupOnly(pending:PendingSale):boolean {
    return samePendingKey(this.lookupOnlyPending,this.pendingKey(pending))
  }

  private pendingStateForDisk(pending:PendingSale,failure:CashierFailure|null):CashierState {
    // Dismissal, including older cancelledBeforeCash flags, cannot establish
    // whether physical handover started. Preserve the hold across restarts.
    if(pending.awaitingCash){
      const prior=this.state.pending&&samePendingIdentity(this.state.pending,pending)
        ?this.state.pending.preCashConflict??preCashConflictEvidence(this.state.failure)
        :undefined
      // Older builds collapsed contradictory receipts into a generic hold.
      const legacy=pending.phase==="reconciliation"
        ?{kind:"invalid-response" as const,message:"Earlier checkout evidence is ambiguous. Keep this till held for manager reconciliation."}
        :undefined
      const conflict=pending.preCashConflict??prior??preCashConflictEvidence(failure)??legacy
      if(conflict){pending={...pending,phase:"reconciliation",preCashConflict:conflict};failure=conflict}
    }
    return {
      version:3,target:this.target,installationId:pending.installationId,
      pending,receipt:null,receiptBrandName:null,failure,
    }
  }

  private receiptResolvesHeldCheckout(receipt:SaleResponse,brandName:string|null,held:UnwrittenReconciliation):boolean {
    const reply=held.pending.originalReply
    return Boolean(
      reply
      &&!held.pending.awaitingCash
      &&!held.pending.preCashConflict
      &&!held.pending.inspectingReceipt
      &&brandName===held.pending.brandName
      &&matchesPendingSale(held.pending,receipt)
      &&receiptsEqual(reply,receipt),
    )
  }

  private heldVisibleReceipt(
    held:UnwrittenReconciliation,
    receipt:SaleResponse|null,
    brandName:string|null,
    pending:PendingSale|null,
  ):{receipt:SaleResponse;brandName:string}|null {
    if(receipt&&brandName&&pending&&samePendingIdentity(pending,held.pending)){
      return {receipt,brandName}
    }
    return null
  }

  private commitPendingState(next:CashierState):boolean {
    const unsavedReceipt=this.state.receipt
    const unsavedBrand=this.state.receiptBrandName
    const unsavedPending=this.state.pending
    const keepUnsavedReceipt=Boolean(unsavedReceipt&&unsavedBrand&&unsavedPending&&next.pending
      &&samePendingIdentity(unsavedPending,next.pending))
    if(!this.persist(next)){
      if(next.pending?.phase==="reconciliation"){
        this.unwrittenReconciliation={
          installationId:next.pending.installationId,
          pending:{...next.pending,phase:"reconciliation"},
          failure:next.failure,
        }
      }
      return false
    }
    this.unwrittenReconciliation=null
    this.state=keepUnsavedReceipt
      ?{...next,receipt:unsavedReceipt,receiptBrandName:unsavedBrand}
      :next
    return true
  }

  private loadScopedState(installationId:string,preserveTokenStatus:boolean):{stateChanged:boolean;tokenChanged:boolean} {
    const unsavedReceipt=this.state.receipt
    const unsavedPending=this.state.pending
    const unsavedBrand=this.state.receiptBrandName
    const unsavedFailure=this.state.failure
    const heldReconciliation=this.unwrittenReconciliation
    const heldHere=heldReconciliation&&heldReconciliation.installationId===installationId
      ?heldReconciliation
      :null
    const beforeState=JSON.stringify(this.state)
    const beforeToken=this.token
    const inspected=inspectCashierState(this.storage,this.target,installationId)
    const legacyUnresolved=hasUnresolvedLegacyState(this.storage)
    if(inspected.corrupt||legacyUnresolved){
      this.blocked=true
      const pendingToKeep=heldHere?.pending??unsavedPending
      const keepUnsaved=Boolean(
        unsavedReceipt&&unsavedBrand
        &&(!pendingToKeep||!unsavedPending||samePendingIdentity(unsavedPending,pendingToKeep)),
      )
      let keepReceipt=keepUnsaved?unsavedReceipt:null
      let keepBrand=keepUnsaved?unsavedBrand:null
      if(!keepReceipt&&heldHere){
        const visible=this.heldVisibleReceipt(heldHere,unsavedReceipt,unsavedBrand,unsavedPending)
        if(visible){
          keepReceipt=visible.receipt
          keepBrand=visible.brandName
        }
      }
      const base=pendingToKeep
        ?this.pendingStateForDisk(pendingToKeep,heldHere?.failure??unsavedFailure)
        :emptyCashierState(this.target,installationId)
      this.state={
        ...base,
        receipt:keepReceipt,
        receiptBrandName:keepBrand,
        failure:{kind:"storage",message:legacyUnresolved?LOCKED_LEGACY_MESSAGE:LOCKED_MESSAGE},
      }
    }else{
      this.blocked=false
      this.state=inspected.state
      const loadedPending=this.state.pending
      if(loadedPending){
        const key=this.pendingKey(loadedPending)
        // An inspection marker is durable evidence of an interrupted read.
        // Do not persist here: storage notifications can load during another lock holder's work.
        if(loadedPending.inspectingReceipt){
          this.state={...this.state,pending:{...loadedPending,phase:"reconciliation"},
            failure:{kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:INTERRUPTED_INSPECTION_MESSAGE}}
          this.lookupOnlyPending=key
        }else this.lookupOnlyPending=samePendingKey(this.sessionPending,key)?null:key
      }else{
        this.lookupOnlyPending=null
      }
      if(unsavedReceipt&&unsavedPending&&unsavedBrand&&!this.state.receipt&&this.state.pending
        &&samePendingIdentity(unsavedPending,this.state.pending)){
        const held=this.state.pending.phase==="reconciliation"
        this.state={
          ...this.state,receipt:unsavedReceipt,receiptBrandName:unsavedBrand,
          failure:held
            ?(this.state.failure??{kind:"http",code:"RECONCILIATION_REQUIRED",message:RECONCILIATION_FOUND_MESSAGE})
            :(unsavedFailure??this.state.failure),
        }
      }
      if(heldHere){
        // A loaded marker is normalized for display, not rewritten on disk.
        // Preserve unwritten conflict evidence until the raw saved record resolves it.
        const diskPending=inspected.state.pending
        const diskReceipt=inspected.state.receipt
        const durableHold=Boolean(
          diskPending
          &&diskPending.phase==="reconciliation"
          &&samePendingIdentity(diskPending,heldHere.pending)
          &&(!heldHere.pending.preCashConflict||Boolean(diskPending.preCashConflict)),
        )
        const verifiedReceipt=Boolean(
          !diskPending
          &&diskReceipt
          &&this.receiptResolvesHeldCheckout(diskReceipt,inspected.state.receiptBrandName,heldHere),
        )
        if(durableHold||verifiedReceipt){
          this.unwrittenReconciliation=null
        }else{
          const visible=this.heldVisibleReceipt(heldHere,unsavedReceipt,unsavedBrand,unsavedPending)
          const base=this.pendingStateForDisk(
            heldHere.pending,
            heldHere.failure??this.state.failure??{kind:"storage",message:STORAGE_TRANSITION_MESSAGE},
          )
          this.state={
            ...base,
            receipt:visible?.receipt??null,
            receiptBrandName:visible?.brandName??null,
          }
          this.blocked=true
        }
      }
    }
    const storedToken=loadStaffToken(this.storage,this.target,installationId)
    if(!preserveTokenStatus||storedToken!==this.token){
      this.token=storedToken
      this.tokenStatus=storedToken?"unverified":"none"
      if(!preserveTokenStatus||storedToken==="")this.sessionError=null
    }
    return {
      stateChanged:beforeState!==JSON.stringify(this.state),
      tokenChanged:beforeToken!==this.token,
    }
  }

  private adoptInstallation(installationId:string):void {
    if(installationId!==this.expectedInstallationId||this.installationId===installationId)return
    this.installationId=installationId
    this.token=""
    this.tokenStatus="none"
    this.sessionError=null
    this.lockError=null
    this.blocked=false
    this.unwrittenReconciliation=null
    this.sessionPending=null
    this.lookupOnlyPending=null
    this.health=null
    this.state=emptyCashierState(this.target,installationId)
    this.loadScopedState(installationId,false)
  }

  private handleExternalChange(target:string,installationId:string):void {
    const current=this.installationId
    if(!current||target!==this.target||installationId!==current)return
    const changed=this.loadScopedState(current,true)
    if(changed.stateChanged||changed.tokenChanged){
      if(this.busy)this.invalidateOperation()
      this.emit()
    }
  }

  private configurationFailure():CashierFailure|null {
    if(!this.target||!this.expectedInstallationId)
      return {
        kind:"invalid-response",
        code:"BACKEND_PIN_MISSING",
        message:"This till has no pinned backend installation. Set VITE_TAUKEI_INSTALLATION_ID to the installation shown by the API before taking payment.",
      }
    return null
  }

  private validateHealth(health:HealthInfo):CashierFailure|null {
    const configured=this.configurationFailure()
    if(configured)return configured
    if(health.installationId!==this.expectedInstallationId)
      return {
        kind:"invalid-response",
        code:"BACKEND_PIN_MISMATCH",
        message:`The API at ${this.target} is installation ${health.installationId}, but this till is pinned to ${this.expectedInstallationId}. No payment can be taken.`,
      }
    const pin=inspectEndpointPin(this.storage,this.target)
    if(pin.corrupt)
      return {
        kind:"storage",
        code:"BACKEND_PIN_CORRUPT",
        message:"The pinned backend identity on this till could not be read. Do not collect cash until a manager reconciles it.",
      }
    if(pin.installationId!==null&&pin.installationId!==health.installationId)
      return {
        kind:"invalid-response",
        code:"BACKEND_PIN_MISMATCH",
        message:`The API at ${this.target} returned installation ${health.installationId}, but this browser is pinned to ${pin.installationId}. No payment can be taken.`,
      }
    if(this.installationId!==null&&pin.installationId===null)
      return {
        kind:"storage",
        code:"BACKEND_PIN_MISSING_STORED",
        message:"The pinned backend identity on this till is missing. Do not collect cash until a manager reconciles it.",
      }
    return null
  }

  private async fetchHealth(opId:number,signal:AbortSignal):Promise<{ok:boolean;health:HealthInfo|null;failure:CashierFailure|null}> {
    const configured=this.configurationFailure()
    if(configured){
      if(this.isCurrent(opId)){
        this.health=null
        this.healthError=configured.message
        this.emit()
      }
      return {ok:false,health:null,failure:configured}
    }
    try {
      const health=await this.api.health(signal)
      if(!this.isCurrent(opId))return {ok:false,health:null,failure:null}
      const invalid=this.validateHealth(health)
      if(invalid){
        this.health=null
        this.healthError=invalid.message
        this.emit()
        return {ok:false,health:null,failure:invalid}
      }
      this.health=this.installationId===health.installationId?health:null
      this.healthError=null
      this.emit()
      return {ok:true,health,failure:null}
    }catch(error){
      if(!this.isCurrent(opId)||error instanceof CashierRequestCancelled)return {ok:false,health:null,failure:null}
      const failure=failureFromError(error)
      this.health=null
      this.healthError=failure.message
      this.emit()
      return {ok:false,health:null,failure}
    }
  }

  private async activatePinnedBackendLocked(op:Operation,installationId:string):Promise<boolean> {
    if(!this.expectedInstallationId||installationId!==this.expectedInstallationId)return false
    const result=await this.fetchHealth(op.id,op.signal)
    if(!result.ok||!result.health||!this.isCurrent(op.id))return false
    const pin=inspectEndpointPin(this.storage,this.target)
    if(pin.corrupt||(pin.installationId!==null&&pin.installationId!==installationId)){
      this.health=null
      this.healthError=LOCKED_MESSAGE
      this.emit()
      return false
    }
    if(pin.installationId===null){
      try {
        saveEndpointPin(this.storage,this.target,installationId)
      }catch{
        this.health=null
        this.healthError="The till could not store this backend's installation pin. No payment can be taken."
        this.emit()
        return false
      }
    }
    if(this.installationId===null)this.adoptInstallation(installationId)
    if(this.installationId!==installationId)return false
    this.health=result.health
    this.healthError=null
    this.emit()
    return true
  }

  private scopeIsPinned(installationId:string):boolean {
    return installationId===this.expectedInstallationId
      &&(this.installationId===null||this.installationId===installationId)
  }

  private async runLocked<T>(op:Operation,installationId:string,task:()=>Promise<T>):Promise<T|undefined> {
    let entered=false
    try {
      return await this.coordinator.runExclusive(this.target,installationId,async()=>{
        if(!this.isCurrent(op.id)||!this.scopeIsPinned(installationId))return undefined
        this.lockError=null
        entered=true
        return task()
      })
    }catch(error){
      if(entered)throw error
      if(!this.isCurrent(op.id))return undefined
      this.lockError=LOCK_FAILURE_MESSAGE
      this.emit()
      return undefined
    }
  }

  private rejectToken():void {
    const installationId=this.installationId
    if(!installationId)return
    this.token=""
    this.tokenStatus="invalid"
    this.sessionError=`Installation ${installationId} rejected this staff token. Paste a current one-hour token.`
    try {
      clearStaffToken(this.storage,this.target,installationId)
    }catch{
      this.sessionError+=" The rejected token could not be removed from this browser."
    }
  }

  private async verifyTokenLocked(op:Operation):Promise<boolean> {
    const installationId=this.installationId
    const token=this.token
    if(!installationId||!token||installationId!==this.expectedInstallationId
      ||!this.health||this.health.installationId!==installationId)return false
    this.tokenStatus="verifying"
    this.sessionError=null
    this.emit()
    try {
      const probe=await this.api.verifyCashier(token,installationId,this.state.pending||this.state.receipt?null:SHIFT_ID,op.signal)
      if(!this.isCurrent(op.id)||this.installationId!==installationId||this.token!==token)return false
      if(!probe){
        this.tokenStatus="unavailable"
        this.sessionError=`The staff session probe for installation ${installationId} returned unexpected data. No payment can be taken.`
        this.emit()
        return false
      }
      this.tokenStatus="verified"
      this.sessionError=null
      this.emit()
      return this.verifiedSessionMatches(op,installationId,token)
    }catch(error){
      if(!this.isCurrent(op.id)||this.installationId!==installationId||this.token!==token)return false
      const failure=failureFromError(error)
      if(failure.kind==="auth"){
        this.rejectToken()
      }else{
        this.tokenStatus="unavailable"
        this.sessionError=`Could not verify the staff session with installation ${installationId}. No payment can be taken yet.`
      }
      this.emit()
      return false
    }
  }

  private recordTokenVerificationFailureOnPending(op:Operation,installationId:string):void {
    if(!this.isCurrent(op.id)||this.installationId!==installationId)return
    const pending=this.state.pending
    if(!pending)return
    const failure:CashierFailure=this.tokenStatus==="invalid"
      ?{kind:"auth",message:"The API rejected this staff token. Connect a current token, then check the saved payment."}
      :{kind:"network",message:"The staff session could not be verified. The saved payment remains unresolved."}
    this.failRecoveryLocked(pending,new CashierApiError(failure))
  }

  private async prepareLocked(op:Operation,options:{verifyToken:boolean;recoverPending:boolean}):Promise<void> {
    if(this.blocked)return
    const installationId=this.installationId
    if(!installationId||!this.operationOwnsInstallation(op,installationId))return
    if(this.state.pending?.phase==="sending"){
      const ambiguous=this.state.pending.originalReply===null
      const phase:PendingPhase=ambiguous?"reconciliation":"checking"
      const next=this.pendingStateForDisk(
        {...this.state.pending,phase},
        ambiguous
          ?{kind:"http",code:"RECONCILIATION_REQUIRED",message:"The till closed before it could record the payment outcome. The saved payment cannot be applied automatically; do not collect cash again until a manager reconciles it."}
          :this.state.failure,
      )
      if(!this.operationOwnsInstallation(op,installationId))return
      if(!this.commitPendingState(next)){
        this.blockInMemory("The till could not save the saved-checkout recovery state. Do not collect cash until a manager reconciles it.")
        return
      }
      this.emit()
    }
    if(!this.operationOwnsInstallation(op,installationId))return
    if(this.state.pending&&!this.tokenSet){
      const next=this.pendingStateForDisk(
        this.state.pending,
        {kind:"auth",message:"Connect a staff session for this installation to check the saved payment."},
      )
      if(!this.operationOwnsInstallation(op,installationId))return
      if(!this.commitPendingState(next)){
        this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
        return
      }
      this.emit()
      return
    }
    if(!this.tokenSet)return
    const token=this.token
    if(options.verifyToken&&this.tokenStatus!=="verified"){
      const verified=await this.verifyTokenLocked(op)
      if(!verified){
        if(this.state.pending)this.recordTokenVerificationFailureOnPending(op,installationId)
        return
      }
    }
    if(!this.verifiedSessionMatches(op,installationId,token))return
    if(options.recoverPending&&this.state.pending)
      await this.recoverPendingLocked(op)
  }

  async init():Promise<void> {
    await this.refreshAndPrepare()
  }

  async checkHealth():Promise<void> {
    await this.refreshAndPrepare()
  }

  private async refreshAndPrepare():Promise<void> {
    if(this.busy)return
    const unsavedOnly=Boolean(this.state.receipt&&this.state.pending)
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      const health=await this.fetchHealth(op.id,op.signal)
      if(unsavedOnly||!health.ok||!this.expectedInstallationId)return
      const installationId=this.expectedInstallationId
      await this.runLocked(op,installationId,async()=>{
        if(!await this.activatePinnedBackendLocked(op,installationId))return
        if(!this.operationOwnsInstallation(op,installationId))return
        this.loadScopedState(installationId,true)
        this.emit()
        if(!this.operationOwnsInstallation(op,installationId))return
        await this.prepareLocked(op,{verifyToken:true,recoverPending:true})
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  async connect(rawToken:string):Promise<boolean> {
    const token=rawToken.trim()
    if(!token){
      this.sessionError="Enter the short-lived staff token from the backend terminal."
      this.emit()
      return false
    }
    if(this.busy)return false
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    let connected=false
    try {
      const installationId=this.installationId??this.expectedInstallationId
      if(!installationId){
        await this.fetchHealth(op.id,op.signal)
        return false
      }
      const result=await this.runLocked(op,installationId,async()=>{
        if(!await this.activatePinnedBackendLocked(op,installationId))return false
        this.loadScopedState(installationId,true)
        this.emit()
        if(this.blocked)return false
        // A new sign-in cannot inherit authority to create a missing sale.
        this.sessionPending=null
        if(this.state.pending)this.lookupOnlyPending=this.pendingKey(this.state.pending)
        this.token=token
        this.tokenStatus="verifying"
        this.sessionError=null
        this.emit()
        const verified=await this.verifyTokenLocked(op)
        if(!verified){
          if(this.state.pending)this.recordTokenVerificationFailureOnPending(op,installationId)
          return false
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return false
        // Fence every tab before publishing credentials, even if this tab dies
        // immediately after writing the token and before the first lookup.
        if(this.state.pending){
          const fenced={...this.state,pending:{...this.state.pending,retryConsumed:true as const}}
          if(!this.persist(fenced)){
            this.blockInMemory("Cannot save the sign-in hold. Ask a manager to reconcile.")
            return false
          }
          this.state=fenced
        }
        try {
          saveStaffToken(this.storage,this.target,installationId,token)
        }catch{
          this.token=""
          this.tokenStatus="none"
          this.sessionError=`The token was accepted, but this browser could not store it for installation ${installationId}. No payment can be taken.`
          this.emit()
          return false
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return false
        if(this.state.pending)await this.recoverPendingLocked(op)
        return true
      })
      connected=result===true
      return connected
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  async verifySavedSession():Promise<void> {
    if(this.busy||this.blocked)return
    const installationId=this.installationId
    if(!installationId||!this.tokenSet)return
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      await this.runLocked(op,installationId,async()=>{
        if(!await this.activatePinnedBackendLocked(op,installationId))return
        this.loadScopedState(installationId,true)
        if(!this.tokenSet){
          this.sessionError=`No saved staff token remains for installation ${installationId}. Paste a token to continue.`
          this.emit()
          return
        }
        const token=this.token
        const verified=await this.verifyTokenLocked(op)
        if(!verified){
          if(this.state.pending)this.recordTokenVerificationFailureOnPending(op,installationId)
          return
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return
        if(this.state.pending)await this.recoverPendingLocked(op)
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  async disconnect():Promise<void> {
    if(this.busy)return
    const installationId=this.installationId
    if(!installationId){
      this.token=""
      this.tokenStatus="none"
      this.sessionError=null
      this.emit()
      return
    }
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      await this.runLocked(op,installationId,async()=>{
        this.loadScopedState(installationId,true)
        try {
          clearStaffToken(this.storage,this.target,installationId)
          this.sessionPending=null
          if(this.state.pending)this.lookupOnlyPending=this.pendingKey(this.state.pending)
          this.token=""
          this.tokenStatus="none"
          this.sessionError=null
        }catch{
          this.sessionError="The saved staff token could not be removed from this browser."
        }
        this.emit()
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  clearValidationFailure():void {
    if(this.state.pending||this.state.receipt||this.state.failure?.kind!=="validation")return
    this.state={...this.state,failure:null}
    this.emit()
  }

  private setReadyFailure(failure:CashierFailure):void {
    this.state={...this.state,failure}
    this.emit()
  }

  async submitCash(input:string,confirmCash?:(amount:number)=>boolean):Promise<void> {
    if(this.blocked||this.busy||this.state.pending||this.state.receipt)return
    const tenderedSen=parseCashToSen(input)
    if(tenderedSen===null){
      this.setReadyFailure({kind:"validation",message:"Enter cash received as ringgit and sen, for example 20.00."})
      return
    }
    if(tenderedSen<SLICE_TOTAL_SEN){
      this.setReadyFailure({kind:"validation",message:`Cash received must cover ${formatSen(SLICE_TOTAL_SEN)}.`})
      return
    }
    if(!this.installationId){
      this.sessionError="API identity is not verified yet. No payment request was sent."
      this.emit()
      return
    }
    if(!this.tokenSet){
      this.setReadyFailure({kind:"auth",message:"Connect and verify a staff session before taking payment."})
      return
    }
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      const installationId=this.installationId
      await this.runLocked(op,installationId,async()=>{
        const health=await this.fetchHealth(op.id,op.signal)
        if(!health.ok){
          if(this.installationId===installationId&&this.isCurrent(op.id)){
            const failure=health.failure??{kind:"network",message:"The API is unavailable."}
            this.setReadyFailure({...failure,message:"The API is unavailable. No payment request was sent."})
          }
          return
        }
        if(this.installationId!==installationId)return
        this.loadScopedState(installationId,true)
        if(this.blocked||this.state.pending||this.state.receipt)return
        if(!this.tokenSet){
          this.setReadyFailure({kind:"auth",message:"Connect and verify a staff session before taking payment."})
          return
        }
        const token=this.token
        {
          const verified=await this.verifyTokenLocked(op)
          if(!verified){
            if(!this.isCurrent(op.id)||this.installationId!==installationId)return
            const failure:CashierFailure=this.tokenStatus==="invalid"
              ?{kind:"auth",message:"The API rejected this staff token. No payment request was sent."}
              :{kind:"network",message:"The staff session could not be verified. No payment request was sent."}
            this.setReadyFailure(failure)
            return
          }
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return
        this.loadScopedState(installationId,true)
        if(!this.verifiedSessionMatches(op,installationId,token))return
        if(this.blocked||this.state.pending||this.state.receipt)return
        const brandName=this.health?.brandName
        if(!brandName)return
        const checkoutId=this.nextId()
        const idempotencyKey=this.nextId()
        const request:CreateSaleRequest={
          checkoutId,
          shiftId:SHIFT_ID,
          items:[{productId:"nasi-lemak-ayam",quantity:1,modifierIds:["extra-ayam"]}],
          payment:{method:"cash",tenderedSen},
        }
        const pending:PendingSale={
          target:this.target,
          installationId,
          brandName,
          checkoutId,
          idempotencyKey,
          request,
          phase:"sending",
          awaitingCash:Boolean(confirmCash),
          startedAt:this.now().toISOString(),
          originalReply:null,
        }
        const next:CashierState={
          version:3,target:this.target,installationId,pending,receipt:null,receiptBrandName:null,failure:null,
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return
        if(!this.persist(next)){
          this.setReadyFailure({kind:"storage",message:STORAGE_FAILURE_MESSAGE})
          return
        }
        this.state=next
        this.verifiedMiss=null
        this.sessionPending=this.pendingKey(pending)
        this.lookupOnlyPending=null
        this.emit()
        if(!this.verifiedSessionMatches(op,installationId,token))return
        await this.sendPendingLocked(op,pending,confirmCash)
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  private async sendPendingLocked(op:Operation,pending:PendingSale,confirmCash?:(amount:number)=>boolean):Promise<void> {
    const installationId=this.installationId
    const token=this.token
    const statePending=this.state.pending
    if(!installationId||this.blocked||!this.verifiedSessionMatches(op,installationId,token)
      ||installationId!==pending.installationId||pending.target!==this.target
      ||pending.inspectingReceipt||pending.phase!=="sending"||pending.originalReply!==null
      ||!statePending||!samePendingIdentity(statePending,pending)
      ||statePending.inspectingReceipt||statePending.phase!=="sending"||statePending.originalReply!==null)return
    let currentPending=pending
    try {
      if(pending.retryConsumed){
        if(this.api.checkIntent&&await this.api.checkIntent(token,pending.request,pending.idempotencyKey,installationId,op.signal,pending.revision)!=="prepared")
          throw new CashierApiError({kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:"Cannot verify the existing checkout. Ask a manager."})
      }else{
        const revision=await this.api.prepareIntent?.(token,pending.request,pending.idempotencyKey,installationId,op.signal)
        if(!this.verifiedSessionMatches(op,installationId,token))return
        const verifiedRevision=typeof revision==="string"&&revision.trim().length>0&&revision.length<=128?revision:null
        if(pending.awaitingCash&&!verifiedRevision)
          throw new CashierApiError({kind:"invalid-response",code:"INTENT_CONFLICT",message:"Checkout preparation revision unavailable. Do not collect cash."})
        if(verifiedRevision){
          pending={...pending,revision:verifiedRevision}
          currentPending=pending
          if(!this.commitPendingState(this.pendingStateForDisk(pending,null))){
            this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
            return
          }
        }
      }
      if(!this.verifiedSessionMatches(op,installationId,token))return
      if(pending.awaitingCash){
        if(await this.api.checkIntent?.(token,pending.request,pending.idempotencyKey,installationId,op.signal,pending.revision)!=="prepared")
          throw new CashierApiError({kind:"invalid-response",message:"Checkout no longer prepared. Do not collect cash."})
        if(!this.verifiedSessionMatches(op,installationId,token))return
        if(!this.api.prepareIntent||!pending.revision||!confirmCash)throw new Error("Missing preparation revision or prompt")
        if(!confirmCash(pending.request.payment.tenderedSen)){
          this.failRecoveryLocked(pending,new CashierApiError({kind:"invalid-response",
            code:"RECONCILIATION_REQUIRED",message:"Cash not confirmed. Ask a manager to verify the drawer."}))
          return
        }
        pending={...pending,awaitingCash:false}
        currentPending=pending
        if(!this.commitPendingState(this.pendingStateForDisk(pending,null))){
          this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
          return
        }
      }
      // A manager can release the checkout while the native dialog is open.
      // Cash custody must already be durable before this network boundary.
      if(confirmCash){
        try{
          if(await this.api.checkIntent?.(token,pending.request,pending.idempotencyKey,installationId,op.signal,pending.revision)!=="prepared")
            throw new Error("Stale cash prompt")
          if(!this.verifiedSessionMatches(op,installationId,token))return
        }catch{
          if(this.verifiedSessionMatches(op,installationId,token))this.failRecoveryLocked(pending,new CashierApiError({
            kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:"Cash received but checkout could not be reverified. Keep cash separate and ask a manager. Do not collect again."}))
          return
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return
      }
      const posted=await this.api.createSale(token,pending.request,pending.idempotencyKey,op.signal)
      if(!this.verifiedSessionMatches(op,installationId,token))return
      if(!matchesPendingSale(pending,posted)){
        this.failPendingLocked(pending,new CashierApiError({
          kind:"invalid-response",code:"RECEIPT_MISMATCH",message:CHECKOUT_MISMATCH_MESSAGE,
        }),posted)
        return
      }
      currentPending={...pending,originalReply:posted}
      const withReply:CashierState={
        version:3,target:this.target,installationId,pending:currentPending,receipt:null,receiptBrandName:null,failure:null,
      }
      // Only the uninterrupted comparison can discharge the on-disk hold.
      if(this.persist({...withReply,pending:{...currentPending,inspectingReceipt:true}})){
        this.state=withReply
      }else{
        this.state={...withReply,failure:{kind:"storage",message:STORAGE_REPLY_MESSAGE}}
      }
      this.emit()
      if(!this.verifiedSessionMatches(op,installationId,token))return
      const lookup=await this.api.getCheckout(token,pending.checkoutId,op.signal)
      if(!this.verifiedSessionMatches(op,installationId,token))return
      if(lookup===null){
        this.failPendingLocked(currentPending,new CashierApiError({
          kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:SAVED_REPLY_NOT_FOUND_MESSAGE,
        }),posted)
        return
      }
      if(!matchesPendingSale(currentPending,lookup)||!receiptsEqual(posted,lookup)){
        this.failPendingLocked(currentPending,new CashierApiError({
          kind:"invalid-response",code:"RECEIPT_IDENTITY_MISMATCH",message:IDENTITY_MISMATCH_MESSAGE,
        }),posted)
        return
      }
      this.finishWithReceiptLocked(currentPending,lookup)
    }catch(error){
      if(!this.verifiedSessionMatches(op,installationId,token))return
      this.failPendingLocked(currentPending,error,currentPending.originalReply)
    }
  }

  private finishWithReceiptLocked(pending:PendingSale,sale:SaleResponse):void {
    const held=this.unwrittenReconciliation
    if(this.blocked||pending.inspectingReceipt||pending.awaitingCash||pending.preCashConflict||pending.phase==="reconciliation"||(pending.phase==="sending"&&pending.originalReply===null)
      ||Boolean(held&&held.installationId===pending.installationId&&samePendingIdentity(held.pending,pending))){
      this.emit()
      return
    }
    const installationId=pending.installationId
    const receiptState:CashierState={
      version:3,target:this.target,installationId,pending:null,receipt:sale,
      receiptBrandName:pending.brandName,failure:null,
    }
    if(this.persist(receiptState)){
      this.state=receiptState
      this.unwrittenReconciliation=null
      this.sessionPending=null
      this.lookupOnlyPending=null
    }else{
      // Preserve GET-only evidence as well. If both writes fail the
      // durable inspection guard still wins on restart.
      const witnessed={...pending,originalReply:pending.originalReply??sale}
      this.persist(this.pendingStateForDisk(witnessed,null))
      this.state={
        ...receiptState,pending:witnessed,
        failure:{kind:"storage",message:STORAGE_RECEIPT_MESSAGE},
      }
    }
    this.emit()
  }

  private failPendingLocked(pending:PendingSale,error:unknown,originalReply:SaleResponse|null):void {
    const base=failureFromError(error)
    if(base.kind==="auth")this.rejectToken()
    const reconciliation=base.kind==="invalid-response"||base.status===409||base.status===400||base.status===422
      ||base.code==="RECEIPT_IDENTITY_MISMATCH"||base.code==="RECEIPT_MISMATCH"||base.code==="RECONCILIATION_REQUIRED"
    const phase:PendingPhase=pending.awaitingCash||pending.phase==="reconciliation"||reconciliation?"reconciliation":"checking"
    let failure:CashierFailure=base
    if(base.status===409){
      failure={...base,message:"This checkout conflicts with a payment already on record. Do not collect cash again; a manager must reconcile this saved sale."}
    }else if(base.status===400||base.status===422){
      failure={...base,message:`The API rejected this checkout. Do not collect cash again until it is reconciled. ${base.message}`}
    }else if(base.kind==="auth"){
      failure={...base,message:`${base.message} Connect a current staff token, then check the saved payment.`}
    }
    const next=this.pendingStateForDisk({...pending,phase,originalReply},failure)
    if(!this.commitPendingState(next)){
      this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
      return
    }
    this.emit()
  }

  async recoverPending():Promise<void> {
    if(this.blocked||this.busy||!this.state.pending)return
    const installationId=this.installationId
    if(!installationId)return
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      await this.runLocked(op,installationId,async()=>{
        const health=await this.fetchHealth(op.id,op.signal)
        if(!health.ok){
          if(this.installationId===installationId&&this.isCurrent(op.id)&&this.state.pending){
            const failure=health.failure??{kind:"network",message:"The API is unavailable."}
            // A failed health probe has no authority to overwrite another tab.
            this.loadScopedState(installationId,true)
            if(this.blocked||!this.state.pending)return
            this.state={...this.state,failure:{...failure,
              message:"The API is unavailable. The saved payment remains unresolved; do not collect cash again.",
            }}
            this.emit()
          }
          return
        }
        if(this.installationId!==installationId)return
        this.loadScopedState(installationId,true)
        let pending=this.state.pending
        if(this.blocked||!pending)return
        if(!this.tokenSet){
          this.failRecoveryLocked(pending,new CashierApiError({
            kind:"auth",
            message:"Connect a staff session for this installation to check the saved payment.",
          }))
          return
        }
        const token=this.token
        if(this.tokenStatus!=="verified"){
          const verified=await this.verifyTokenLocked(op)
          if(!verified){
            this.recordTokenVerificationFailureOnPending(op,installationId)
            return
          }
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return
        this.loadScopedState(installationId,true)
        if(!this.verifiedSessionMatches(op,installationId,token))return
        pending=this.state.pending
        if(pending)await this.recoverPendingLocked(op)
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  private async recoverPendingLocked(op:Operation):Promise<void> {
    const pending=this.state.pending
    const installationId=this.installationId
    const token=this.token
    if(!pending||!installationId||pending.installationId!==installationId||pending.target!==this.target)return
    if(!this.verifiedSessionMatches(op,installationId,token))return
    const originalPhase=pending.phase
    const outcomeUnknown=originalPhase==="sending"&&pending.originalReply===null
    const phase:PendingPhase=pending.inspectingReceipt||pending.awaitingCash!==false||originalPhase==="reconciliation"||outcomeUnknown?"reconciliation":"checking"
    this.verifiedMiss=null
    let working:PendingSale={...pending,phase,inspectingReceipt:undefined}
    const existingReceipt=this.state.receipt
    const prepared=this.pendingStateForDisk(working,this.state.failure)
    // This also promotes older persisted pre-cash mismatch failures to a sticky marker.
    working=prepared.pending!
    // A crash or failed write after a positive lookup must leave a hold on disk.
    // Only this live inspection can replace it with a verified clean miss.
    const inspecting=working.awaitingCash&&!working.preCashConflict
      ?this.pendingStateForDisk(working,{kind:"invalid-response",message:"Interrupted receipt inspection. Ask a manager to reconcile."})
      :working.awaitingCash===false
        ?{...prepared,pending:{...working,inspectingReceipt:true as const}}
        :prepared
    if(!this.commitPendingState(inspecting)){
      this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
      return
    }
    this.emit()
    if(!this.verifiedSessionMatches(op,installationId,token))return
    if(inspecting!==prepared)this.state={...this.state,pending:working,failure:prepared.failure}
    try {
      const sale=await this.api.getCheckout(token,working.checkoutId,op.signal)
      if(!this.verifiedSessionMatches(op,installationId,token))return
      if(sale){
        if(!matchesPendingSale(working,sale)){
          this.failRecoveryLocked(working,new CashierApiError({
            kind:"invalid-response",code:"RECEIPT_MISMATCH",message:CHECKOUT_MISMATCH_MESSAGE,
          }))
          return
        }
        if(working.originalReply&&!receiptsEqual(working.originalReply,sale)){
          this.failRecoveryLocked(working,new CashierApiError({
            kind:"invalid-response",code:"RECEIPT_IDENTITY_MISMATCH",message:IDENTITY_MISMATCH_MESSAGE,
          }))
          return
        }
        if(existingReceipt&&!receiptsEqual(existingReceipt,sale)){
          this.failRecoveryLocked(working,new CashierApiError({
            kind:"invalid-response",code:"RECEIPT_IDENTITY_MISMATCH",message:IDENTITY_MISMATCH_MESSAGE,
          }))
          return
        }
        if(working.awaitingCash){
          this.failRecoveryLocked(working,new CashierApiError({kind:"invalid-response",
            code:"PRE_CASH_RECEIPT",message:"A paid receipt exists before this till confirmed cash. Do not collect cash or give change; manager review required."}))
          return
        }
        if(phase==="reconciliation"){
          const next=this.pendingStateForDisk(
            {...working,phase:"reconciliation"},
            {kind:"http",code:"RECONCILIATION_REQUIRED",message:RECONCILIATION_FOUND_MESSAGE},
          )
          if(!this.commitPendingState(next)){
            this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
            return
          }
          this.emit()
          return
        }
        this.finishWithReceiptLocked(working,sale)
        return
      }
      if(phase==="reconciliation"){
        const prior=working.preCashConflict??this.state.failure
        const failure:CashierFailure=prior&&prior.code!=="CHECKOUT_NOT_FOUND"&&prior.code!=="RECEIPT_NOT_FOUND"
          ?prior
          :working.originalReply
            ?{kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:SAVED_REPLY_NOT_FOUND_MESSAGE}
            :{kind:"http",status:404,code:"RECONCILIATION_REQUIRED",message:"No committed payment was found for this rejected or conflicted checkout. Do not collect cash again until a manager reconciles it."}
        const next=this.pendingStateForDisk({...working,phase:"reconciliation"},failure)
        if(!this.commitPendingState(next)){
          this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
          return
        }
        this.emit()
        return
      }
      if(existingReceipt){
        this.failRecoveryLocked(working,new CashierApiError({
          kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:UNSAVED_RECEIPT_NOT_FOUND_MESSAGE,
        }))
        return
      }
      if(working.originalReply){
        this.failRecoveryLocked(working,new CashierApiError({
          kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:SAVED_REPLY_NOT_FOUND_MESSAGE,
        }))
        return
      }
      if(this.isLookupOnly(working)){
        this.failRecoveryLocked(working,new CashierApiError({
          kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:COLD_LOOKUP_MESSAGE,
        }))
        return
      }
      if(this.api.checkIntent){
        const prepared=await this.api.checkIntent(token,working.request,working.idempotencyKey,installationId,op.signal,working.revision)
        if(!this.verifiedSessionMatches(op,installationId,token))return
        if(prepared!=="prepared"){
          this.failRecoveryLocked(working,new CashierApiError({
            kind:"invalid-response",code:"RECONCILIATION_REQUIRED",
            message:"Checkout no longer available for payment. Keep cash on hold and ask a manager.",
          }))
          return
        }
      }
      this.verifiedMiss=this.pendingKey(working)
      const notFound:CashierFailure={
        kind:"http",status:404,code:"CHECKOUT_NOT_FOUND",
        message:"No committed payment was found yet. Retry this saved sale with its original key; do not start a new sale.",
      }
      const unresolved=this.pendingStateForDisk({...working,phase:"checking"},notFound)
      if(!this.commitPendingState(unresolved)){
        this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
        return
      }
      this.emit()
    }catch(error){
      if(!this.verifiedSessionMatches(op,installationId,token))return
      this.failRecoveryLocked(working,error)
    }
  }

  private failRecoveryLocked(pending:PendingSale,error:unknown):void {
    const base=failureFromError(error)
    if(base.kind==="auth")this.rejectToken()
    const reconciliation=pending.phase==="reconciliation"||base.kind==="invalid-response"||base.status===409
      ||base.status===400||base.status===422||base.code==="RECEIPT_IDENTITY_MISMATCH"
      ||base.code==="RECEIPT_MISMATCH"||base.code==="RECONCILIATION_REQUIRED"
    const phase:PendingPhase=pending.awaitingCash||reconciliation?"reconciliation":"checking"
    const failure:CashierFailure=base.kind==="auth"
      ?{...base,message:`${base.message} Connect a current staff token, then check the saved payment.`}
      :base
    const next=this.pendingStateForDisk({...pending,phase},failure)
    if(!this.commitPendingState(next)){
      this.blockInMemory(STORAGE_TRANSITION_MESSAGE)
      return
    }
    this.emit()
  }

  async retrySavedSale():Promise<void> {
    if(this.blocked||this.busy||!this.tokenSet)return
    const installationId=this.installationId
    if(!installationId||!this.retryCreationAllowed())return
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      await this.runLocked(op,installationId,async()=>{
        const health=await this.fetchHealth(op.id,op.signal)
        if(!health.ok){
          if(this.installationId===installationId&&this.isCurrent(op.id)&&this.state.pending){
            const failure=health.failure??{kind:"network",message:"The API is unavailable."}
            // A failed health probe has no authority to overwrite another tab.
            this.loadScopedState(installationId,true)
            if(this.blocked||!this.state.pending)return
            this.state={...this.state,failure:{...failure,
              message:"The API is unavailable. The saved payment remains unresolved; do not collect cash again.",
            }}
            this.emit()
          }
          return
        }
        this.loadScopedState(installationId,true)
        if(!this.retryCreationAllowed())return
        const pending=this.state.pending
        if(!pending)return
        const token=this.token
        if(this.tokenStatus!=="verified"){
          const verified=await this.verifyTokenLocked(op)
          if(!verified){
            this.recordTokenVerificationFailureOnPending(op,installationId)
            return
          }
        }
        if(!this.verifiedSessionMatches(op,installationId,token))return
        this.loadScopedState(installationId,true)
        if(!this.verifiedSessionMatches(op,installationId,token))return
        const ready=this.state.pending
        if(!ready||!this.retryCreationAllowed()
          ||ready.originalReply!==null||this.state.receipt)return
        const sending:PendingSale={...ready,phase:"sending",retryConsumed:true}
        const next=this.pendingStateForDisk(sending,null)
        if(!this.verifiedSessionMatches(op,installationId,token)||!this.retryCreationAllowed())return
        if(!this.commitPendingState(next)){
          this.state={...this.state,failure:{kind:"storage",message:"The till could not save the retry. It did not send another request."}}
          this.emit()
          return
        }
        this.sessionPending=this.pendingKey(sending)
        this.lookupOnlyPending=null
        this.emit()
        if(!this.verifiedSessionMatches(op,installationId,token))return
        await this.sendPendingLocked(op,sending)
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  async retrySaveReceipt():Promise<void> {
    if(this.blocked||this.busy)return
    const installationId=this.installationId
    const receipt=this.state.receipt
    const intent=this.state.pending
    const brand=this.state.receiptBrandName
    if(!installationId||!receipt||!intent||intent.inspectingReceipt||!brand)return
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      await this.runLocked(op,installationId,async()=>{
        const stillOwns=()=>this.operationOwnsInstallation(op,installationId)
        const health=await this.fetchHealth(op.id,op.signal)
        if(!stillOwns())return
        if(!health.ok){
          if(this.state.receipt===receipt){
            this.state={
              ...this.state,
              failure:{kind:"storage",code:"RECEIPT_STILL_UNSAVED",message:"The saved receipt is still only on this screen. Verify the API identity, then retry saving it or check the original payment."},
            }
            this.emit()
          }
          return
        }
        this.loadScopedState(installationId,true)
        if(!stillOwns()||this.blocked)return
        if(this.state.receipt&&!this.state.pending){
          if(receiptsEqual(this.state.receipt,receipt))this.emit()
          return
        }
        const diskPending=this.state.pending
        if(!diskPending||!samePendingIdentity(diskPending,intent)){
          if(!stillOwns())return
          this.state={
            ...this.state,
            failure:{kind:"storage",code:"INTENT_CHANGED",message:"The saved checkout on this till changed before the receipt could be stored. This screen's receipt was not saved; check the saved payment instead."},
          }
          this.emit()
          return
        }
        if(diskPending.inspectingReceipt){
          this.failRecoveryLocked(diskPending,new CashierApiError({
            kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:INTERRUPTED_INSPECTION_MESSAGE,
          }))
          return
        }
        if(diskPending.phase==="reconciliation"){
          if(!stillOwns())return
          this.finishWithReceiptLocked(diskPending,receipt)
          return
        }
        if(diskPending.phase==="sending"&&diskPending.originalReply===null){
          if(!stillOwns())return
          this.failRecoveryLocked(diskPending,new CashierApiError({
            kind:"invalid-response",code:"RECONCILIATION_REQUIRED",message:SAVED_REPLY_NOT_FOUND_MESSAGE,
          }))
          return
        }
        if(!matchesPendingSale(diskPending,receipt)
          ||(diskPending.originalReply&&!receiptsEqual(diskPending.originalReply,receipt))){
          if(!stillOwns())return
          this.failRecoveryLocked(diskPending,new CashierApiError({
            kind:"invalid-response",code:"RECEIPT_IDENTITY_MISMATCH",message:IDENTITY_MISMATCH_MESSAGE,
          }))
          return
        }
        if(!stillOwns())return
        this.finishWithReceiptLocked(diskPending,receipt)
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }

  async resetForNewSale():Promise<void> {
    if(this.blocked||this.busy||this.state.pending||!this.state.receipt)return
    const expectedReceipt=this.state.receipt
    const installationId=this.installationId
    if(!installationId)return
    const op=this.beginOperation()
    this.busy=true
    this.emit()
    try {
      await this.runLocked(op,installationId,async()=>{
        this.loadScopedState(installationId,true)
        if(this.blocked||this.state.pending||!this.state.receipt
          ||!receiptsEqual(this.state.receipt,expectedReceipt))return
        const next=emptyCashierState(this.target,installationId)
        if(!this.persist(next)){
          this.state={...this.state,failure:{kind:"storage",message:"The till could not clear the receipt. No new sale was started."}}
          this.emit()
          return
        }
        this.state=next
        this.sessionPending=null
        this.lookupOnlyPending=null
        this.emit()
      })
    }finally{
      this.finishOperation(op)
      this.busy=false
      this.emit()
    }
  }
}
