// One journal per physical printer. Never choose a host or a command from job data.
import {spawn} from 'node:child_process'
import {isIPv4} from 'node:net'
import {sendPractice} from './practice-dispatch.mjs'
import {journal} from './receipt-journal.mjs'
import {testPrinter} from './receipt-connector.mjs'

function macPort(ip){
  return {
    async write(bytes){
      await new Promise((resolve,reject)=>{
        const child=spawn('/usr/bin/nc',['-n','-w','3',ip,'9100'],{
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
  if(!isIPv4(ip)||!ip.startsWith('192.168.')||/\.(0|255)$/.test(ip))throw Error('Invalid printer')
  if(transport!=='tcp'&&!(transport==='mac-nc'&&process.platform==='darwin'))throw Error('Invalid transport')
  const db=journal(file,{create,witness,anchor})
  const route=ip+':9100'
  const connect=()=>transport==='tcp'?testPrinter(ip):macPort(ip)
  return {
    async send(call,id,kind='receipt'){
      if(site==='central')throw Error('Practice dispatch requires a fresh decision')
      return db.send(call,site,id,route,connect,kind)
    },
    async practice(scope,pair,kind,consume,stop){
      if(!anchor||!witness||site!==scope.site)throw Error('Protected station required')
      return sendPractice(db,scope,pair,kind,route,connect,consume,stop,retained)
    },
    status(id){
      const row=db.read(site,id)
      if(row&&row.route!==route)throw Error('Printer mismatch')
      return row?.state
    },
    async recover(call,id){
      if(this.status(id)==='closed')await db.stop(call,site,id)
      return this.status(id)
    },
    dispute(id,operator,observed){
      this.status(id)
      db.dispute(site,id,operator,observed)
    },
    review(id){
      this.status(id)
      return db.review(site,id)
    },
    confirm(id,operator){
      if(this.status(id)!=='paper-unverified')throw Error('Review required')
      db.confirmPaper(site,id,operator)
    },
    close:db.close
  }
}
