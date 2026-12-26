import {statSync,writeFileSync} from 'node:fs'
import {DatabaseSync} from 'node:sqlite'
import {deliver,render} from './receipt-connector.mjs'

// Local single-use dispatch record. Only a confirmed local close permits
// recovery of a stop acknowledgement. No recovery path writes ticket bytes.
export function journal(path,{create=false}={}) {
  if(create)writeFileSync(path,'',{flag:'wx',mode:0o600})
  else if(!statSync(path).size)throw Error('Empty journal')
  const db=new DatabaseSync(path)
  try {
    db.exec('PRAGMA busy_timeout=3000; PRAGMA synchronous=FULL')
    if(create)db.exec(`BEGIN;
    PRAGMA user_version=53;
    CREATE TABLE inspections(site TEXT,target TEXT,operator TEXT,checked INTEGER,PRIMARY KEY(site,target));
    CREATE TABLE IF NOT EXISTS attempts(
      site TEXT, target TEXT, route TEXT NOT NULL, state TEXT NOT NULL,
      attempt TEXT, slip BLOB, PRIMARY KEY(site,target)) STRICT;
    CREATE UNIQUE INDEX IF NOT EXISTS route_owner ON attempts(route)
      WHERE state IN ('claiming','writing','closed','paper-unverified');
    COMMIT`)
    if(db.prepare('PRAGMA user_version').get().user_version!==53 ||
      db.prepare('PRAGMA quick_check').get().quick_check!=='ok' ||
      !db.prepare("SELECT 1 FROM sqlite_master WHERE type='index' AND name='route_owner' AND sql LIKE '%paper-unverified%'").get())
      throw Error('Journal needs supervised recovery')
  } catch(error){db.close();throw error}
  const read=(site,id)=>db.prepare('SELECT * FROM attempts WHERE site=? AND target=?').get(site,id)
  function advance(site,id,from,to){
    if(db.prepare('UPDATE attempts SET state=? WHERE site=? AND target=? AND state=?')
      .run(to,site,id,from).changes!==1)throw Error('Review required')
  }
  async function stop(call,site,id){
    const row=read(site,id)
    if(row?.state!=='closed')throw Error('Review required')
    const proof=await call('stop',{target:id,requestId:row.attempt})
    if(proof?.site!==site||proof.id!==id||!Number.isFinite(Date.parse(proof.stopped_at)))
      throw Error('Stop acknowledgement missing')
    advance(site,id,'closed','paper-unverified')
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
  return {read,stop,confirmPaper,close:()=>db.close(),async send(call,site,id,route,connect){
    db.prepare("INSERT INTO attempts(site,target,route,state) VALUES(?,?,?,'claiming')").run(site,id,route)
    return deliver(async(op,data)=>{
      if(op==='stop')return stop(call,site,id)
      const job=await call(op,data)
      db.prepare("UPDATE attempts SET state='writing',attempt=?,slip=? WHERE site=? AND target=?")
        .run(job.attempt,render(job,site),site,id)
      return job
    },site,id,async()=>{
      const port=await connect()
      let done=false
      return {async write(bytes){await port.write(bytes);done=true},
        async close(){await port.close();if(done)advance(site,id,'writing','closed')}}
    })
  }}
}
