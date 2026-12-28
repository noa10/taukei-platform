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

const withinDeadline=async(operation,milliseconds,message)=>{
  let timer
  try {
    return await Promise.race([
      Promise.resolve().then(operation),
      new Promise((_,reject)=>{
        timer=setTimeout(()=>reject(new Error(message)),milliseconds)
      })
    ])
  } finally {
    clearTimeout(timer)
  }
}

// BrowserServer owns the launched process. Closing a connected Browser client
// only disconnects that client and can leave the owning server for a kill.
export async function closeBrowserServerWithin(server,milliseconds=5000,killMilliseconds=2000) {
  let closeError
  try {
    await withinDeadline(()=>server.close(),milliseconds,`Browser cleanup exceeded ${milliseconds} ms`)
  } catch(error) {
    closeError=error
  }
  if(!closeError)return
  let killError
  try {
    await withinDeadline(()=>server.kill(),killMilliseconds,`Browser forced cleanup exceeded ${killMilliseconds} ms`)
  } catch(error) {
    killError=error
  }
  if(killError)
    throw new AggregateError([closeError,killError],`${closeError.message}; ${killError.message}`)
  throw closeError
}
