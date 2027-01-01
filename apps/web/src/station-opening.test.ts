import {describe,expect,it} from "vitest"
import {
  beginOpeningIntent,clearOpeningIntentExact,inspectOpeningJournal,newOpeningIntent,openingRequest,
  parseOpeningOutcome,parseOpeningScope,sameOpeningIntent,scopeMatchesIntent,
  type OpeningScopeV1,
} from "./station-opening"
import type {KeyValueStore} from "./types"

const site="central", key="taukei.opening.central"
const fingerprint=Array(32).fill("AB").join(":")
const scope:OpeningScopeV1={schemaVersion:1,installationId:site,outletId:"outlet-central",staffId:"clerk",sessionVersion:3,
  deviceFingerprint:fingerprint,openingEvidenceEligible:true}
const input={scope,intentId:"00000000-0000-4000-8000-000000000001",shiftId:"morning",openingSen:20000,createdAt:"2027-01-01T09:00:00.123Z"}
function memory():KeyValueStore{
  const rows=new Map<string,string>()
  return {getItem:k=>rows.get(k)??null,setItem:(k,v)=>{rows.set(k,v)},removeItem:k=>{rows.delete(k)}}
}
const outcome={installationId:site,outletId:scope.outletId,staffId:scope.staffId,sessionVersion:scope.sessionVersion,
  deviceFingerprint:fingerprint,intentId:input.intentId,shiftId:input.shiftId,openingSen:input.openingSen,
  openedAt:"2027-01-01T09:00:01.123456+00:00",practice:true,decision:"COMMITTED",status:"open"}

describe("opening evidence journal",()=>{
  it("requires the exact fresh scope and exact identity binding",()=>{
    expect(parseOpeningScope(scope,site)).toEqual(scope)
    const intent=newOpeningIntent(input,site)
    expect(scopeMatchesIntent(scope,intent)).toBe(true)
    for(const changed of [{schemaVersion:2},{installationId:"other"},{outletId:"outlet-other"},{staffId:""},
      {sessionVersion:3.5},{sessionVersion:0},{sessionVersion:2147483648},{deviceFingerprint:"invalid"},
      {deviceFingerprint:fingerprint.toLowerCase()},{deviceFingerprint:fingerprint+"\n"},{openingEvidenceEligible:false},{token:"must-not-be-present"}]){
      expect(parseOpeningScope({...scope,...changed},site)).toBeNull()
    }
    for(const changed of [{staffId:"other"},{sessionVersion:4},{deviceFingerprint:Array(32).fill("CD").join(":")}]){
      expect(scopeMatchesIntent({...scope,...changed},intent)).toBe(false)
    }
  })
  it("persists only the explicit tokenless intent, verifies readback and refuses overwrite",()=>{
    const storage=memory()
    const intent=beginOpeningIntent(storage,key,site,input)
    expect(inspectOpeningJournal(storage,key,site)).toEqual({state:"pending",record:intent,raw:JSON.stringify(intent)})
    expect(Object.keys(intent).sort()).toEqual(["version","schemaVersion","intentId","installationId","outletId","staffId","sessionVersion","deviceFingerprint","shiftId","openingSen","createdAt"].sort())
    const request=openingRequest(intent)
    expect(request).toEqual({intentId:input.intentId,shiftId:input.shiftId,openingSen:input.openingSen,
      expectedScope:{installationId:site,outletId:scope.outletId,staffId:scope.staffId,
        sessionVersion:scope.sessionVersion,deviceFingerprint:fingerprint}})
    // The nested request is a projection, not a mutable alias of the stored intent.
    request.expectedScope.staffId="other"
    expect(intent.staffId).toBe(scope.staffId)
    expect(storage.getItem(key)).toBe(JSON.stringify(intent))
    expect(()=>beginOpeningIntent(storage,key,site,{...input,openingSen:1})).toThrow(/not empty/)
    expect(storage.getItem(key)).toBe(JSON.stringify(intent))
  })
  it("holds legacy, invalid and unavailable records without rewriting them",()=>{
    const storage=memory()
    for(const [raw,state] of [[JSON.stringify({shiftId:"old",openingSen:0}),"legacy"],["invalid","invalid"],
      [JSON.stringify({...newOpeningIntent(input,site),version:2}),"invalid"],
      [JSON.stringify({...newOpeningIntent(input,site),deviceFingerprint:"bad"}),"invalid"],
      [JSON.stringify({...newOpeningIntent(input,site),deviceFingerprint:fingerprint.toLowerCase()}),"invalid"]]){
      storage.setItem(key,raw)
      expect(inspectOpeningJournal(storage,key,site).state).toBe(state)
      expect(()=>beginOpeningIntent(storage,key,site,input)).toThrow()
      expect(storage.getItem(key)).toBe(raw)
    }
    const unreadable={...storage,getItem(){throw Error("unavailable")}}
    expect(inspectOpeningJournal(unreadable,key,site).state).toBe("unreadable")
    expect(()=>beginOpeningIntent(unreadable,key,site,input)).toThrow()
    expect(storage.getItem(key)).not.toBeNull()
  })
  it("does not grant a send when storage write or exact readback fails",()=>{
    const storage=memory()
    expect(()=>beginOpeningIntent({...storage,setItem(){throw Error("quota")}},key,site,input)).toThrow(/quota/)
    expect(storage.getItem(key)).toBeNull()
    expect(()=>beginOpeningIntent({...storage,setItem(k,v){storage.setItem(k,v+" ")}},key,site,input)).toThrow(/readback/)
    expect(storage.getItem(key)).toMatch(/ $/)
  })
  it("clears only the original raw intent; stale generation, reordered bytes and removal failure stay held",()=>{
    const storage=memory(), record=beginOpeningIntent(storage,key,site,input),raw=JSON.stringify(record)
    const changed={...record,intentId:"00000000-0000-4000-8000-000000000002"}
    expect(sameOpeningIntent(record,changed)).toBe(false)
    storage.setItem(key,JSON.stringify(changed))
    expect(clearOpeningIntentExact(storage,key,site,record,raw)).toBe(false)
    expect(storage.getItem(key)).toBe(JSON.stringify(changed))
    storage.setItem(key,raw+" ")
    expect(clearOpeningIntentExact(storage,key,site,record,raw)).toBe(false)
    expect(storage.getItem(key)).toBe(raw+" ")
    storage.setItem(key,raw)
    expect(clearOpeningIntentExact({...storage,removeItem(){throw Error("blocked")}},key,site,record,raw)).toBe(false)
    expect(storage.getItem(key)).toBe(raw)
    expect(clearOpeningIntentExact(storage,key,site,record,raw)).toBe(true)
    expect(inspectOpeningJournal(storage,key,site).state).toBe("absent")
  })
  it("accepts only exact typed committed open/closed or fenced outcomes",()=>{
    const intent=newOpeningIntent(input,site)
    expect(parseOpeningOutcome(outcome,scope,intent)?.kind).toBe("open")
    expect(parseOpeningOutcome({...outcome,status:"closed"},scope,intent)?.kind).toBe("closed")
    expect(parseOpeningOutcome({...outcome,decision:"FENCED_NO_OPENING",status:"FENCED_NO_OPENING"},scope,intent)?.kind).toBe("fenced")
    for(const change of [{installationId:"other"},{outletId:"outlet-other"},{staffId:"other"},{sessionVersion:4},
      {deviceFingerprint:Array(32).fill("CD").join(":")},{intentId:"00000000-0000-4000-8000-000000000002"},{shiftId:"Morning"},
      {openingSen:20001},{openedAt:"1"},{openedAt:null},{practice:false},{decision:"FENCED_NO_OPENING"},{status:"FENCED_NO_OPENING"},{extra:true}]){
      expect(parseOpeningOutcome({...outcome,...change},scope,intent)).toBeNull()
    }
    expect(parseOpeningOutcome(outcome,{...scope,sessionVersion:4},intent)).toBeNull()
  })
})
