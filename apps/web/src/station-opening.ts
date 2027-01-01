// Versioned, tokenless opening-intent journal and exact opening-evidence
// response guards for the practice station (POS4 macOS M1-02).
//
// The journal is local browser storage only: it never contains a bearer token,
// key, or session secret. The server opening authority remains the only source
// of truth; a stored intent is always resolved through freshly authenticated
// `/opening/scope`, exact `/opening/lookup`, or an explicitly authorized
// `/opening/reconcile`.
import type {KeyValueStore} from "./types"

export const OPENING_JOURNAL_PREFIX="taukei.opening."
export const OPENING_LEGACY_KEY_PREFIX=OPENING_JOURNAL_PREFIX
export const OPENING_JOURNAL_VERSION=1 as const
export const OPENING_SCOPE_SCHEMA_VERSION=1 as const

const UUID_PATTERN=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/
const SHIFT_ID_PATTERN=/^[a-zA-Z0-9_-]{1,100}$/
const MAX_OPENING_SEN=99999999

export function openingJournalKey(site:string):string {
  return OPENING_JOURNAL_PREFIX+site
}

export function isOpeningUuid(value:unknown):value is string {
  return typeof value==="string"&&UUID_PATTERN.test(value)
}

export function isOpeningShiftId(value:unknown):value is string {
  return typeof value==="string"&&SHIFT_ID_PATTERN.test(value)
}

export function isOpeningSen(value:unknown):value is number {
  return typeof value==="number"&&Number.isInteger(value)&&value>=0&&value<=MAX_OPENING_SEN
}

function isIdentityText(value:unknown):value is string {
  return typeof value==="string"&&value.length>0&&value.length<=256&&!/[\x00-\x1f\x7f]/.test(value)
}

function isFingerprint(value:unknown):value is string {
  return typeof value==="string"&&value.length===95&&/^(?:[0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(value)
}

function isSessionVersion(value:unknown):value is number {
  return typeof value==="number"&&Number.isInteger(value)&&value>0&&value<=2147483647
}

function isTimestamp(value:unknown):value is string {
  return typeof value==="string"&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)
    &&Number.isFinite(Date.parse(value))
}

function isRecord(value:unknown):value is Record<string,unknown> {
  return !!value&&typeof value==="object"&&!Array.isArray(value)
}

function exactKeys(value:Record<string,unknown>,keys:readonly string[]):boolean {
  const actual=Object.keys(value).sort()
  const expected=[...keys].sort()
  return actual.length===expected.length&&actual.every((key,index)=>key===expected[index])
}

export interface OpeningScopeV1 {
  schemaVersion:1
  installationId:string
  outletId:string
  staffId:string
  sessionVersion:number
  deviceFingerprint:string
  openingEvidenceEligible:true
}

const SCOPE_KEYS=[
  "schemaVersion","installationId","outletId","staffId","sessionVersion",
  "deviceFingerprint","openingEvidenceEligible",
] as const

/** Parses a fresh `GET /api/v1/catalog/opening/scope` v1 response for this site. */
export function parseOpeningScope(raw:unknown,site:string):OpeningScopeV1|null {
  if(!isRecord(raw)||!exactKeys(raw,SCOPE_KEYS))return null
  if(raw.schemaVersion!==OPENING_SCOPE_SCHEMA_VERSION)return null
  if(!isIdentityText(raw.installationId)||raw.installationId!==site)return null
  if(!isIdentityText(raw.outletId)||raw.outletId!=="outlet-"+site)return null
  if(!isIdentityText(raw.staffId))return null
  if(!isSessionVersion(raw.sessionVersion))return null
  if(!isFingerprint(raw.deviceFingerprint))return null
  if(raw.openingEvidenceEligible!==true)return null
  return {
    schemaVersion:1,
    installationId:raw.installationId,
    outletId:raw.outletId,
    staffId:raw.staffId,
    sessionVersion:raw.sessionVersion,
    deviceFingerprint:raw.deviceFingerprint,
    openingEvidenceEligible:true,
  }
}

export interface OpeningIntentRecord {
  version:1
  schemaVersion:1
  intentId:string
  installationId:string
  outletId:string
  staffId:string
  sessionVersion:number
  deviceFingerprint:string
  shiftId:string
  openingSen:number
  createdAt:string
}

const INTENT_KEYS=[
  "version","schemaVersion","intentId","installationId","outletId","staffId",
  "sessionVersion","deviceFingerprint","shiftId","openingSen","createdAt",
] as const

function parseIntentRecord(value:unknown,site:string):OpeningIntentRecord|null {
  if(!isRecord(value)||!exactKeys(value,INTENT_KEYS))return null
  if(value.version!==OPENING_JOURNAL_VERSION||value.schemaVersion!==OPENING_SCOPE_SCHEMA_VERSION)return null
  if(!isOpeningUuid(value.intentId))return null
  if(!isIdentityText(value.installationId)||!isIdentityText(value.outletId)
    ||value.installationId!==site||value.outletId!=="outlet-"+site)return null
  if(!isIdentityText(value.staffId)||!isSessionVersion(value.sessionVersion)
    ||!isFingerprint(value.deviceFingerprint))return null
  if(!isOpeningShiftId(value.shiftId)||!isOpeningSen(value.openingSen))return null
  if(!isTimestamp(value.createdAt))return null
  return {
    version:1,
    schemaVersion:1,
    intentId:value.intentId,
    installationId:value.installationId,
    outletId:value.outletId,
    staffId:value.staffId,
    sessionVersion:value.sessionVersion,
    deviceFingerprint:value.deviceFingerprint,
    shiftId:value.shiftId,
    openingSen:value.openingSen,
    createdAt:value.createdAt,
  }
}

export type OpeningJournalState=
  |{state:"absent"}
  |{state:"pending";record:OpeningIntentRecord;raw:string}
  |{state:"legacy";shiftId:string;openingSen:number;raw:string}
  |{state:"invalid"}
  |{state:"unreadable"}

/**
 * Reads the journal without writing. Every non-absent state is a hold: a
 * pending intent needs exact authenticated resolution, and legacy, malformed or
 * unreadable records must never be guessed into a new session or cleared.
 */
export function inspectOpeningJournal(
  storage:Pick<KeyValueStore,"getItem">,key:string,site:string,
):OpeningJournalState {
  let raw:string|null
  try {
    raw=storage.getItem(key)
  } catch {
    return {state:"unreadable"}
  }
  if(raw===null)return {state:"absent"}
  let parsed:unknown
  try {
    parsed=JSON.parse(raw)
  } catch {
    return {state:"invalid"}
  }
  if(!isRecord(parsed))return {state:"invalid"}
  if("version" in parsed||"schemaVersion" in parsed){
    const record=parseIntentRecord(parsed,site)
    return record?{state:"pending",record,raw}:{state:"invalid"}
  }
  // Pre-journal builds stored exactly {shiftId, openingSen} with no identity.
  if(exactKeys(parsed,["shiftId","openingSen"])
    &&isOpeningShiftId(parsed.shiftId)&&isOpeningSen(parsed.openingSen))
    return {state:"legacy",shiftId:parsed.shiftId,openingSen:parsed.openingSen,raw}
  return {state:"invalid"}
}

export function sameOpeningIntent(
  left:OpeningIntentRecord|null|undefined,right:OpeningIntentRecord|null|undefined,
):boolean {
  return Boolean(left&&right
    &&left.version===right.version
    &&left.schemaVersion===right.schemaVersion
    &&left.intentId===right.intentId
    &&left.installationId===right.installationId
    &&left.outletId===right.outletId
    &&left.staffId===right.staffId
    &&left.sessionVersion===right.sessionVersion
    &&left.deviceFingerprint===right.deviceFingerprint
    &&left.shiftId===right.shiftId
    &&left.openingSen===right.openingSen
    &&left.createdAt===right.createdAt)
}

export function scopeMatchesIntent(scope:OpeningScopeV1,intent:OpeningIntentRecord):boolean {
  return scope.schemaVersion===intent.schemaVersion
    &&scope.installationId===intent.installationId
    &&scope.outletId===intent.outletId
    &&scope.staffId===intent.staffId
    &&scope.sessionVersion===intent.sessionVersion
    &&scope.deviceFingerprint===intent.deviceFingerprint
}

export interface BeginningOpening {
  scope:OpeningScopeV1
  shiftId:string
  openingSen:number
  intentId:string
  createdAt:string
}

export function newOpeningIntent(input:BeginningOpening,site:string):OpeningIntentRecord {
  const {scope}=input
  if(scope.schemaVersion!==OPENING_SCOPE_SCHEMA_VERSION
    ||!isIdentityText(scope.installationId)||!isIdentityText(scope.outletId)
    ||scope.installationId!==site||scope.outletId!=="outlet-"+site
    ||!isIdentityText(scope.staffId)||!isSessionVersion(scope.sessionVersion)
    ||!isFingerprint(scope.deviceFingerprint)||scope.openingEvidenceEligible!==true)
    throw new Error("Invalid opening scope.")
  if(!isOpeningUuid(input.intentId))throw new Error("Invalid opening intent.")
  if(!isOpeningShiftId(input.shiftId)||!isOpeningSen(input.openingSen))
    throw new Error("Invalid opening request.")
  if(!isTimestamp(input.createdAt))throw new Error("Invalid opening timestamp.")
  return {
    version:1,
    schemaVersion:1,
    intentId:input.intentId,
    installationId:scope.installationId,
    outletId:scope.outletId,
    staffId:scope.staffId,
    sessionVersion:scope.sessionVersion,
    deviceFingerprint:scope.deviceFingerprint,
    shiftId:input.shiftId,
    openingSen:input.openingSen,
    createdAt:input.createdAt,
  }
}

export class OpeningJournalConflict extends Error {
  constructor(message:string) {
    super(message)
    this.name="OpeningJournalConflict"
  }
}

/**
 * Persists the intent before any opening POST. Refuses to overwrite any
 * existing record (pending, legacy, invalid or unreadable) and verifies the
 * exact readback before returning.
 */
export function beginOpeningIntent(
  storage:Pick<KeyValueStore,"getItem"|"setItem">,key:string,site:string,input:BeginningOpening,
):OpeningIntentRecord {
  const record=newOpeningIntent(input,site)
  const before=inspectOpeningJournal(storage,key,site)
  if(before.state!=="absent")
    throw new OpeningJournalConflict(`Opening journal is not empty (${before.state}).`)
  const raw=JSON.stringify(record)
  storage.setItem(key,raw)
  const stored=inspectOpeningJournal(storage,key,site)
  if(stored.state!=="pending"||stored.raw!==raw||!sameOpeningIntent(stored.record,record))
    throw new OpeningJournalConflict("Opening journal readback did not match the saved intent.")
  return record
}

/**
 * Removes the journal only when the stored record is exactly this intent. Any
 * changed, corrupt or unreadable record is left untouched.
 */
export function clearOpeningIntentExact(
  storage:Pick<KeyValueStore,"getItem"|"removeItem">,key:string,site:string,record:OpeningIntentRecord,expectedRaw:string,
):boolean {
  try {
    const current=inspectOpeningJournal(storage,key,site)
    if(current.state!=="pending"||current.raw!==expectedRaw||!sameOpeningIntent(current.record,record))return false
    storage.removeItem(key)
    return inspectOpeningJournal(storage,key,site).state==="absent"
  } catch {
    return false
  }
}

/** All typed decisions carry the immutable persisted intent's scope as an
 * equality precondition; it never replaces fresh server authentication. */
export function openingRequest(record:OpeningIntentRecord){
  return {intentId:record.intentId,shiftId:record.shiftId,openingSen:record.openingSen,expectedScope:{
    installationId:record.installationId,outletId:record.outletId,staffId:record.staffId,
    sessionVersion:record.sessionVersion,deviceFingerprint:record.deviceFingerprint,
  }}
}

export type OpeningOutcome=
  |{kind:"open";decision:"COMMITTED";status:"open";openedAt:string}
  |{kind:"closed";decision:"COMMITTED";status:"closed";openedAt:string}
  |{kind:"fenced";decision:"FENCED_NO_OPENING";status:"FENCED_NO_OPENING";openedAt:string}

const OUTCOME_KEYS=[
  "installationId","outletId","staffId","sessionVersion","deviceFingerprint",
  "intentId","shiftId","openingSen","openedAt","practice","decision","status",
] as const

/**
 * Validates an exact disposition from `/opening`, `/opening/lookup` or
 * `/opening/reconcile` against both the fresh authorized scope and the stored
 * intent. Anything not exact is refused and the caller keeps holding.
 */
export function parseOpeningOutcome(
  raw:unknown,scope:OpeningScopeV1,intent:OpeningIntentRecord,
):OpeningOutcome|null {
  if(!isRecord(raw)||!exactKeys(raw,OUTCOME_KEYS))return null
  if(raw.installationId!==scope.installationId||raw.outletId!==scope.outletId
    ||raw.staffId!==scope.staffId||raw.sessionVersion!==scope.sessionVersion
    ||raw.deviceFingerprint!==scope.deviceFingerprint)return null
  if(raw.installationId!==intent.installationId||raw.outletId!==intent.outletId
    ||raw.staffId!==intent.staffId||raw.sessionVersion!==intent.sessionVersion
    ||raw.deviceFingerprint!==intent.deviceFingerprint)return null
  if(raw.intentId!==intent.intentId||raw.shiftId!==intent.shiftId
    ||raw.openingSen!==intent.openingSen)return null
  if(raw.practice!==true||!isTimestamp(raw.openedAt))return null
  if(raw.decision==="COMMITTED"&&raw.status==="open")
    return {kind:"open",decision:"COMMITTED",status:"open",openedAt:raw.openedAt}
  if(raw.decision==="COMMITTED"&&raw.status==="closed")
    return {kind:"closed",decision:"COMMITTED",status:"closed",openedAt:raw.openedAt}
  if(raw.decision==="FENCED_NO_OPENING"&&raw.status==="FENCED_NO_OPENING")
    return {kind:"fenced",decision:"FENCED_NO_OPENING",status:"FENCED_NO_OPENING",openedAt:raw.openedAt}
  return null
}
