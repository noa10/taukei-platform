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
  try {
    const received=once(server,'connection')
    const port=await loopback(server.address().port)
    const [peer]=await received
    const chunks=[]
    peer.on('data',data=>chunks.push(data))
    const ended=once(peer,'end')
    await port.write(kitchenProof(ticket))
    await port.close()
    await ended
    assert.equal(Buffer.concat(chunks).toString('latin1'),
      '\x1b@KITCHEN TEST - DO NOT PREPARE\nORDER 32\n2 x Nasi Lemak\n  + Extra Ayam\nEND TEST 32\n\x1bd\x03\x1dVB\0')
  } finally { server.close() }
})
test('refuse stale stage, control bytes, unsupported encoding and invalid quantities',()=>{
  assert.throws(()=>kitchenProof({...ticket,stage:'ready'}))
  for(const change of [{name:'a\x1bp'},{name:'茶'},{quantity:0},{modifiers:['x\ny']}])
    assert.throws(()=>kitchenProof({...ticket,items:[{...item,...change}]}))
})
