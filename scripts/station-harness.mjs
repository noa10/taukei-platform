import {readFileSync} from 'node:fs'

export const stationFixtureNames=['ca.crt','till.crt','till.key','h']

export function readStationFixtures(directory,reader=readFileSync) {
  const fixtures={}
  for(const name of stationFixtureNames)fixtures[name]=reader(directory+'/'+name)
  return fixtures
}

export function combineHarnessFailures(primary,cleanup) {
  const errors=[primary,cleanup].filter(Boolean)
  if(errors.length===0)return null
  if(errors.length===1)return errors[0]
  return new AggregateError(errors,errors.map(error=>error.message).join('; '))
}
