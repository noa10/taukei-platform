export async function closeClientWithin(client, milliseconds=3000) {
  let timer
  const ending=Promise.resolve().then(()=>client.end())
  try {
    await Promise.race([ending,new Promise((_,reject)=>{
      timer=setTimeout(()=>{
        client.connection?.stream?.destroy()
        reject(new Error(`Client cleanup exceeded ${milliseconds} ms`))
      },milliseconds)
    })])
  } finally {
    clearTimeout(timer)
  }
}

export async function terminateChildWithin(child,milliseconds=2000) {
  if(!child||child.exitCode!==null||child.signalCode!==null)return
  let timer
  try {
    await new Promise((resolve,reject)=>{
      const exited=()=>resolve()
      child.once('exit',exited)
      if(child.exitCode!==null||child.signalCode!==null){
        child.off('exit',exited)
        resolve()
        return
      }
      if(!child.kill('SIGKILL')){
        child.off('exit',exited)
        reject(new Error('Browser process refused forced termination'))
        return
      }
      timer=setTimeout(()=>{
        child.off('exit',exited)
        reject(new Error(`Browser process termination exceeded ${milliseconds} ms`))
      },milliseconds)
    })
  } finally {
    clearTimeout(timer)
  }
}

export async function closeBrowserWithin(browser,milliseconds=5000,terminationMilliseconds=2000,child=typeof browser.process==='function'?browser.process():undefined) {
  let closeError,timer
  try {
    await Promise.race([Promise.resolve().then(()=>browser.close()),new Promise((_,reject)=>{
      timer=setTimeout(()=>reject(new Error(`Browser cleanup exceeded ${milliseconds} ms`)),milliseconds)
    })])
  } catch(error) {
    closeError=error
  } finally {
    clearTimeout(timer)
  }
  let terminationError
  try {
    await terminateChildWithin(child,terminationMilliseconds)
  } catch(error) {
    terminationError=error
  }
  if(closeError&&terminationError)
    throw new AggregateError([closeError,terminationError],`${closeError.message}; ${terminationError.message}`)
  if(closeError)throw closeError
  if(terminationError)throw terminationError
}
