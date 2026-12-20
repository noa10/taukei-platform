import {STATE_KEY_PREFIX,TOKEN_KEY_PREFIX,type CashierScope} from "./types"

export interface CashierCoordinator {
  runExclusive<T>(target:string,installationId:string,task:()=>Promise<T>):Promise<T>
  subscribe(listener:(target:string,installationId:string)=>void):()=>void
}

const SCOPE_MISSING_MESSAGE="The till could not open its shared browser lock. Payment and recovery are paused."

export function createLocalCoordinator():CashierCoordinator {
  const tails=new Map<string,Promise<unknown>>()
  return {
    async runExclusive(target,installationId,task) {
      const key=JSON.stringify([target,installationId])
      const previous=tails.get(key)??Promise.resolve()
      let release!:()=>void
      const gate=new Promise<void>(resolve=>{release=resolve})
      const tail=previous.then(()=>gate,()=>gate)
      tails.set(key,tail)
      await previous.catch(()=>undefined)
      try {
        return await task()
      }finally{
        release()
        if(tails.get(key)===tail)tails.delete(key)
      }
    },
    subscribe() {
      return()=>{}
    },
  }
}

interface LockManagerLike {
  request<T>(
    name:string,
    options:{mode:"exclusive"},
    callback:()=>Promise<T>,
  ):Promise<T>
}

function scopeFromStorageKey(key:string|null):CashierScope|null {
  if(key===null)return null
  for(const prefix of [STATE_KEY_PREFIX,TOKEN_KEY_PREFIX]){
    if(!key.startsWith(prefix))continue
    try {
      const parsed:unknown=JSON.parse(decodeURIComponent(key.slice(prefix.length)))
      if(Array.isArray(parsed)&&parsed.length===2
        &&typeof parsed[0]==="string"&&typeof parsed[1]==="string")
        return {target:parsed[0],installationId:parsed[1]}
    } catch {
      return null
    }
  }
  return null
}

export function createBrowserCoordinator():CashierCoordinator {
  const locks=(typeof navigator!=="undefined"?(navigator as Navigator&{locks?:LockManagerLike}).locks:undefined)
  return {
    async runExclusive(target,installationId,task) {
      if(!locks)throw new Error(SCOPE_MISSING_MESSAGE)
      const name=`taukei.cashier.lock.v3:${encodeURIComponent(JSON.stringify([target,installationId]))}`
      return locks.request(name,{mode:"exclusive"},task)
    },
    subscribe(listener) {
      if(typeof window==="undefined")return()=>{}
      const onStorage=(event:StorageEvent)=>{
        const scope=scopeFromStorageKey(event.key)
        if(scope)listener(scope.target,scope.installationId)
      }
      window.addEventListener("storage",onStorage)
      return()=>window.removeEventListener("storage",onStorage)
    },
  }
}

export function createDefaultCoordinator():CashierCoordinator {
  if(typeof window!=="undefined"&&typeof navigator!=="undefined"&&typeof localStorage!=="undefined")
    return createBrowserCoordinator()
  return createLocalCoordinator()
}
