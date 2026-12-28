// Provision once per installation, outside both station and API restore sets.
// The UUID must be pinned in independent operator configuration.
import {randomUUID} from 'node:crypto'
import {statSync,writeFileSync} from 'node:fs'
import {DatabaseSync} from 'node:sqlite'

const schema=`CREATE TABLE spent (
  request TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('receipt','kitchen')),
  target TEXT NOT NULL UNIQUE, attempt TEXT NOT NULL UNIQUE,
  PRIMARY KEY(request,kind)
) STRICT`
export function provisionRetention(path){
  writeFileSync(path,'',{flag:'wx',mode:0o600})
  const db=new DatabaseSync(path)
  try{
    const id=randomUUID()
    db.exec('PRAGMA synchronous=FULL; BEGIN; CREATE TABLE identity(id TEXT PRIMARY KEY) STRICT;'+schema)
    db.prepare('INSERT INTO identity VALUES (?)').run(id)
    db.exec('COMMIT')
    return id
  }finally{db.close()}
}

export function retention(path,id){
  const file=statSync(path,{bigint:true})
  if(!file.isFile()||!file.size||typeof id!=='string'||!id)throw Error('Missing retention store')
  const db=new DatabaseSync(path)
  function verify(){
    const current=statSync(path,{bigint:true})
    if(file.dev!==current.dev||file.ino!==current.ino||
      db.prepare('SELECT id FROM identity').get()?.id!==id||
      db.prepare("SELECT sql FROM sqlite_schema WHERE name='spent'").get()?.sql!==schema)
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
      if(db.prepare('INSERT INTO spent VALUES (?,?,?,?)').run(requestId,kind,target,attempt).changes!==1)
        throw Error('Hold print for review')
      verify()
    }
  }
}
