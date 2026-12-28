import {statSync,writeFileSync,unlinkSync} from 'node:fs'
import {DatabaseSync} from 'node:sqlite'
import {deliver,stationBytes,verifyStop} from './receipt-connector.mjs'

// Local single-use dispatch record. Only a confirmed local close permits
// recovery of a stop acknowledgement. No recovery path writes ticket bytes.
export function journal(path,{create=false}={}) {
  if(create)writeFileSync(path,'',{flag:'wx',mode:0o600})
  else if(!statSync(path).size)throw Error('Empty journal')
  let db
  try {
    db=new DatabaseSync(path)
    db.exec('PRAGMA busy_timeout=3000; PRAGMA synchronous=FULL')
    const schema=`BEGIN;
    PRAGMA user_version=54;
    CREATE TABLE inspections(site TEXT,target TEXT,operator TEXT,checked INTEGER,PRIMARY KEY(site,target));
    CREATE TABLE IF NOT EXISTS attempts(
      site TEXT, target TEXT, route TEXT NOT NULL, state TEXT NOT NULL,
      attempt TEXT, claimant TEXT, slip BLOB, PRIMARY KEY(site,target)) STRICT;
    CREATE UNIQUE INDEX IF NOT EXISTS route_owner ON attempts(route)
      WHERE state IN ('claiming','writing','closed','paper-unverified');
    COMMIT`
    if(create)db.exec(schema)
    const reference=new DatabaseSync(':memory:')
    const shape=conn=>JSON.stringify(conn.prepare('SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY type,name').all())
    try {
      reference.exec(schema)
      if(shape(db)!==shape(reference))throw Error('Journal needs supervised recovery')
    }finally{reference.close()}
    if(db.prepare('PRAGMA user_version').get().user_version!==54 ||
      db.prepare('PRAGMA quick_check').get().quick_check!=='ok')
      throw Error('Journal needs supervised recovery')
  } catch(error){
    db?.close()
    if(create)unlinkSync(path)
    throw error
  }
  const read=(site,id)=>db.prepare('SELECT * FROM attempts WHERE site=? AND target=?').get(site,id)
  function advance(site,id,from,to){
    if(db.prepare('UPDATE attempts SET state=? WHERE site=? AND target=? AND state=?')
      .run(to,site,id,from).changes!==1)throw Error('Review required')
  }
  async function stop(call,site,id){
    const row=read(site,id)
    if(row?.state!=='closed')throw Error('Review required')
    const proof=await call('stop',{target:id,requestId:row.attempt})
    verifyStop(proof,site,id,row.attempt,row.claimant)
    advance(site,id,'closed','paper-unverified')
    return proof
  }
  function confirmPaper(site,id,operator){
    if(typeof operator!=='string'||!/^[a-z0-9-]{1,48}$/.test(operator))throw Error('Operator required')
    db.exec('BEGIN IMMEDIATE')
    try {
      advance(site,id,'paper-unverified','confirmed')
      db.prepare('INSERT INTO inspections VALUES(?,?,?,?)').run(site,id,operator,Date.now())
      db.exec('COMMIT')
    }catch(error){db.exec('ROLLBACK');throw error}
  }
  return {read,stop,confirmPaper,close:()=>db.close(),async send(call,site,id,route,connect,kind="receipt"){
    if(!["receipt","kitchen"].includes(kind)||typeof route!=="string"||!route.trim())
      throw Error("Invalid station")
    const station=kind==="kitchen"?{kind,route}:undefined
    db.prepare("INSERT INTO attempts(site,target,route,state) VALUES(?,?,?,'claiming')").run(site,id,route)
    return deliver(async(op,data)=>{
      if(op==='stop')return stop(call,site,id)
      const job=await call(op,data)
      db.prepare("UPDATE attempts SET state='writing',attempt=?,claimant=?,slip=? WHERE site=? AND target=?")
        .run(job.attempt,job.claimed_by,stationBytes(job,site,station),site,id)
      return job
    },site,id,async()=>{
      const port=await connect()
      let done=false
      return {async write(bytes){
          const saved=read(site,id)
          if(saved.state!=='writing'||!bytes.equals(saved.slip))throw Error('Review required')
          await port.write(bytes)
          done=true
        },
        async close(){await port.close();if(done)advance(site,id,'writing','closed')}}
    },station)
  }}
}
