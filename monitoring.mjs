import {DatabaseSync} from 'node:sqlite'
import {join} from 'node:path'

const day=86400000
const columns=['cpu','ram','gpu','temperature','read','write','received','sent']
export function history(file=join(process.env.LOCALAPPDATA,'HyperPanel','metrics.sqlite')){
  const db=new DatabaseSync(file)
  db.exec('CREATE TABLE IF NOT EXISTS samples(t INTEGER PRIMARY KEY,'+columns.join(',')+')')
  const insert=db.prepare('INSERT OR REPLACE INTO samples VALUES(?,?,?,?,?,?,?,?,?)')
  const prune=db.prepare('DELETE FROM samples WHERE t < ?')
  const select=db.prepare('SELECT CAST(t / ? AS INTEGER) * ? AS t,count(*) AS n,'+columns.flatMap(k=>['avg('+k+') AS '+k,'max('+k+') AS '+k+'Peak']).join(',')+' FROM samples WHERE t>=? AND t<=? GROUP BY 1 ORDER BY 1')
  function add(data){
    const sum=(list,k)=>list.map(x=>x[k]).filter(Number.isFinite).reduce((a,b)=>(a??0)+b,null)
    const gpu=data.gpus[0]
    insert.run(data.time,...[data.cpu.load,data.memory.available,gpu?.load,gpu?.temperature,sum(data.disks,'read'),sum(data.disks,'write'),sum(data.network,'received'),sum(data.network,'sent')].map(x=>Number.isFinite(x)?x:null))
    prune.run(data.time-30*day)
  }
  function list(hours,now=Date.now()){
    if(![1,24,168,720].includes(hours))throw Error('Недопустимый период')
    const step=({1:1,24:5,168:30,720:120})[hours]*60000
    return {step,asOf:now,rows:select.all(step,step,now-hours*3600000,now)}
  }
  return {add,list}
}

export function powerQueue(execute,wait=60000){
  let pending=null,timer
  return {
    status:()=>pending,
    request(action,confirmation){
      if(action==='cancel'){
        clearTimeout(timer)
        pending=null
        return null
      }
      if(pending||!['restart','shutdown'].includes(action)||!process.env.COMPUTERNAME||confirmation!==process.env.COMPUTERNAME)throw Error('Проверь подтверждение и текущую очередь.')
      pending={action,at:Date.now()+wait}
      timer=setTimeout(async()=>{
        pending=null
        try{await execute(action)}catch(error){console.error('Питание сервера',error.message)}
      },wait)
      return pending
    }
  }
}
