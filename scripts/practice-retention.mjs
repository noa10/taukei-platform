// Provision once per installation, outside both station and API restore sets.
// The UUID must be pinned in independent operator configuration.
import {randomUUID} from 'node:crypto'
import {statSync,unlinkSync,writeFileSync} from 'node:fs'
import {DatabaseSync} from 'node:sqlite'

const identity=`CREATE TABLE identity(id TEXT PRIMARY KEY) STRICT`
const schema=`CREATE TABLE spent (
  request TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('receipt','kitchen')),
  target TEXT NOT NULL UNIQUE, attempt TEXT NOT NULL UNIQUE,
  PRIMARY KEY(request,kind)
) STRICT`
const expectedShape=(()=>{
  const db=new DatabaseSync(':memory:')
  try{
    db.exec(identity+';'+schema)
    return shape(db)
  }finally{db.close()}
})()
function shape(db){
  return JSON.stringify(db.prepare('SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY type,name').all())
}
export function provisionRetention(path){
  writeFileSync(path,'',{flag:'wx',mode:0o600})
  let db
  try{
    db=new DatabaseSync(path)
    const id=randomUUID()
    db.exec('PRAGMA synchronous=FULL; PRAGMA journal_mode=DELETE; PRAGMA user_version=1; BEGIN;'+
      identity+';'+schema)
    db.prepare('INSERT INTO identity VALUES (?)').run(id)
    db.exec('COMMIT')
    return id
  }catch(error){
    try{db?.close()}catch{}
    db=undefined
    try{unlinkSync(path)}catch{}
    throw error
  }finally{db?.close()}
}

export function retention(path,id){
  const file=statSync(path,{bigint:true})
  if(!file.isFile()||!file.size||typeof id!=='string'||!id)throw Error('Missing retention store')
  const db=new DatabaseSync(path)
  function verify(){
    const current=statSync(path,{bigint:true})
    if(file.dev!==current.dev||file.ino!==current.ino||
      db.prepare('SELECT id FROM identity').get()?.id!==id||
      shape(db)!==expectedShape||
      db.prepare('PRAGMA user_version').get().user_version!==1||
      db.prepare('PRAGMA journal_mode').get().journal_mode!=='delete')
      throw Error('Wrong retention store')
  }
  try{
    db.exec('PRAGMA busy_timeout=3000; PRAGMA synchronous=FULL; PRAGMA fullfsync=ON')
    verify()
    if(db.prepare('PRAGMA quick_check').get().quick_check!=='ok')throw Error('Damaged retention store')
  }catch(error){db.close();throw error}
  return {
    close:()=>db.close(),
    reserve({requestId,kind,target,attempt}){
      verify()
      // Autocommit before the API call. Never release a reservation, even
      // after a denial, crash, timeout or lost response.
      try{
        db.prepare('INSERT INTO spent VALUES (?,?,?,?)').run(requestId,kind,target,attempt)
      }catch(error){
        if(error?.code==='ERR_SQLITE_ERROR'&&/^UNIQUE constraint failed: spent\./.test(error.message))
          throw Error('Hold print for review')
        throw error
      }
      verify()
    }
  }
}
