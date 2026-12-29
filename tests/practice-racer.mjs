import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {admitPair} from '../scripts/practice-dispatch.mjs'
const [dir,requestId,site='central',shiftId='morning']=process.argv.slice(2)
const read=name=>JSON.parse(readFileSync(dir+'/'+name))
const db=new DatabaseSync(dir+'/producer.db',{enableForeignKeyConstraints:true})
try{
  admitPair(db,{site,shiftId,requestId,authority:read('authority')},
    read('claimed').sale,read('claimed').ticket,{receipt:'receipt',kitchen:'kitchen'})
  console.log('admitted')
}catch(e){
  if(e?.code!=='ERR_SQLITE_ERROR'||
    !/^UNIQUE constraint failed: pairs\.(?:receipt|kitchen|site, pairs\.request)$/.test(e.message))throw e
  console.log('held')
}finally{db.close()}
