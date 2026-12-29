// One journal per physical printer. Never choose a host or a command from job data.
import {spawn} from 'node:child_process'
import {connectedMacPort} from './mac-printer.mjs'
import {sendPractice} from './practice-dispatch.mjs'
import {journal} from './receipt-journal.mjs'
import {printerAddress,testPrinter} from './receipt-connector.mjs'

const PRINTER_PORT=9100
function macPort(ip){
  return {
    async write(bytes){
      await new Promise((resolve,reject)=>{
        const child=spawn('/usr/bin/nc',['-n','-w','3',ip,String(PRINTER_PORT)],{
          stdio:['pipe','ignore','ignore'],timeout:8000,killSignal:'SIGKILL'
        })
        let failure
        child.once('error',reject)
        child.stdin.once('error',e=>{failure=e})
        child.once('close',code=>{
          if(failure||code!==0||!child.stdin.writableFinished)reject(Error('Inspect printer before retry'))
          else resolve()
        })
        child.stdin.end(bytes)
      })
    },
    close(){}
  }
}

export function lanStation(file,site,ip,{create=false,witness,anchor,retained,transport='tcp'}={}){
  if(!printerAddress(ip))throw Error('Invalid printer')
  if(transport!=='tcp'&&!(['mac-nc','mac-connected'].includes(transport)&&process.platform==='darwin'))throw Error('Invalid transport')
  const db=journal(file,{create,witness,anchor})
  const route=ip+':'+PRINTER_PORT
  const connect=()=>{
    if(transport==='mac-connected')return connectedMacPort(ip)
    return transport==='tcp'?testPrinter(ip):macPort(ip)
  }
  const status=id=>{
    const row=db.read(site,id)
    if(row&&row.route!==route)throw Error('Printer mismatch')
    return row?.state
  }
  return {
    async send(call,id,kind='receipt'){
      if(site==='central')throw Error('Practice dispatch requires a fresh decision')
      return db.send(call,site,id,route,connect,kind)
    },
    async practice(scope,pair,kind,consume,stop){
      if(transport==='mac-nc')throw Error('Practice authorization requires connected TCP')
      if(!anchor||!witness||site!==scope.site)throw Error('Protected station required')
      return sendPractice(db,scope,pair,kind,route,connect,consume,stop,retained)
    },
    status,
    async recover(call,id){
      if(status(id)==='closed')await db.stop(call,site,id)
      return status(id)
    },
    dispute(id,operator,observed){
      status(id)
      db.dispute(site,id,operator,observed)
    },
    review(id){
      status(id)
      return db.review(site,id)
    },
    confirm(id,operator){
      if(status(id)!=='paper-unverified')throw Error('Review required')
      db.confirmPaper(site,id,operator)
    },
    close:db.close
  }
}
