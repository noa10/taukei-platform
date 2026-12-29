import {statSync,writeFileSync,unlinkSync} from 'node:fs'
import {randomUUID} from 'node:crypto'
import {DatabaseSync} from 'node:sqlite'
import {deliver,stationBytes,verifyStop} from './receipt-connector.mjs'

// Local single-use dispatch record. Only a confirmed local close permits
// recovery of a stop acknowledgement. No recovery path writes ticket bytes.
export function journal(path,{create=false,witness,anchor}={}) {
  if(anchor!==undefined && (!anchor || !witness))throw Error('Anchor requires mirrored journals')
  if(create)writeFileSync(path,'',{flag:'wx',mode:0o600})
  else if(!statSync(path).size)throw Error('Empty journal')
  let db,createdWitness=false,head,createdHead=false,external
  const token=()=>db.prepare('SELECT id FROM main.identity').get()?.id
  function verifyHead(){
    const file=statSync(anchor,{bigint:true})
    if(file.dev!==external.dev || file.ino!==external.ino)throw Error('Anchor replaced')
    const current=token()
    if(!current || head.prepare('SELECT token FROM checkpoint WHERE singleton=1').get()?.token!==current)
      throw Error('Stale printer history: supervised recovery required')
    return current
  }
  // Separate SQLite file, rollback journals only. Both copies participate in
  // one SQLite super-journal commit. Restore neither from a producer backup.
  function checkCopies(){
    if(!witness)return
    for(const table of ['attempts','inspections','reviews','identity']){
      for(const [a,b] of [['main','guard'],['guard','main']]){
        if(db.prepare(`SELECT * FROM ${a}.${table} EXCEPT SELECT * FROM ${b}.${table} LIMIT 1`).get())
          throw Error('Journal mismatch: supervised recovery required')
      }
    }
  }
  function change(fn){
    db.exec('BEGIN IMMEDIATE')
    try{
      checkCopies()
      const previous=head && verifyHead()
      const before=head && db.prepare('SELECT total_changes() AS n').get().n
      const result=fn()
      if(head && db.prepare('SELECT total_changes() AS n').get().n!==before){
        const next=randomUUID()
        write('UPDATE @identity SET id=? WHERE id=?',next,previous)
        checkCopies()
        // Commit the independent compare-and-swap first. Death before the
        // mirrored commit must leave a mismatch, never a reusable generation.
        if(head.prepare('UPDATE checkpoint SET token=? WHERE singleton=1 AND token=?')
          .run(next,previous).changes!==1)throw Error('Stale printer history')
      }
      checkCopies()
      db.exec('COMMIT')
      return result
    }catch(e){
      try{db.exec('ROLLBACK')}
      catch(rollback){
        if(/^cannot rollback - no transaction is active$/.test(rollback?.message??''))throw e
        throw new AggregateError([e,rollback],'Journal transaction and rollback failed')
      }
      throw e
    }
  }
  // An anchored writer advances the separate checkpoint before committing
  // the copies. Serialize anchored readers across that interval.
  function observe(fn){
    if(!witness)return fn()
    db.exec(head?'BEGIN IMMEDIATE':'BEGIN DEFERRED')
    try{
      checkCopies()
      if(head)verifyHead()
      const result=fn()
      checkCopies()
      if(head)verifyHead()
      db.exec('COMMIT')
      return result
    }catch(e){
      try{db.exec('ROLLBACK')}
      catch(rollback){
        if(/^cannot rollback - no transaction is active$/.test(rollback?.message??''))throw e
        throw new AggregateError([e,rollback],'Journal read and rollback failed')
      }
      throw e
    }
  }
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
    const protectedSchema=schema.replace('user_version=54','user_version=64').replace('COMMIT',`
      CREATE TABLE identity(id TEXT NOT NULL PRIMARY KEY) STRICT;
      CREATE TABLE reviews(site TEXT,target TEXT,operator TEXT NOT NULL,observed TEXT NOT NULL,
        checked INTEGER NOT NULL,PRIMARY KEY(site,target)) STRICT;
      COMMIT`)
    const expected=anchor?protectedSchema.replace('user_version=64','user_version=65'):witness?protectedSchema:schema
    const version=anchor?65:witness?64:54
    if(create)db.exec(expected)
    const reference=new DatabaseSync(':memory:')
    const shape=conn=>JSON.stringify(conn.prepare('SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY type,name').all())
    try {
      reference.exec(expected)
      if(shape(db)!==shape(reference))throw Error('Journal needs supervised recovery')
    }finally{reference.close()}
    if(db.prepare('PRAGMA user_version').get().user_version!==version ||
      db.prepare('PRAGMA quick_check').get().quick_check!=='ok')
      throw Error('Journal needs supervised recovery')
    if(witness){
      if(create){
        writeFileSync(witness,'',{flag:'wx',mode:0o600})
        createdWitness=true
        const guard=new DatabaseSync(witness)
        try{guard.exec(expected)}finally{guard.close()}
      }else if(!statSync(witness).size)throw Error('Empty witness')
      const primary=statSync(path,{bigint:true}),secondary=statSync(witness,{bigint:true})
      if(primary.dev===secondary.dev && primary.ino===secondary.ino)throw Error('Witness must be separate')
      db.prepare('ATTACH DATABASE ? AS guard').run(witness)
      db.exec('PRAGMA guard.synchronous=FULL')
      for(const name of ['main','guard']){
        if(db.prepare(`PRAGMA ${name}.journal_mode`).get().journal_mode!=='delete' ||
           db.prepare(`PRAGMA ${name}.quick_check`).get().quick_check!=='ok')
          throw Error('Unsafe journal mode or integrity')
      }
      if(db.prepare('PRAGMA guard.user_version').get().user_version!==version ||
        JSON.stringify(db.prepare('SELECT type,name,tbl_name,sql FROM guard.sqlite_schema ORDER BY type,name').all())!==shape(db))
        throw Error('Witness needs supervised recovery')
      if(create)change(()=>db.exec('INSERT INTO main.identity VALUES(hex(randomblob(32))); INSERT INTO guard.identity SELECT * FROM main.identity'))
      if(anchor){
        if(create){
          writeFileSync(anchor,'',{flag:'wx',mode:0o600})
          createdHead=true
        }else if(!statSync(anchor).size)throw Error('Empty anchor')
        external=statSync(anchor,{bigint:true})
        if([primary,secondary].some(f=>f.dev===external.dev && f.ino===external.ino))
          throw Error('Anchor must be separate')
        head=new DatabaseSync(anchor)
        head.exec('PRAGMA synchronous=FULL; PRAGMA busy_timeout=3000')
        const definition='CREATE TABLE checkpoint(singleton INTEGER PRIMARY KEY CHECK(singleton=1), token TEXT NOT NULL) STRICT'
        if(create){
          head.exec(definition)
          head.prepare('INSERT INTO checkpoint VALUES(1,?)').run(token())
        }
        const objects=head.prepare('SELECT sql FROM sqlite_schema').all()
        if(objects.length!==1 || objects[0].sql!==definition ||
           head.prepare('PRAGMA quick_check').get().quick_check!=='ok' ||
           head.prepare('PRAGMA journal_mode').get().journal_mode!=='delete')
          throw Error('Invalid anchor')
      }
      change(()=>{
        if(db.prepare('SELECT count(*) n FROM main.identity').get().n!==1)throw Error('Missing identity')
      })
    }
  } catch(error){
    head?.close()
    db?.close()
    if(createdHead)unlinkSync(anchor)
    if(createdWitness)unlinkSync(witness)
    if(create)unlinkSync(path)
    throw error
  }
  const read=(site,id)=>db.prepare('SELECT * FROM attempts WHERE site=? AND target=?').get(site,id)
  function write(sql,...args){
    for(const schema of witness?['main','guard']:['main']){
      if(db.prepare(sql.replace('@',schema+'.')).run(...args).changes!==1)throw Error('Review required')
    }
  }
  function advance(site,id,from,to){
    write('UPDATE @attempts SET state=? WHERE site=? AND target=? AND state=?',to,site,id,from)
  }
  async function stop(call,site,id){
    const row=observe(()=>read(site,id))
    if(row?.state!=='closed')throw Error('Review required')
    const proof=await call('stop',{target:id,requestId:row.attempt})
    verifyStop(proof,site,id,row.attempt,row.claimant)
    change(()=>advance(site,id,'closed','paper-unverified'))
    return proof
  }
  const validOperator=operator=>typeof operator==='string'&&/^[a-z0-9-]{1,48}$/.test(operator)
  function confirmPaper(site,id,operator){
    if(!validOperator(operator))throw Error('Operator required')
    change(()=>{
      if(witness && db.prepare('SELECT 1 FROM reviews WHERE site=? AND target=?').get(site,id))
        throw Error('Disputed paper')
      advance(site,id,'paper-unverified','confirmed')
      write('INSERT INTO @inspections VALUES(?,?,?,?)',site,id,operator,Date.now())
    })
  }
  // An adverse observation is terminal for automatic dispatch. Preserve
  // the original state and route lock even if a late stop arrives.
  function dispute(site,id,operator,observed){
    if(!witness || !validOperator(operator) ||
       !['missing','partial','duplicate','uncertain'].includes(observed))throw Error('Invalid review')
    change(()=>{
      if(!['closed','paper-unverified','writing','claiming'].includes(read(site,id)?.state))
        throw Error('Review required')
      if(db.prepare('SELECT 1 FROM reviews WHERE site=? AND target=?').get(site,id))
        throw Error('Disputed paper')
      write('INSERT INTO @reviews VALUES(?,?,?,?,?)',site,id,operator,observed,Date.now())
    })
  }
  function review(site,id){
    return observe(()=>witness?db.prepare('SELECT * FROM reviews WHERE site=? AND target=?').get(site,id):undefined)
  }
  return {read:(site,id)=>observe(()=>read(site,id)),dispute,review,stop,confirmPaper,
    close(){head?.close();db.close()},async send(call,site,id,route,connect,kind="receipt"){
    if(!["receipt","kitchen"].includes(kind)||typeof route!=="string"||!route.trim())
      throw Error("Invalid station")
    const station=kind==="kitchen"?{kind,route}:undefined
    change(()=>write("INSERT INTO @attempts(site,target,route,state) VALUES(?,?,?,'claiming')",site,id,route))
    return deliver(async(op,data)=>{
      if(op==='stop')return stop(call,site,id)
      const job=await call(op,data)
      if(witness && (job.id!==id || (job.route!==undefined && job.route!==route) ||
          (job.kind??'receipt')!==kind))throw Error('Dispatch mismatch')
      change(()=>{
        if(witness && db.prepare('SELECT 1 FROM reviews WHERE site=? AND target=?').get(site,id))throw Error('Disputed paper')
        write("UPDATE @attempts SET state='writing',attempt=?,claimant=?,slip=? WHERE site=? AND target=? AND state='claiming'",
          job.attempt,job.claimed_by,stationBytes(job,site,station),site,id)
      })
      return job
    },site,id,async()=>{
      const port=await connect()
      let done=false
      return {async write(bytes){
          const verify=()=>{
            const saved=observe(()=>{
              if(witness && db.prepare('SELECT 1 FROM reviews WHERE site=? AND target=?').get(site,id))throw Error('Disputed paper')
              return read(site,id)
            })
            if(saved?.state!=='writing'||!bytes.equals(saved.slip))throw Error('Review required')
          }
          verify()
          await port.write(bytes,verify)
          done=true
        },
        async close(){await port.close();if(done)change(()=>advance(site,id,'writing','closed'))}}
    },station)
  }}
}
