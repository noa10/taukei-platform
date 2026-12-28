import {request} from 'node:https'

export function createUpstreamRelay({ca,cert,key,host='127.0.0.1',port,deadlineMs=5000}) {
  let stopped=false
  let released=false
  const active=new Set()
  const releases=new Set()

  const forward=({method,pathname,targetHost,authorization,body})=>new Promise((resolve,reject)=>{
    if(stopped){
      reject(new Error('Station upstream relay has stopped'))
      return
    }
    let settled=false,timer
    const req=request({host,port,servername:targetHost,path:pathname,method,ca,cert,key,
      headers:{host:targetHost,authorization,'content-type':'application/json'}},res=>{
      let reply=''
      res.on('data',chunk=>reply+=chunk)
      res.on('end',()=>finish(resolve,{status:res.statusCode,body:reply,contentType:'application/json'}))
      res.on('aborted',()=>finish(reject,new Error('Station upstream reply was aborted')))
      res.on('error',error=>finish(reject,error))
    })
    const finish=(settle,value)=>{
      if(settled)return
      settled=true
      clearTimeout(timer)
      active.delete(req)
      settle(value)
    }
    active.add(req)
    timer=setTimeout(()=>req.destroy(new Error(`Station upstream response exceeded ${deadlineMs} ms`)),deadlineMs)
    req.on('error',error=>finish(reject,error))
    req.on('close',()=>active.delete(req))
    req.end(body)
  })

  const waitForRelease=()=>stopped||released?Promise.resolve():new Promise(resolve=>releases.add(resolve))
  const release=()=>{
    released=true
    for(const resume of releases)resume()
    releases.clear()
  }
  const stop=()=>{
    if(stopped)return
    stopped=true
    release()
    for(const req of [...active])req.destroy(new Error('Station upstream request cancelled during cleanup'))
  }
  return {forward,waitForRelease,release,stop,isStopped:()=>stopped,activeCount:()=>active.size}
}
