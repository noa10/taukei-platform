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
