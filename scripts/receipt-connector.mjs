// Synthetic only. The caller supplies a manager mTLS session and a fixed outlet transport.
// Never take an address or printer control bytes from a job.
import assert from 'node:assert/strict'
import {createConnection} from 'node:net'
import {once} from 'node:events'

export function render(job,site) {
  assert.equal(job.site,site)
  const {channel,amountSen,receipt}=job.document
  assert.ok(['counter','web'].includes(channel))
  assert.ok(Number.isSafeInteger(amountSen)&&amountSen>0)
  assert.equal(receipt,job.original??job.id)
  assert.match(receipt,/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/)
  const ref=receipt.slice(-12)
  const body=Buffer.from([
    'TAUKEI TEST T53',job.original?'REPRINT':'ORIGINAL','NOT A SALE',channel.toUpperCase(),
    'RM '+(amountSen/100).toFixed(2),'REF '+ref,'NO PAYMENT DUE','END '+ref,
  ].join('\n')+'\n','ascii')
  return Buffer.concat([Buffer.from([0x1b,0x40]),body,
    Buffer.from([0x1b,0x64,3,0x1d,0x56,0x42,0])])
}

export function verifyStop(proof,site,id,attempt,claimant) {
  if(proof?.site!==site || proof.id!==id || proof.attempt!==attempt ||
    !claimant || proof.claimed_by!==claimant ||
    typeof proof.stopped_at!=='string' || !/^\d{4}-\d{2}-\d{2}T/.test(proof.stopped_at) ||
    !Number.isFinite(Date.parse(proof.stopped_at)))throw Error('Stop acknowledgement missing')
  return proof
}

export function stationBytes(job,site,station) {
  if (station === undefined) return render(job,site)
  assert.equal(station.kind,'kitchen')
  assert.equal(job.site,site)
  assert.equal(job.kind,'kitchen')
  assert.equal(job.route,station.route)
  assert.match(job.id,/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/)
  assert.equal(job.document.orderId,job.id)
  return kitchenProof(job.document)
}

export async function deliver(call,site,target,connect,station) {
  const job=await call('claim',{target})
  assert.equal(job.id,target)
  assert.match(job.attempt,/^[0-9a-f-]{36}$/)
  assert.ok(typeof job.claimed_by==="string" && job.claimed_by.length)
  const bytes=stationBytes(job,site,station)
  const port=await connect()
  try {
    await port.write(bytes)
  } finally {
    await port.close()
  }
  // A throw, timeout or process death above leaves a claimed, unresolved job.
  // Never reconnect or infer delivery from a successful transport close.
  verifyStop(await call('stop',{target,requestId:job.attempt}),site,target,job.attempt,job.claimed_by)
  return {target,state:'paper-unverified'}
}

export async function loopback(port) {
  return transport('127.0.0.1',port)
}

export function printerAddress(ip) {
  return typeof ip==='string'&&/^192\.168\.[0-9]{1,3}\.[0-9]{1,3}$/.test(ip)&&
    ip.split('.').every(part=>String(Number(part))===part&&Number(part)<255)&&!ip.endsWith('.0')
}

export function testPrinter(ip) {
  // Dedicated isolated LAN fixture only. No DNS, arbitrary port or URL.
  assert.ok(printerAddress(ip))
  return transport(ip,9100)
}

async function transport(host,port) {
  const socket=createConnection({host,port,allowHalfOpen:true})
  let failure
  socket.on('error',error=>{failure??=error})
  const closed=new Promise(resolve=>socket.once('close',resolve))
  const deadline=setTimeout(()=>socket.destroy(Error('Printer deadline')),8000)
  socket.once('close',()=>clearTimeout(deadline))
  socket.setTimeout(4000,()=>socket.destroy(Error('Print timeout')))
  try {
    await once(socket,'connect')
    return {
      async write(bytes) {
        if(failure)throw failure
        if(socket.destroyed)throw Error('Printer disconnected')
        await new Promise((resolve,reject)=>{
          const finish=err=>{
            socket.off('error',finish)
            socket.off('close',fail)
            if(err)reject(err)
            else resolve()
          }
          const fail=()=>finish(Error('Printer disconnected'))
          socket.once('error',finish)
          socket.once('close',fail)
          socket.resume()
          try{socket.end(bytes,finish)}catch(error){finish(error)}
        })
      },
      async close(){socket.destroy();await closed;if(failure)throw failure}
    }
  } catch(error){socket.destroy();throw error}
}

// Single job only. No polling, fallback endpoint, retry or automatic copy.
export async function managerSession(site,port,dir) {
  const {readFileSync}=await import('node:fs')
  const {request}=await import('node:https')
  assert.ok(['a','b'].includes(site))
  assert.ok(Number.isInteger(port)&&port>0&&port<=65535)
  const tls={ca:readFileSync(dir+'/ca.crt'),cert:readFileSync(dir+'/till.crt'),
    key:readFileSync(dir+'/till.key'),minVersion:'TLSv1.3',agent:false}
  const token=readFileSync(dir+'/manager.token','utf8').trim()
  return async function call(action,{target,requestId}={}){
    assert.ok(['claim','stop'].includes(action))
    const req=request('https://127.0.0.1:'+port+'/api/v1/table-lab/staff',{
      ...tls,method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'}})
    req.setTimeout(6000,()=>req.destroy(Error('Session timeout')))
    const response=once(req,'response')
    req.end(JSON.stringify({action,target,requestId}))
    const [res]=await response
    let body=''
    for await(const part of res)body+=part
    assert.equal(res.statusCode,201)
    const job=JSON.parse(body)
    assert.equal(job.site,site)
    assert.equal(job.id,target)
    return job
  }
}

// Qualification only. Pin the station in the caller, never in ticket data.
// Accept queued tickets from the kitchen board. Refuse lossy character conversion.
export function kitchenProof(ticket) {
  assert.equal(ticket.schemaVersion,1)
  assert.equal(ticket.type,'order.updated')
  assert.equal(ticket.stage,'queued')
  assert.equal(ticket.revision,1)
  assert.equal(typeof ticket.orderNumber,'string')
  assert.match(ticket.orderNumber,/^[1-9][0-9]{0,18}$/)
  assert.ok(Array.isArray(ticket.items) && ticket.items.length && ticket.items.length<=50)
  const lines=['KITCHEN TEST - DO NOT PREPARE','ORDER '+ticket.orderNumber]
  function line(prefix,text) {
    assert.equal(typeof text,'string')
    assert.match(text,/^[ -~]{1,96}$/)
    assert.ok(text.trim())
    const width=32-prefix.length
    for(let i=0;i<text.length;i+=width)
      lines.push((i?' '.repeat(prefix.length):prefix)+text.slice(i,i+width))
  }
  for(const item of ticket.items) {
    assert.ok(Number.isSafeInteger(item.quantity)&&item.quantity>0&&item.quantity<=999)
    line(item.quantity+' x ',item.name)
    assert.ok(Array.isArray(item.modifiers)&&item.modifiers.length<=10)
    for(const modifier of item.modifiers)line('  + ',modifier)
  }
  lines.push('END TEST '+ticket.orderNumber)
  assert.ok(lines.length<=120)
  return Buffer.concat([Buffer.from([27,64]),Buffer.from(lines.join('\n')+'\n','ascii'),
    Buffer.from([27,100,3,29,86,66,0])])
}
