import assert from 'node:assert/strict'
import {execFileSync} from 'node:child_process'
import {mkdtempSync,readFileSync,rmSync} from 'node:fs'
import {createServer} from 'node:https'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {test} from 'node:test'
import {createUpstreamRelay} from '../scripts/station-upstream.mjs'

const directory=mkdtempSync(join(tmpdir(),'taukei-station-relay-'))
const key=join(directory,'key.pem'),certificate=join(directory,'cert.pem')
process.on('exit',()=>rmSync(directory,{recursive:true,force:true}))
let cert,privateKey
const tlsOptions={}
try {
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-keyout',key,
    '-out',certificate,'-subj','/CN=pos.example.org','-addext','subjectAltName=DNS:pos.example.org',
    '-days','1'],{stdio:'ignore'})
} catch(error) {
  if(error.code!=='ENOENT')throw error
  tlsOptions.skip='TLS relay tests require openssl on PATH'
}
if(!tlsOptions.skip){
  cert=readFileSync(certificate)
  privateKey=readFileSync(key)
}
const request={method:'POST',pathname:'/api/v1/catalog/practice',targetHost:'pos.example.org',
  authorization:'test-session',body:'{}'}

const serve=async handler=>{
  const server=createServer({cert,key:privateKey},handler)
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve))
  const relay=createUpstreamRelay({ca:cert,cert,key:privateKey,port:server.address().port})
  return {server,relay,close:()=>new Promise(resolve=>{
    server.closeAllConnections()
    server.close(resolve)
  })}
}

test('relay returns a normal reply',tlsOptions,async()=>{
  const fixture=await serve((req,res)=>{
    assert.equal(req.headers.authorization,'test-session')
    res.writeHead(200,{'content-type':'application/json'})
    res.end('{"status":"ok"}')
  })
  try {
    assert.deepEqual(await fixture.relay.forward(request),{status:200,body:'{"status":"ok"}',contentType:'application/json'})
    assert.equal(fixture.relay.activeCount(),0)
  } finally {
    fixture.relay.stop()
    await fixture.close()
  }
})

test('a stalled upstream reply rejects at the deadline and closes its socket',tlsOptions,async()=>{
  let requested,closed
  const received=new Promise(resolve=>requested=resolve),socketClosed=new Promise(resolve=>closed=resolve)
  const fixture=await serve(req=>{
    req.socket.once('close',closed)
    requested()
  })
  const timed=createUpstreamRelay({ca:cert,cert,key:privateKey,port:fixture.server.address().port,deadlineMs:120})
  try {
    const started=Date.now(),pending=timed.forward(request)
    await received
    await assert.rejects(pending,/Station upstream response exceeded 120 ms/)
    await socketClosed
    assert.ok(Date.now()-started<2000)
    assert.equal(timed.activeCount(),0)
  } finally {
    timed.stop()
    await fixture.close()
  }
})

test('cleanup cancels an active upstream request without leaving a socket',tlsOptions,async()=>{
  let requested,closed
  const received=new Promise(resolve=>requested=resolve),socketClosed=new Promise(resolve=>closed=resolve)
  const fixture=await serve(req=>{
    req.socket.once('close',closed)
    requested()
  })
  try {
    const pending=fixture.relay.forward(request)
    await received
    assert.equal(fixture.relay.activeCount(),1)
    fixture.relay.stop()
    await assert.rejects(pending,/cancelled during cleanup/)
    await socketClosed
    assert.equal(fixture.relay.activeCount(),0)
    await assert.rejects(fixture.relay.forward(request),/has stopped/)
  } finally {
    fixture.relay.stop()
    await fixture.close()
  }
})

test('an early assertion releases a gated request without forwarding it',async()=>{
  const relay=createUpstreamRelay({port:1})
  let forwarded=0
  const held=(async()=>{
    await relay.waitForRelease()
    if(relay.isStopped())return 'aborted'
    forwarded++
    return relay.forward(request)
  })()
  await new Promise(resolve=>setImmediate(resolve))
  relay.stop()
  assert.equal(await held,'aborted')
  assert.equal(forwarded,0)
  assert.equal(relay.activeCount(),0)
})

test('a release is retained when the gated request registers afterwards',async()=>{
  const relay=createUpstreamRelay({port:1})
  relay.release()
  let timer
  try {
    await Promise.race([relay.waitForRelease(),new Promise((_,reject)=>{
      timer=setTimeout(()=>reject(new Error('Registered waiter missed the earlier release')),100)
    })])
    assert.equal(relay.isStopped(),false)
  } finally {
    clearTimeout(timer)
    relay.stop()
  }
})
