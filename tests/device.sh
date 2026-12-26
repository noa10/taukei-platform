#!/usr/bin/env bash
# Run after pnpm build from repository root with OpenSSL 3.
set -eu
umask 077
export DEVICE_MODULE="$PWD/apps/api/dist/device.js"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=Test -keyout ca.key -out ca.crt
for id in server till other; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN="$id" -keyout "$id.key" -out "$id.csr"
  echo "extendedKeyUsage=clientAuth" >ext
  if [ "$id" = server ]; then printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n' >ext; fi
  openssl x509 -req -in "$id.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out "$id.crt"
done
node <<'JS'
const {deviceGate}=require(process.env.DEVICE_MODULE)
const assert=require('node:assert/strict'), https=require('node:https')
const read=require('node:fs').readFileSync
const pin=new (require('node:crypto').X509Certificate)(read('till.crt')).fingerprint256
const env={TAUKEI_MTLS_CA:'ca.crt',TAUKEI_MTLS_KEY:'server.key',TAUKEI_MTLS_CERT:'server.crt',TAUKEI_MTLS_PINS:pin}
assert.equal(deviceGate({}),undefined)
for(const key of Object.keys(env))assert.throws(()=>deviceGate({...env,[key]:''}))
assert.throws(()=>deviceGate({...env,TAUKEI_MTLS_PINS:'*'}))
const gate=deviceGate(env)
const server=https.createServer(gate.httpsOptions,(req,res)=>gate.verify(req,res,()=>res.end('ok')))
function probe(id,ca=read('ca.crt')){
  return new Promise((resolve,reject)=>https.get({
    hostname:'127.0.0.1',port:server.address().port,agent:false,ca,
    headers:{'X-Client-Cert':pin},...(id?{key:read(id+'.key'),cert:read(id+'.crt')}:{})
  },res=>{res.resume();resolve(res.statusCode)}).on('error',reject))
}
server.listen(0,'127.0.0.1',async()=>{
 try {
  assert.equal(await probe('till'),200)
  assert.equal(await probe('other'),403)
  await assert.rejects(probe(null))
  await assert.rejects(probe('till',[]))
  console.log('Device gate passed')
 }finally{server.close()}
})
JS
