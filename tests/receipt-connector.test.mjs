import test from 'node:test'
import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import childProcess from 'node:child_process'
import {syncBuiltinESMExports} from 'node:module'
import {connectedMacPort} from '../scripts/mac-printer.mjs'
import {deliver,render,testPrinter} from '../scripts/receipt-connector.mjs'

const id=randomUUID()
test('macOS connected transport checks the exact destination before one write',{skip:process.platform!=='darwin'},async context=>{
  const spawn=childProcess.spawn
  let banner='Connection refused'
  const sent=[]
  context.mock.method(childProcess,'spawn',(command,args,options)=>{
    assert.equal(command,'/usr/bin/nc')
    assert.deepEqual(args,['-nv','-w','3','192.168.0.99','9100'])
    const child=spawn(process.execPath,['-e','console.error(process.argv[1]);process.stdin.pipe(process.stdout)',banner],
      {...options,stdio:'pipe'})
    child.stdout.on('data',chunk=>sent.push(chunk))
    return child
  })
  syncBuiltinESMExports()
  try{
    const dir=mkdtempSync(tmpdir()+'/mac-printer-')
    context.after(()=>rmSync(dir,{recursive:true}))
    const open=create=>lanStation(dir+'/station.db','a','192.168.0.99',{create,transport:'mac-connected'})
    const station=open(true)
    try{
      await assert.rejects(station.send(async op=>{
        assert.equal(op,'claim')
        return job
      },id),/unverified/)
    }finally{station.close()}
    banner='Connection to 192.168.0.99 port 9100 [tcp/*] succeeded!'
    const reopened=open(false)
    try{
      const unexpected=()=>assert.fail('unexpected dispatch')
      assert.equal(await reopened.recover(unexpected,id),'writing')
      await assert.rejects(reopened.send(unexpected,id),/UNIQUE/)
      await assert.rejects(reopened.send(unexpected,randomUUID(),'kitchen'),/UNIQUE/)
    }finally{reopened.close()}
    const unused=await connectedMacPort('192.168.0.99')
    const record={attempt:job.attempt,target:id,kind:'receipt'}
    const denied=fencedPort(unused,async()=>{throw Error('denied')},record)
    await assert.rejects(denied.write(render(job,'a')),/denied/)
    await unused.close()
    assert.equal(sent.length,0)
    const port=await connectedMacPort('192.168.0.99')
    const bytes=render(job,'a')
    await port.write(bytes)
    await assert.rejects(port.write(bytes),/unavailable/)
    await port.close()
    assert.deepEqual(Buffer.concat(sent),bytes)
  }finally{
    context.mock.restoreAll()
    syncBuiltinESMExports()
  }
})
const job={claimed_by:'manager',site:'a',id,attempt:randomUUID(),document:{channel:'counter',amountSen:1500,receipt:id}}
test('short test slip ends in a matching reference and feed with fixed cutter trailer',()=>{
  const bytes=render(job,'a')
  assert.equal(bytes.subarray(0,2).toString('hex'),'1b40')
  assert.equal(bytes.subarray(-7).toString('hex'),'1b64031d564200')
  const slip=bytes.subarray(2,-7).toString()
  assert.ok(slip.endsWith('END '+id.slice(-12)+'\n'))
  assert.ok(slip.split('\n').every(line=>/^[ -~]{0,24}$/.test(line)))
  assert.throws(()=>render(job,'b'))
  assert.throws(()=>render({...job,document:{...job.document,channel:'web\x1b'}},'a'))
  assert.throws(()=>testPrinter('localhost'))
})
for(const failure of ['claim','connect','write','close','stop','none']){
  test('single attempt, failure at '+failure,async()=>{
    const events=[]
    function step(value){
      events.push(value)
      if(failure===value)throw Error(value)
    }
    const run=deliver(async(action,data)=>{
      if(action==='stop')assert.equal(data.requestId,job.attempt)
      step(action)
      return action==='stop'?{...job,stopped_at:new Date().toISOString()}:job
    },'a',id,async()=>{
      step('connect')
      return {write(){step('write')},close(){step('close')}}
    })
    if(failure==='none')assert.equal((await run).state,'paper-unverified')
    else await assert.rejects(run,{message:failure})
    const all=['claim','connect','write','close','stop']
    assert.deepEqual(events,all.slice(0,failure==='none'?5:failure==='write'?4:all.indexOf(failure)+1))
  })
}

import {journal} from '../scripts/receipt-journal.mjs'
import {mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
for(const failure of ['write','stop']){
  test('reopen journal after '+failure+' without another write',async t=>{
    const dir=mkdtempSync(tmpdir()+'/slip-')
    t.after(()=>rmSync(dir,{recursive:true}))
    assert.throws(()=>journal(dir+'/test.db'),/ENOENT/)
    let db=journal(dir+'/test.db',{create:true})
    let writes=0
    const send=()=>db.send(async op=>{
      if(op==='stop')throw Error('lost acknowledgement')
      return job
    },'a',id,'fixture',async()=>({
      write(){writes++;if(failure==='write')throw Error('partial')},close(){}
    }))
    await assert.rejects(send(),/partial|lost acknowledgement/)
    db.close()
    db=journal(dir+'/test.db')
    await assert.rejects(send(),/UNIQUE/)
    await assert.rejects(db.send(()=>assert.fail('second claim'),'a',randomUUID(),'fixture',()=>{}),/UNIQUE/)
    const resume=()=>db.stop(async(op,data)=>{
      assert.equal(op,'stop')
      assert.equal(data.requestId,job.attempt)
      return {...job,stopped_at:new Date().toISOString()}
    },'a',id)
    if(failure==='write')await assert.rejects(resume(),/Review required/)
    else {
      await assert.rejects(db.stop(async()=>null,'a',id),/acknowledgement/)
      await assert.rejects(db.stop(async()=>({...job,claimed_by:'other',stopped_at:new Date().toISOString()}),'a',id),/acknowledgement/)
      assert.equal(db.read('a',id).state,'closed')
      await resume()
    }
    assert.equal(db.read('a',id).state,failure==='write'?'writing':'paper-unverified')
    await assert.rejects(db.send(()=>assert.fail(),'a',randomUUID(),'fixture',()=>{}),/UNIQUE/)
    if(failure==='stop'){
      db.confirmPaper('a',id,'operator')
      assert.equal(db.read('a',id).state,'confirmed')
    }else assert.throws(()=>db.confirmPaper('a',id,'operator'))
    assert.equal(writes,1)
    db.close()
  })
}

test('status bytes before half-close are drained',async t=>{
  const {createServer}=await import('node:net')
  const {once}=await import('node:events')
  const {loopback}=await import('../scripts/receipt-connector.mjs')
  const server=createServer({allowHalfOpen:true},s=>{
    s.resume()
    s.on('end',()=>s.end(Buffer.from([1])))
  })
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>server.close())
  const port=await loopback(server.address().port)
  try{await port.write(render(job,'a'))}finally{await port.close()}
})

test('altered route ownership and missing inspections block reopen',async t=>{
  const {DatabaseSync}=await import('node:sqlite')
  const dir=mkdtempSync(tmpdir()+'/shape-')
  t.after(()=>rmSync(dir,{recursive:true}))
  for(const change of ["DROP INDEX route_owner; CREATE UNIQUE INDEX route_owner ON attempts(target) WHERE state IN ('claiming','writing','closed','paper-unverified')","DROP TABLE inspections"]){
    const file=dir+'/'+randomUUID()
    journal(file,{create:true}).close()
    const db=new DatabaseSync(file)
    try{db.exec(change)}finally{db.close()}
    assert.throws(()=>journal(file),/supervised/)
  }
})

test('stop needs the claimed attempt and timestamp',async()=>{
  for(const proof of [{...job,stopped_at:null},{...job,attempt:randomUUID(),stopped_at:new Date().toISOString()}]){
    await assert.rejects(deliver(async op=>op==='claim'?job:proof,'a',id,
      async()=>({write(){},close(){}})),/acknowledgement/)
  }
})

test('reset between connection and write rejects without process exit',async t=>{
  const {createServer}=await import('node:net')
  const {once}=await import('node:events')
  const {loopback}=await import('../scripts/receipt-connector.mjs')
  const server=createServer()
  const accepted=once(server,'connection')
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  t.after(()=>server.close())
  const port=await loopback(server.address().port)
  const [peer]=await accepted
  peer.resetAndDestroy()
  await new Promise(resolve=>setTimeout(resolve,100))
  await assert.rejects(port.write(render(job,'a')))
  await port.close().catch(()=>{})
})

test('a cleanly closed populated v53 journal in default mode stays fenced and byte-identical',async t=>{
  const {DatabaseSync}=await import('node:sqlite')
  const {readFileSync}=await import('node:fs')
  const dir=mkdtempSync(tmpdir()+'/legacy-')
  t.after(()=>rmSync(dir,{recursive:true}))
  const file=dir+'/dispatch.sqlite'
  const legacy=new DatabaseSync(file)
  try{
    legacy.exec(`PRAGMA user_version=53;
      CREATE TABLE inspections(site TEXT,target TEXT,operator TEXT,checked INTEGER,PRIMARY KEY(site,target));
      CREATE TABLE attempts(site TEXT,target TEXT,route TEXT NOT NULL,state TEXT NOT NULL,
        attempt TEXT,slip BLOB,PRIMARY KEY(site,target)) STRICT;
      CREATE UNIQUE INDEX route_owner ON attempts(route)
        WHERE state IN ('claiming','writing','closed','paper-unverified');`)
    legacy.prepare("INSERT INTO attempts VALUES('a',?,'counter','closed',?,?)")
      .run(id,job.attempt,render(job,'a'))
  }finally{legacy.close()}
  const before=readFileSync(file)
  assert.throws(()=>journal(file),/supervised/)
  assert.throws(()=>journal(file,{create:true}),{code:'EEXIST'})
  assert.deepEqual(readFileSync(file),before)
})

for(const fault of ['write','stop','reroute','wrong-order']){
  test('kitchen journal holds '+fault+' across reopen',async t=>{
    const dir=mkdtempSync(tmpdir()+'/ticket-')
    t.after(()=>rmSync(dir,{recursive:true}))
    const path=dir+'/jobs.db'
    let db=journal(path,{create:true})
    const kitchen={...job,kind:'kitchen',route:fault==='reroute'?'other':'line1',
      document:{schemaVersion:1,type:'order.updated',stage:'queued',revision:1,
        orderId:fault==='wrong-order'?randomUUID():id,orderNumber:'45',
        items:[{name:'Rice',quantity:2,modifiers:['Egg']}]}}
    let writes=0
    const send=()=>db.send(async op=>{
      if(op==='stop')throw Error('lost acknowledgement')
      return kitchen
    },'a',id,'line1',async()=>({
      write(bytes){
        writes++
        assert.deepEqual(Buffer.from(db.read('a',id).slip),bytes)
        assert.match(bytes.toString(),/2 x Rice\n  \+ Egg/)
        if(fault==='write')throw Error('partial')
      },close(){}
    }),'kitchen')
    await assert.rejects(send())
    db.close()
    db=journal(path)
    await assert.rejects(send(),/UNIQUE/)
    await assert.rejects(db.send(()=>assert.fail(),'a',randomUUID(),'line1',()=>{},'kitchen'),/UNIQUE/)
    if(fault==='stop'){
      await db.stop(async()=>({...kitchen,stopped_at:new Date().toISOString()}),'a',id)
      db.confirmPaper('a',id,'witness')
      assert.equal(db.read('a',id).state,'confirmed')
    }else{
      assert.equal(db.read('a',id).state,fault==='write'?'writing':'claiming')
      assert.throws(()=>db.confirmPaper('a',id,'witness'))
    }
    assert.equal(writes,['write','stop'].includes(fault)?1:0)
    db.close()
  })
}

import {lanStation} from '../scripts/lan-station.mjs'
test('LAN restart recovers a stop only on the original printer and never redials',async t=>{
  const dir=mkdtempSync(tmpdir()+'/printer-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/print.db'
  const ip='192.168.0.99'
  const db=journal(file,{create:true})
  await assert.rejects(db.send(async op=>{
    if(op==='claim')return job
    throw Error('lost stop')
  },'a',id,ip+':9100',async()=>({write(){},close(){}})),/lost stop/)
  db.close()
  for(const bad of ['localhost','192.168.0.0','192.168.1.255','192.168.255.9','192.168.01.9','192.168.1.2;echo']){
    assert.throws(()=>lanStation(file,'a',bad))
  }
  const wrong=lanStation(file,'a','192.168.0.98')
  assert.throws(()=>wrong.status(id),/mismatch/)
  wrong.close()
  const port=lanStation(file,'a',ip)
  const events=[]
  const call=async op=>{events.push(op);return {...job,stopped_at:new Date().toISOString()}}
  const {recover,status,confirm}=port
  assert.equal(await recover(call,id),'paper-unverified')
  assert.equal(await recover(call,id),'paper-unverified')
  await assert.rejects(port.send(call,id),/UNIQUE/)
  confirm(id,'operator')
  assert.equal(status(id),'confirmed')
  assert.deepEqual(events,['stop'])
  port.close()
})

import {copyFileSync} from 'node:fs'
for(const side of ['primary','witness']){
  test('restoring only '+side+' blocks dispatch before claim',async t=>{
    const dir=mkdtempSync(tmpdir()+'/paired-')
    t.after(()=>rmSync(dir,{recursive:true,force:true}))
    const file=dir+'/primary',witness=dir+'/witness'
    const db=journal(file,{create:true,witness})
    copyFileSync(dir+'/'+side,dir+'/old')
    await db.send(async op=>op==='claim'?job:{...job,stopped_at:new Date().toISOString()},
      'a',id,'printer',()=>({write(){},close(){}}))
    db.confirmPaper('a',id,'operator')
    db.close()
    assert.throws(()=>journal(file),/supervised/)
    copyFileSync(dir+'/old',dir+'/'+side)
    assert.throws(()=>journal(file,{witness}),/mismatch/)
  })
}
test('disputed slip retains printer lock after late stop and restart',async t=>{
  const dir=mkdtempSync(tmpdir()+'/dispute-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/main',witness=dir+'/copy',ip='192.168.0.99'
  const db=journal(file,{create:true,witness})
  await assert.rejects(db.send(async op=>{
    if(op==='claim')return job
    throw Error('lost')
  },'a',id,ip+':9100',()=>({write(){},close(){}})),/lost/)
  db.close()
  let port=lanStation(file,'a',ip,{witness})
  assert.throws(()=>port.dispute(id,'operator','ok'))
  port.dispute(id,'operator','partial')
  assert.throws(()=>port.dispute(id,'another','uncertain'),/Disputed paper/)
  port.close()
  port=lanStation(file,'a',ip,{witness})
  assert.equal(port.review(id).observed,'partial')
  assert.equal(await port.recover(async()=>({...job,stopped_at:new Date().toISOString()}),id),'paper-unverified')
  assert.throws(()=>port.confirm(id,'operator'),/Disputed/)
  await assert.rejects(port.send(()=>assert.fail(),randomUUID()),/UNIQUE/)
  port.close()
})

import {spawnSync} from 'node:child_process'
import {existsSync,readFileSync as readEvidence} from 'node:fs'
function assertForcedTermination(result,marker,platform=process.platform){
  assert.equal(result.error,undefined,'The child could not be started or timed out')
  assert.equal(marker,'SIGKILL','The child must reach the forced-kill path')
  assert.equal(result.stderr.toString(),'','An ordinary thrown error must not look like a forced kill')
  if(platform==='win32'){
    assert.equal(result.status,1,'Windows reports the forced-termination status')
    assert.equal(result.signal,null,'Windows does not report a POSIX signal')
  }else{
    assert.equal(result.status,null,'The signal must terminate the child')
    assert.equal(result.signal,'SIGKILL','The child must be forcibly terminated')
  }
}
function isWindowsOpenFileRefusal(error,platform=process.platform){
  return platform==='win32'&&['EPERM','EBUSY','EACCES'].includes(error?.code)
}
test('forced termination requires its platform result, marker and no uncaught error',()=>{
  const posix={status:null,signal:'SIGKILL',error:undefined,stderr:Buffer.from('')}
  const windows={status:1,signal:null,error:undefined,stderr:Buffer.from('')}
  assert.doesNotThrow(()=>assertForcedTermination(posix,'SIGKILL','darwin'))
  assert.doesNotThrow(()=>assertForcedTermination(windows,'SIGKILL','win32'))
  assert.throws(()=>assertForcedTermination({...windows,stderr:Buffer.from('Error: uncaught')},'SIGKILL','win32'))
  assert.throws(()=>assertForcedTermination({...windows,status:0},'SIGKILL','win32'))
  assert.throws(()=>assertForcedTermination({...windows,status:1},'','win32'))
  assert.throws(()=>assertForcedTermination({...posix,status:1,signal:null},'SIGKILL','darwin'))
  for(const code of ['EPERM','EBUSY','EACCES'])
    assert.equal(isWindowsOpenFileRefusal(Object.assign(Error('locked'),{code}),'win32'),true)
  assert.equal(isWindowsOpenFileRefusal(Object.assign(Error('missing'),{code:'ENOENT'}),'win32'),false)
  assert.equal(isWindowsOpenFileRefusal(Object.assign(Error('locked'),{code:'EPERM'}),'darwin'),false)
})
for(const phase of ['mid-write','during close']){
  test('process death '+phase+' retains the attempt and fences the next ticket',
    t=>verifyInterruptedPrint(t,phase))
}
async function verifyInterruptedPrint(t,phase){
  const dir=mkdtempSync(tmpdir()+'/killed-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/primary',witness=dir+'/witness'
  const result=spawnSync(process.execPath,['--input-type=module','-e',`
    import {journal} from '${new URL('../scripts/receipt-journal.mjs',import.meta.url)}'
    import {appendFileSync,writeFileSync} from 'node:fs'
    const db=journal('primary',{create:true,witness:'witness'})
    function terminate(){
      writeFileSync('forced-termination','SIGKILL')
      process.kill(process.pid,'SIGKILL')
    }
    await db.send(()=>${JSON.stringify([job])}[0],'a','${id}','printer',()=>({
      write(bytes){
        if('${phase}'==='mid-write'){
          appendFileSync('output',bytes.subarray(0,8))
          terminate()
          return
        }
        appendFileSync('output',bytes)
      },close:terminate
    }))
  `],{cwd:dir,timeout:5000})
  assertForcedTermination(result,readEvidence(dir+'/forced-termination','utf8'))
  const db=journal(file,{witness})
  assert.equal(db.read('a',id).state,'writing')
  assert.equal(db.read('a',id).attempt,job.attempt)
  await assert.rejects(db.stop(()=>assert.fail(),'a',id),/Review/)
  for(const target of [id,randomUUID()])
    await assert.rejects(db.send(()=>assert.fail(),'a',target,'printer',()=>assert.fail()),/UNIQUE/)
  const slip=render(job,'a')
  assert.deepEqual(readEvidence(dir+'/output'),phase==='mid-write'?slip.subarray(0,8):slip)
  db.close()
}

test('retained anchor refuses simultaneous rollback of both printer files',async t=>{
  const dir=mkdtempSync(tmpdir()+'/restore-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/main',witness=dir+'/mirror',anchor=dir+'/anchor'
  const open=()=>journal(file,{witness,anchor})
  journal(file,{create:true,witness,anchor}).close()
  assert.throws(()=>journal(file,{witness}),/supervised/)
  for(const path of [file,witness,anchor])copyFileSync(path,path+'.old')
  const db=open()
  let writes=0
  await db.send(async op=>op==='claim'?job:{...job,stopped_at:new Date().toISOString()},
    'a',id,'printer',()=>({write(){writes++},close(){}}))
  db.close()
  const restored=open()
  restored.confirmPaper('a',id,'operator')
  restored.close()
  const check=open()
  assert.equal(check.read('a',id).state,'confirmed')
  check.close()
  assert.throws(()=>journal(file,{witness,anchor:anchor+'.old'}),/Stale/)
  assert.throws(()=>journal(file,{witness,anchor:dir+'/missing'}),/ENOENT/)
  assert.throws(()=>journal(file,{witness,anchor:file}),/separate/)
  for(const path of [file,witness])copyFileSync(path+'.old',path)
  assert.throws(open,/Stale/)
  assert.equal(writes,1)
})

test('a cloned sender cannot claim the same generation after reservation',async t=>{
  const dir=mkdtempSync(tmpdir()+'/clone-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/main',witness=dir+'/mirror',anchor=dir+'/anchor'
  const original=journal(file,{create:true,witness,anchor})
  for(const path of [file,witness])copyFileSync(path,path+'.clone')
  const clone=journal(file+'.clone',{witness:witness+'.clone',anchor})
  await assert.rejects(original.send(async()=>{
    await assert.rejects(clone.send(()=>assert.fail(),'a',id,'printer',()=>assert.fail()),/Stale/)
    throw Error('claim response lost')
  },'a',id,'printer',()=>assert.fail()),/claim response lost/)
  clone.close()
  original.close()
  const held=journal(file,{witness,anchor})
  assert.equal(held.read('a',id).state,'claiming')
  held.dispute('a',id,'operator','uncertain')
  held.close()
  const reopened=journal(file,{witness,anchor})
  assert.equal(reopened.review('a',id).observed,'uncertain')
  reopened.close()
})

test('removing the open anchor prevents a claim',async t=>{
  const dir=mkdtempSync(tmpdir()+'/removed-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const witness=dir+'/mirror',anchor=dir+'/anchor'
  const db=journal(dir+'/main',{create:true,witness,anchor})
  try{
    let refused
    try{rmSync(anchor)}catch(error){refused=error}
    if(refused){
      assert.equal(isWindowsOpenFileRefusal(refused),true,`Unexpected anchor removal failure: ${refused.code}`)
      assert.equal(existsSync(anchor),true,'The open anchor must remain present when removal is refused')
    }else{
      assert.equal(existsSync(anchor),false)
      await assert.rejects(db.send(()=>assert.fail(),'a',id,'printer',()=>assert.fail()),{code:'ENOENT'})
    }
  }finally{db.close()}
})

import {fencedPort} from '../scripts/practice-dispatch.mjs'
test('lost or mismatched consume replies hold the transport without retry',async()=>{
  const record={attempt:randomUUID(),target:id,kind:'receipt'}
  for(const decide of [()=>{throw Error('lost')},()=>({...record,target:randomUUID()})]){
    let calls=0,writes=0
    const port=fencedPort({write(){writes++}},()=>{calls++;return decide()},record)
    await assert.rejects(port.write(Buffer.from('test')))
    await assert.rejects(port.write(Buffer.from('test')))
    assert.equal(calls,1)
    assert.equal(writes,0)
  }
})

import {provisionRetention,retention} from '../scripts/practice-retention.mjs'
test('retained reservations survive reopen, changed attempts and competing handles',async t=>{
  const fs=await import('node:fs')
  const folder=fs.mkdtempSync((await import('node:os')).tmpdir()+'/retained-')
  t.after(()=>fs.rmSync(folder,{recursive:true,force:true}))
  const path=folder+'/spent'
  const key=provisionRetention(path)
  assert.throws(()=>provisionRetention(path))
  assert.throws(()=>retention(path,randomUUID()))
  const a=retention(path,key),b=retention(path,key)
  const entry={kind:'receipt',requestId:randomUUID(),target:id,attempt:randomUUID()}
  a.reserve(entry)
  a.close()
  assert.throws(()=>b.reserve({...entry,attempt:randomUUID(),target:randomUUID()}),/Hold print for review/)
  assert.throws(()=>b.reserve({...entry,attempt:randomUUID(),requestId:randomUUID()}),/Hold print for review/)
  b.close()
  const c=retention(path,key)
  let closed=false,renameRefused=false
  try{
    assert.throws(()=>c.reserve(entry),/Hold print for review/)
    try{fs.renameSync(path,path+'.old')}catch(error){
      assert.equal(isWindowsOpenFileRefusal(error),true,`Unexpected open-store rename failure: ${error.code}`)
      renameRefused=true
    }
    if(!renameRefused){
      assert.throws(()=>retention(path,key))
      provisionRetention(path)
      assert.throws(()=>c.reserve(entry),/Wrong retention/)
      c.close()
      closed=true
    }
  }finally{
    if(!closed)c.close()
  }
  if(renameRefused){
    // Windows protects the open store by refusing the rename. Once closed,
    // the renamed file is absent under the pinned path and cannot be reopened.
    fs.renameSync(path,path+'.old')
    assert.throws(()=>retention(path,key))
    provisionRetention(path)
  }
})

test('abrupt loss after retention commit holds the same slip with fresh IDs',t=>{
  const dir=mkdtempSync(tmpdir()+'/reservation-')
  t.after(()=>rmSync(dir,{recursive:true,force:true}))
  const file=dir+'/spent',key=provisionRetention(file)
  const entry={kind:'receipt',requestId:randomUUID(),target:id,attempt:randomUUID()}
  const result=spawnSync(process.execPath,['--input-type=module','-e',`
    import {writeFileSync} from 'node:fs'
    import {retention} from '${new URL('../scripts/practice-retention.mjs',import.meta.url)}'
    const store=retention('spent','${key}')
    store.reserve(${JSON.stringify(entry)})
    writeFileSync('forced-termination','SIGKILL')
    process.kill(process.pid,'SIGKILL')
  `],{cwd:dir,timeout:5000})
  assertForcedTermination(result,readEvidence(dir+'/forced-termination','utf8'))
  const store=retention(file,key)
  try{
    const fresh={...entry,target:randomUUID(),attempt:randomUUID()}
    assert.throws(()=>store.reserve(fresh),/Hold print for review/)
    store.reserve({...fresh,kind:'kitchen'})
    assert.throws(()=>store.reserve({...fresh,kind:'kitchen'}),/Hold print for review/)
  }finally{store.close()}
})

test('a dispute committed during consume prevents the first byte',async t=>{
  const dir=mkdtempSync(tmpdir()+'/consume-')
  const options={witness:dir+'/mirror',anchor:dir+'/anchor'}
  let writer,reviewer
  try{
    writer=journal(dir+'/main',{...options,create:true})
    reviewer=journal(dir+'/main',options)
    const record={attempt:job.attempt,target:id,kind:'receipt'}
    let writes=0
    const connect=()=>fencedPort({write(){writes++},close(){}},async()=>{
      reviewer.dispute('a',id,'operator','uncertain')
      return record
    },record)
    await assert.rejects(writer.send(()=>job,'a',id,'printer',connect),/Disputed paper/)
    assert.equal(writes,0)
    assert.equal(writer.read('a',id).state,'writing')
    assert.equal(writer.review('a',id).observed,'uncertain')
  }finally{
    try{reviewer?.close()}finally{
      try{writer?.close()}finally{rmSync(dir,{recursive:true,force:true})}
    }
  }
})
