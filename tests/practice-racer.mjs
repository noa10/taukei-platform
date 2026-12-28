import {DatabaseSync} from 'node:sqlite'
import {readFileSync} from 'node:fs'
import {admitPair} from '../scripts/practice-dispatch.mjs'
const [dir,requestId]=process.argv.slice(2)
const read=name=>JSON.parse(readFileSync(dir+'/'+name))
const db=new DatabaseSync(dir+'/producer.db',{enableForeignKeyConstraints:true})
try{
  admitPair(db,{site:'central',shiftId:'morning',requestId,authority:read('authority')},
    read('claimed').sale,read('claimed').ticket,{receipt:'receipt',kitchen:'kitchen'})
  console.log('admitted')
}catch(e){
  if(!e.message.includes('UNIQUE constraint failed'))throw e
  console.log('held')
}finally{db.close()}
