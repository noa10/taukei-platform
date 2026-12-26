import {DatabaseSync} from 'node:sqlite'
import {deliver,render} from './receipt-connector.mjs'

// Local single-use dispatch record. Only a confirmed local close permits
// recovery of a stop acknowledgement. No recovery path writes ticket bytes.
export function journal(path) {
  const db=new DatabaseSync(path)
  db.exec(`PRAGMA synchronous=FULL;
    CREATE TABLE IF NOT EXISTS attempts(
      site TEXT, target TEXT, route TEXT NOT NULL, state TEXT NOT NULL,
      attempt TEXT, slip BLOB, PRIMARY KEY(site,target)) STRICT;
    CREATE UNIQUE INDEX IF NOT EXISTS route_owner ON attempts(route)
      WHERE state IN ('claiming','writing','closed')`)
  const read=(site,id)=>db.prepare('SELECT * FROM attempts WHERE site=? AND target=?').get(site,id)
  function advance(site,id,from,to){
    if(db.prepare('UPDATE attempts SET state=? WHERE site=? AND target=? AND state=?')
      .run(to,site,id,from).changes!==1)throw Error('Review required')
  }
  async function stop(call,site,id){
    const row=read(site,id)
    if(row?.state!=='closed')throw Error('Review required')
    await call('stop',{target:id,requestId:row.attempt})
    advance(site,id,'closed','paper-unverified')
  }
  return {read,stop,close:()=>db.close(),async send(call,site,id,route,connect){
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
