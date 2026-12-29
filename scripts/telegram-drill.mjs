import {DatabaseSync} from 'node:sqlite'
import {readFileSync,statSync} from 'node:fs'
import {isAbsolute} from 'node:path'
import {pathToFileURL} from 'node:url'

export async function notifyDrill(site,id,env,send=fetch){
  if(process.platform==='win32')throw Error('Telegram drill alerts require POSIX file permissions')
  const file=env.TAUKEI_DRILL_TELEGRAM_FILE
  if(!isAbsolute(file)||!isAbsolute(env.DRILL_ALERT_DB))throw Error('Absolute paths required')
  const info=statSync(file)
  if(!info.isFile()||(info.mode&0o077))throw Error('Private configuration required')
  const {token,chatId}=JSON.parse(readFileSync(file,'utf8'))
  if(typeof token!=='string'||!/^\d+:[\w-]{20,}$/.test(token)||
     typeof chatId!=='string'||!/^-?[1-9]\d{0,15}$/.test(chatId))throw Error('Invalid configuration')
  if(!['a','b'].includes(site)||!/^[a-f0-9-]{36}$/.test(id))throw Error('Invalid drill')
  const db=new DatabaseSync(env.DRILL_ALERT_DB,{readOnly:true})
  let row
  try{
    row=db.prepare('SELECT phase FROM drills WHERE site=? AND id=? AND finished IS NOT NULL AND status<>0').get(site,id)
  }finally{db.close()}
  if(!row||!/^(setup|source|(?:cut|back)(?:-backup|-service)?|cleanup|control)$/.test(row.phase))
    throw Error('Finished failure required')
  const text=`TAUKEI TEST • Outlet ${site.toUpperCase()} • Recovery drill failed during ${row.phase}. Run ${id}. Check the drill log and acknowledge through the operator workflow.`
  const response=await send(`https://api.telegram.org/bot${token}/sendMessage`,{
    method:'POST',redirect:'error',signal:AbortSignal.timeout(5000),
    headers:{'content-type':'application/json'},body:JSON.stringify({chat_id:chatId,text})
  })
  if(!response.ok)throw Error('Telegram request failed')
  const {ok,result}=await response.json()
  if(ok!==true||String(result?.chat?.id)!==chatId||!Number.isSafeInteger(result?.message_id)||result.message_id<=0)
    throw Error('Telegram delivery unconfirmed')
  return result.message_id
}

if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
  try{
    const messageId=await notifyDrill(process.argv[2],process.argv[3],process.env)
    console.error('Telegram accepted drill',process.argv[3],'message',messageId)
  }catch{
    process.exitCode=1
  }
}
