import {test} from 'node:test'
import assert from 'node:assert/strict'
import {kitchenProof,loopback} from '../../scripts/receipt-connector.mjs'
import {createServer} from 'node:net'
import {once} from 'node:events'

const item={name:'Nasi Lemak',quantity:2,modifiers:['Extra Ayam']}
const ticket={schemaVersion:1,type:'order.updated',stage:'queued',revision:1,orderNumber:'32',items:[item]}
test('kitchen proof reaches isolated socket with modifiers, no payment or drawer command',async()=>{
  const server=createServer()
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  let port
  try {
    const received=once(server,'connection')
    port=await loopback(server.address().port)
    const [peer]=await received
    const chunks=[]
    peer.on('data',data=>chunks.push(data))
    const ended=once(peer,'end')
    await port.write(kitchenProof(ticket))
    await port.close()
    await ended
    assert.equal(Buffer.concat(chunks).toString('latin1'),
      '\x1b@KITCHEN TEST - DO NOT PREPARE\nORDER 32\n2 x Nasi Lemak\n  + Extra Ayam\nEND TEST 32\n\x1bd\x03\x1dVB\0')
  } finally {
    try{await port?.close()}catch{}
    await new Promise(resolve=>server.close(resolve))
  }
})
test('refuse stale stage, control bytes, unsupported encoding and invalid quantities',()=>{
  const assertion=error=>error?.code==='ERR_ASSERTION'
  assert.throws(()=>kitchenProof({...ticket,stage:'ready'}),assertion)
  for(const change of [{name:'a\x1bp'},{name:'茶'},{quantity:0},{modifiers:['x\ny']}])
    assert.throws(()=>kitchenProof({...ticket,items:[{...item,...change}]}),assertion)
})
test('long names and modifiers wrap at the printer width with indented continuations',()=>{
  const longName='ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890'
  const longModifier='abcdefghijklmnopqrstuvwxyz123456789'
  const wrapped=kitchenProof({...ticket,items:[{name:longName,quantity:2,modifiers:[longModifier]}]})
  assert.equal(wrapped.subarray(2,-7).toString('latin1'),
    'KITCHEN TEST - DO NOT PREPARE\nORDER 32\n'+'2 x '+longName.slice(0,28)+'\n'+
    '    '+longName.slice(28)+'\n'+'  + '+longModifier.slice(0,28)+'\n'+
    '    '+longModifier.slice(28)+'\nEND TEST 32\n')
})
