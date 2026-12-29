import {spawn} from 'node:child_process'
import {createInterface} from 'node:readline'
import {printerAddress} from './receipt-connector.mjs'

export async function connectedMacPort(ip){
  if(process.platform!=='darwin'||!printerAddress(ip))throw Error('Invalid macOS printer')
  const child=spawn('/usr/bin/nc',['-nv','-w','3',ip,'9100'],{
    stdio:['pipe','ignore','pipe'],timeout:8000,killSignal:'SIGKILL'
  })
  let failure,used=false
  const failed=error=>{failure??=error}
  child.on('error',failed)
  child.stdin.on('error',failed)
  child.stderr.on('error',failed)
  const closed=new Promise(resolve=>child.once('close',resolve))
  const lines=createInterface({input:child.stderr})
  lines.on('error',failed)
  const banner=await Promise.race([
    new Promise(resolve=>lines.once('line',resolve)),
    closed.then(()=>null)
  ])
  const ready=()=>!failure&&child.exitCode===null&&child.signalCode===null&&child.stdin.writable
  if(banner!==`Connection to ${ip} port 9100 [tcp/*] succeeded!`||!ready()){
    child.kill('SIGKILL')
    await closed
    throw failure??Error('Printer connection unverified')
  }
  return {
    async write(bytes){
      if(used||!ready())throw Error('Printer unavailable')
      used=true
      child.stdin.end(bytes)
      const code=await closed
      if(failure||code!==0||!child.stdin.writableFinished)throw Error('Inspect printer before retry')
    },
    async close(){
      if(!used)child.stdin.end()
      await closed
    }
  }
}
