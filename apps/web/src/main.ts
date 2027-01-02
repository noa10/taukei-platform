import {handoff} from "./staff-entry"
import "./styles.css"
import {createCashierApi} from "./api"
import {CashierController,SLICE_TOTAL_SEN} from "./controller"
import {formatSen,parseCashToSen} from "./money"
import type {CashierFailure,CashierSnapshot,HealthInfo,KeyValueStore,SaleResponse} from "./types"

function byId<T extends HTMLElement>(id:string):T {
  const element=document.getElementById(id)
  if(!element)throw new Error(`Missing element #${id}`)
  return element as T
}

function browserStorage():KeyValueStore {
  return {
    getItem:key=>window.localStorage.getItem(key),
    setItem:(key,value)=>window.localStorage.setItem(key,value),
    removeItem:key=>window.localStorage.removeItem(key),
    get length(){return window.localStorage.length},
    key:index=>window.localStorage.key(index),
  }
}

const connection=byId<HTMLDivElement>("connection")
const connectionLabel=byId<HTMLSpanElement>("connection-label")
const healthRefresh=byId<HTMLButtonElement>("health-refresh")
const stateStamp=byId<HTMLDivElement>("state-stamp")
const stateStampLabel=byId<HTMLSpanElement>("state-stamp-label")
const tokenInput=byId<HTMLInputElement>("token-input")
const sessionForm=byId<HTMLFormElement>("session-form")
const connectBtn=byId<HTMLButtonElement>("connect-btn")
const verifySessionBtn=byId<HTMLButtonElement>("verify-session-btn")
const disconnectBtn=byId<HTMLButtonElement>("disconnect-btn")
const sessionStatus=byId<HTMLParagraphElement>("session-status")
const failureCallout=byId<HTMLDivElement>("failure-callout")
const failureTitle=byId<HTMLParagraphElement>("failure-title")
const failureMessage=byId<HTMLParagraphElement>("failure-message")
const cashStage=byId<HTMLElement>("cash-stage")
const cashHeading=byId<HTMLHeadingElement>("cash-heading")
const payHint=byId<HTMLParagraphElement>("pay-hint")
const cashForm=byId<HTMLFormElement>("cash-form")
const cashInput=byId<HTMLInputElement>("cash-input")
const cashPreview=byId<HTMLSpanElement>("cash-preview")
const validationError=byId<HTMLParagraphElement>("validation-error")
const useTwentyBtn=byId<HTMLButtonElement>("use-twenty-btn")
const payBtn=byId<HTMLButtonElement>("pay-btn")
const pendingStage=byId<HTMLElement>("pending-stage")
const pendingHeading=byId<HTMLHeadingElement>("pending-heading")
const pendingCopy=byId<HTMLParagraphElement>("pending-copy")
const pendingMeta=byId<HTMLParagraphElement>("pending-meta")
const checkPaymentBtn=byId<HTMLButtonElement>("check-payment-btn")
const checkPaymentLabel=byId<HTMLSpanElement>("check-payment-label")
const retrySavedBtn=byId<HTMLButtonElement>("retry-saved-btn")
const receiptStage=byId<HTMLElement>("receipt-stage")
const receiptBrand=byId<HTMLParagraphElement>("receipt-brand")
const receiptOrder=byId<HTMLParagraphElement>("receipt-order")
const receiptDate=byId<HTMLParagraphElement>("receipt-date")
const receiptLines=byId<HTMLUListElement>("receipt-lines")
const receiptTotal=byId<HTMLElement>("receipt-total")
const receiptTendered=byId<HTMLElement>("receipt-tendered")
const receiptChange=byId<HTMLElement>("receipt-change")
const receiptId=byId<HTMLElement>("receipt-id")
const receiptSaleId=byId<HTMLElement>("receipt-sale-id")
const receiptHeading=byId<HTMLHeadingElement>("receipt-heading")
const receiptRecoveryActions=byId<HTMLDivElement>("receipt-recovery-actions")
const receiptRecoveryCopy=byId<HTMLParagraphElement>("receipt-recovery-copy")
const retrySaveReceiptBtn=byId<HTMLButtonElement>("retry-save-receipt-btn")
const checkOriginalBtn=byId<HTMLButtonElement>("check-original-btn")
const newSaleBtn=byId<HTMLButtonElement>("new-sale-btn")
const blockedStage=byId<HTMLElement>("blocked-stage")
const blockedHeading=byId<HTMLHeadingElement>("blocked-heading")

const expectedInstallationId=import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim()||null
const controller=new CashierController({
  storage:browserStorage(),
  api:createCashierApi({baseUrl:window.location.origin}),
  expectedInstallationId,
})
let latestSnapshot=controller.snapshot()
let previousViewKey:string|null=null
let previousReceiptUnsaved=false

function updateCashPreview():void {
  const sen=parseCashToSen(cashInput.value)
  if(sen===null){
    cashPreview.textContent="Enter an amount like 20.00"
    cashPreview.dataset.tone="invalid"
    cashInput.setAttribute("aria-invalid","true")
  }else if(sen<SLICE_TOTAL_SEN){
    cashPreview.textContent=`Short by ${formatSen(SLICE_TOTAL_SEN-sen)}`
    cashPreview.dataset.tone="invalid"
    cashInput.setAttribute("aria-invalid","true")
  }else{
    cashPreview.textContent=`Change due ${formatSen(sen-SLICE_TOTAL_SEN)}`
    cashPreview.dataset.tone="ok"
    cashInput.setAttribute("aria-invalid","false")
  }
}

function failureHeading(failure:CashierFailure):string {
  if(failure.code==="CHECKOUT_NOT_FOUND")return "No payment found yet"
  if(failure.kind==="validation")return "Check the cash amount"
  if(failure.kind==="auth")return "Staff session needed"
  if(failure.kind==="timeout")return "No reply in time"
  if(failure.kind==="network")return "Connection interrupted"
  if(failure.kind==="invalid-response")return "Unconfirmed payment response"
  if(failure.kind==="storage")return "Till storage issue"
  if(failure.status===409)return "Payment conflict"
  if(failure.status===400||failure.status===422)return "Payment rejected"
  return failure.status?`The API returned HTTP ${failure.status}`:"The API could not complete this request"
}

function renderConnection(health:HealthInfo|null,healthError:string|null):void {
  if(health){
    connection.dataset.status="ready"
    connection.dataset.installation=health.installationId
    connectionLabel.textContent=`API ready · ${health.brandName} · installation ${health.installationId}`
    connection.removeAttribute("title")
  }else if(healthError){
    connection.dataset.status="error"
    connection.dataset.installation=""
    connectionLabel.textContent="API unavailable"
    connection.title=healthError
  }else{
    connection.dataset.status="loading"
    connection.dataset.installation=""
    connectionLabel.textContent="Checking API…"
    connection.removeAttribute("title")
  }
}

function renderSession(snapshot:CashierSnapshot):void {
  disconnectBtn.hidden=!snapshot.tokenSet
  disconnectBtn.disabled=snapshot.busy
  verifySessionBtn.hidden=!(snapshot.tokenSet&&(snapshot.tokenStatus==="unverified"||snapshot.tokenStatus==="unavailable"))
  verifySessionBtn.disabled=snapshot.busy
  tokenInput.disabled=snapshot.busy
  connectBtn.disabled=snapshot.busy
  connectBtn.textContent=snapshot.tokenSet?"Replace":"Connect"
  tokenInput.placeholder=snapshot.tokenSet?"Paste a new token to replace":"Paste one-hour staff token"
  sessionStatus.classList.remove("is-ok","is-error")
  if(snapshot.coordinationError){
    sessionStatus.textContent=snapshot.coordinationError
    sessionStatus.classList.add("is-error")
  }else if(snapshot.sessionError){
    sessionStatus.textContent=snapshot.sessionError
    sessionStatus.classList.add("is-error")
  }else if(!snapshot.installationId){
    sessionStatus.textContent="API identity is not verified. Staff tokens and payments are unavailable."
  }else if(snapshot.tokenStatus==="none"){
    sessionStatus.textContent=`No staff session saved for installation ${snapshot.installationId}.`
  }else if(snapshot.tokenStatus==="unverified"){
    sessionStatus.textContent=`Staff token saved for installation ${snapshot.installationId} · not verified yet.`
  }else if(snapshot.tokenStatus==="verifying"){
    sessionStatus.textContent=`Verifying the staff session with installation ${snapshot.installationId}…`
  }else if(snapshot.tokenStatus==="verified"){
    sessionStatus.textContent=snapshot.apiReady
      ?`Staff session verified by installation ${snapshot.installationId}.`
      :`Staff session was verified, but the API is currently unavailable.`
    sessionStatus.classList.add("is-ok")
  }else if(snapshot.tokenStatus==="invalid"){
    sessionStatus.textContent=`Staff token rejected by installation ${snapshot.installationId}. Paste a current token.`
    sessionStatus.classList.add("is-error")
  }else{
    sessionStatus.textContent="Staff session could not be verified. No payment can be taken yet."
    sessionStatus.classList.add("is-error")
  }
}

function renderFailure(failure:CashierFailure|null,inlineValidation:boolean,blocked:boolean):void {
  if(!failure||blocked){
    failureCallout.hidden=true
    validationError.hidden=true
    return
  }
  if(inlineValidation){
    failureCallout.hidden=true
    validationError.textContent=failure.message
    validationError.hidden=false
    return
  }
  validationError.hidden=true
  failureTitle.textContent=failureHeading(failure)
  failureMessage.textContent=failure.message
  failureCallout.dataset.kind=failure.kind
  failureCallout.hidden=false
}

function renderPending(snapshot:CashierSnapshot):void {
  const pending=snapshot.state.pending
  if(!pending)return
  const reconciliation=pending.phase==="reconciliation"
  const canCheck=snapshot.apiReady&&snapshot.tokenStatus==="verified"&&!snapshot.coordinationError
  const blocker=snapshot.coordinationError
    ??(snapshot.tokenStatus==="invalid"
      ?"The staff token was rejected. Paste a current token."
      :snapshot.healthError??"Verify a staff session and API readiness")
  pendingHeading.textContent=reconciliation?"Payment needs review":"Checking payment"
  if(reconciliation){
    pendingCopy.textContent=`Do not collect cash again. This saved payment is on reconciliation hold. A manager must resolve the original sale; a receipt cannot be applied automatically.${canCheck?"":" A verified staff session and ready API are required first."}`
  }else if(!canCheck){
    pendingCopy.textContent=`Do not collect cash again. ${blocker} before checking this saved payment.`
  }else if(snapshot.canRetryCreation){
    pendingCopy.textContent="No payment was found yet. Check again, or retry the same saved sale with its original key. Never start a new sale for this payment."
  }else{
    pendingCopy.textContent="Do not collect cash again while this payment is unconfirmed. The till will look up the saved checkout and show the original receipt if it was recorded."
  }
  pendingMeta.textContent=`Checkout ${pending.checkoutId} · saved ${formatSavedTime(pending.startedAt)}`
  pendingMeta.title=`Checkout ${pending.checkoutId} · idempotency key saved`
  checkPaymentBtn.disabled=snapshot.busy||!canCheck
  checkPaymentLabel.textContent=snapshot.busy?"Checking…":"Check payment"
  retrySavedBtn.hidden=!snapshot.canRetryCreation
  retrySavedBtn.disabled=snapshot.busy||!canCheck
}

function formatSavedTime(iso:string):string {
  const date=new Date(iso)
  if(Number.isNaN(date.getTime()))return "just now"
  return date.toLocaleTimeString([],{hour:"2-digit",minute:"2-digit"})
}

function receiptLineElement(receipt:SaleResponse,lineIndex:number):HTMLLIElement {
  const line=receipt.lines[lineIndex]
  const item=document.createElement("li")
  item.className="receipt-line"
  const modifierTotal=line.modifiers.reduce((sum,modifier)=>sum+modifier.priceSen,0)
  const baseUnitSen=line.unitPriceSen-modifierTotal
  const main=document.createElement("div")
  main.className="receipt-line-main"
  const name=document.createElement("span")
  name.className="receipt-line-name"
  name.textContent=`${line.quantity}× ${line.name}`
  const amount=document.createElement("span")
  amount.className="receipt-line-amount"
  amount.textContent=formatSen(baseUnitSen*line.quantity)
  main.append(name,amount)
  item.append(main)
  if(line.modifiers.length>0){
    const modifiers=document.createElement("ul")
    modifiers.className="receipt-mod-list"
    for(const modifier of line.modifiers){
      const row=document.createElement("li")
      row.className="receipt-mod"
      const label=document.createElement("span")
      label.textContent=`+ ${modifier.name}${line.quantity>1?` ×${line.quantity}`:""}`
      const price=document.createElement("span")
      price.textContent=formatSen(modifier.priceSen*line.quantity)
      row.append(label,price)
      modifiers.append(row)
    }
    item.append(modifiers)
  }
  return item
}

function renderReceipt(snapshot:CashierSnapshot):void {
  const receipt=snapshot.state.receipt
  if(!receipt)return
  const unsaved=Boolean(snapshot.state.pending)
  receiptBrand.textContent=snapshot.state.receiptBrandName??"Taukei"
  receiptOrder.textContent=`#${receipt.orderNumber}`
  receiptDate.textContent=receipt.businessDate
  receiptLines.replaceChildren(...receipt.lines.map((_,index)=>receiptLineElement(receipt,index)))
  receiptTotal.textContent=formatSen(receipt.totalSen)
  receiptTendered.textContent=formatSen(receipt.tenderedSen)
  receiptChange.textContent=formatSen(receipt.changeSen)
  receiptId.textContent=receipt.receiptId
  receiptSaleId.textContent=receipt.saleId
  const locked=snapshot.blocked
  newSaleBtn.disabled=snapshot.busy||unsaved||locked
  newSaleBtn.title=locked
    ?"The till is locked. Do not collect cash until a manager reconciles this payment."
    :unsaved?"This receipt could not be stored yet. Recover it before starting another sale.":""
  receiptRecoveryActions.hidden=!unsaved
  const held=snapshot.state.pending?.phase==="reconciliation"||locked
  receiptRecoveryCopy.textContent=locked
    ?"This receipt is visible on this screen, but the till could not save its recovery state and is locked. Keep it visible; do not collect cash again. A manager must reconcile it."
    :held
      ?"This receipt is still only on this screen, and the saved checkout is on reconciliation hold. Keep it visible; retrying save cannot clear the hold. A manager must reconcile the original sale."
      :"Paid, but this receipt is not saved yet. Keep this screen open and retry, or check the original payment."
  retrySaveReceiptBtn.disabled=snapshot.busy||held
  retrySaveReceiptBtn.title=held?"Reconciliation hold must be resolved by a manager. Saving the receipt cannot clear it.":""
  const canCheck=!locked&&snapshot.apiReady&&snapshot.tokenStatus==="verified"&&!snapshot.coordinationError
  checkOriginalBtn.disabled=snapshot.busy||!canCheck
}

function controlIsUsable(element:HTMLElement|null):boolean {
  if(!element||!element.isConnected||element.hidden||element.closest("[hidden]"))return false
  return !(element instanceof HTMLButtonElement||element instanceof HTMLInputElement)||!element.disabled
}

function focusView(view:string):void {
  if(view==="receipt")receiptHeading.focus({preventScroll:false})
  else if(view==="pending"||view==="review")pendingHeading.focus({preventScroll:false})
  else if(view==="blocked")blockedHeading.focus({preventScroll:false})
  else cashHeading.focus({preventScroll:false})
}

function render(snapshot:CashierSnapshot):void {
  const activeBefore=document.activeElement instanceof HTMLElement?document.activeElement:null
  latestSnapshot=snapshot
  const {pending,receipt,failure}=snapshot.state
  const {blocked}=snapshot
  const canOperate=snapshot.apiReady&&snapshot.tokenStatus==="verified"&&!snapshot.coordinationError
  const view=receipt?"receipt":blocked?"blocked":pending?(pending.phase==="reconciliation"?"review":"pending"):"ready"
  handoff(pending||blocked ? "Resolve the saved checkout before switching roles."
    : snapshot.busy ? "Checking till…"
    : snapshot.tokenSet ? "Sign out before switching roles."
    : !snapshot.installationId||snapshot.coordinationError||snapshot.sessionError ? "Verify till access before switching roles." : "")
  renderConnection(snapshot.health,snapshot.healthError)
  renderSession(snapshot)

  const inlineValidation=view==="ready"&&failure?.kind==="validation"
  renderFailure(failure,inlineValidation,blocked)
  cashStage.hidden=view!=="ready"
  pendingStage.hidden=view!=="pending"&&view!=="review"
  receiptStage.hidden=view!=="receipt"
  blockedStage.hidden=view!=="blocked"

  if(view==="blocked"){
    stateStamp.dataset.tone="error"
    stateStampLabel.textContent="Till locked"
  }else if(view==="receipt"){
    stateStamp.dataset.tone=blocked?"error":"paid"
    stateStampLabel.textContent=blocked?"Paid · till locked":"Paid"
    renderReceipt(snapshot)
  }else if(view==="pending"||view==="review"){
    if(view==="review"){
      stateStamp.dataset.tone="conflict"
      stateStampLabel.textContent="Needs review"
    }else{
      stateStamp.dataset.tone="pending"
      stateStampLabel.textContent=snapshot.busy?"Checking payment":"Awaiting confirmation"
    }
    renderPending(snapshot)
  }else{
    if(snapshot.coordinationError){
      stateStamp.dataset.tone="error"
      stateStampLabel.textContent="Till paused"
      payHint.textContent=snapshot.coordinationError
    }else if(!snapshot.installationId){
      if(snapshot.healthError){
        stateStamp.dataset.tone="error"
        stateStampLabel.textContent="Backend not verified"
        payHint.textContent=snapshot.healthError
      }else{
        stateStamp.dataset.tone="pending"
        stateStampLabel.textContent="Checking API"
        payHint.textContent="Verify the API installation before taking payment."
      }
    }else if(!snapshot.apiReady){
      stateStamp.dataset.tone="error"
      stateStampLabel.textContent="Payment unavailable"
      payHint.textContent=snapshot.healthError??"The API is unavailable. No payment can be taken until readiness returns."
    }else if(snapshot.tokenStatus!=="verified"){
      stateStamp.dataset.tone="pending"
      stateStampLabel.textContent="Session not verified"
      payHint.textContent=snapshot.tokenStatus==="invalid"
        ?"The staff token was rejected. Paste a current token."
        :snapshot.tokenStatus==="verifying"
          ?"Verifying the staff session with this installation…"
          :"Verify a staff session for this installation before taking payment."
    }else{
      stateStamp.dataset.tone="ready"
      stateStampLabel.textContent="Ready to charge"
      payHint.textContent="Enter the amount offered. Wait for the verified cash prompt before taking money."
    }
    payBtn.disabled=snapshot.busy||!canOperate
    updateCashPreview()
  }

  const viewKey=view==="receipt"&&receipt
    ?`receipt:${receipt.receiptId}`
    :view==="blocked"?"blocked"
    :pending?`${view}:${pending.checkoutId}:${pending.phase}`
    :"ready"
  const receiptUnsaved=view==="receipt"&&Boolean(pending&&receipt)
  const activeLost=Boolean(activeBefore&&activeBefore!==document.body&&!controlIsUsable(activeBefore))
  // Keep the role and session controls in view on a fresh till. Recovery still takes focus.
  const initialReady=previousViewKey===null&&view==="ready"
  const settledReceipt=previousViewKey===viewKey&&previousReceiptUnsaved&&!receiptUnsaved
  if((viewKey!==previousViewKey&&!initialReady)||activeLost||settledReceipt)
    focusView(view)
  previousViewKey=viewKey
  previousReceiptUnsaved=receiptUnsaved
}

controller.subscribe(render)
render(controller.snapshot())
updateCashPreview()
void controller.init()

sessionForm.addEventListener("submit",async event=>{
  event.preventDefault()
  const connected=await controller.connect(tokenInput.value)
  if(connected)tokenInput.value=""
})

disconnectBtn.addEventListener("click",()=>{
  void controller.disconnect()
})

verifySessionBtn.addEventListener("click",()=>{
  void controller.verifySavedSession()
})

healthRefresh.addEventListener("click",()=>{
  void controller.checkHealth()
})

cashInput.addEventListener("input",()=>{
  if(latestSnapshot.state.failure?.kind==="validation")controller.clearValidationFailure()
  updateCashPreview()
})

useTwentyBtn.addEventListener("click",()=>{
  cashInput.value="20.00"
  if(latestSnapshot.state.failure?.kind==="validation")controller.clearValidationFailure()
  updateCashPreview()
  cashInput.focus()
})

cashForm.addEventListener("submit",async event=>{
  event.preventDefault()
  await controller.submitCash(cashInput.value,amount=>window.confirm("Checkout verified. Take "+formatSen(amount)+" now. Confirm only after receiving cash. Cancel to hold for manager review."))
})

checkPaymentBtn.addEventListener("click",()=>{
  void controller.recoverPending()
})

retrySavedBtn.addEventListener("click",()=>{
  void controller.retrySavedSale()
})

retrySaveReceiptBtn.addEventListener("click",()=>{
  void controller.retrySaveReceipt()
})

checkOriginalBtn.addEventListener("click",()=>{
  void controller.recoverPending()
})

newSaleBtn.addEventListener("click",async()=>{
  await controller.resetForNewSale()
  cashInput.value="20.00"
  updateCashPreview()
  if(!latestSnapshot.state.receipt&&!latestSnapshot.state.pending&&!latestSnapshot.blocked&&!latestSnapshot.busy)
    cashInput.focus()
})

sessionForm.removeAttribute("hidden")
sessionForm.removeAttribute("inert")
sessionForm.removeAttribute("aria-hidden")
cashForm.removeAttribute("inert")
cashForm.removeAttribute("aria-hidden")
