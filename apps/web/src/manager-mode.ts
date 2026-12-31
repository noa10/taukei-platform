export type ManagerMode="legacy"|"read-only"

// Explicit build-time mode. Unset keeps the existing manager behaviour; any
// defined but unrecognised or empty value fails closed instead of exposing
// legacy mutation controls.
export function managerMode(value:string|undefined):ManagerMode|null {
  if(value===undefined)return "legacy"
  const configured=value.trim()
  if(configured==="legacy")return "legacy"
  return configured==="read-only"?"read-only":null
}
