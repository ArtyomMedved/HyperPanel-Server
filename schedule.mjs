import {DatabaseSync} from 'node:sqlite'
import {join} from 'node:path'

export function dailyBackup(start,root=process.env.LOCALAPPDATA){
  const db=new DatabaseSync(join(root,'HyperPanel','schedule.sqlite'))
  db.exec('CREATE TABLE IF NOT EXISTS daily (id INTEGER PRIMARY KEY CHECK(id=1),vm TEXT,hour INTEGER,day TEXT,result TEXT)')
  const get=()=>db.prepare('SELECT * FROM daily').get()||null
  function save(vm,hour){
    if(vm==='')db.exec('DELETE FROM daily')
    else{
      if(!/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(vm)||!Number.isInteger(hour)||hour<0||hour>23)throw Error('Проверь время и ВМ.')
      db.prepare('INSERT OR REPLACE INTO daily VALUES(1,?,?,NULL,NULL)').run(vm,hour)
    }
    return get()
  }
  async function tick(now=new Date()){
    const item=get()
    const day=now.toLocaleDateString('sv-SE')
    if(!item||item.hour!==now.getHours()||day===item.day)return
    db.prepare("UPDATE daily SET day=?,result='Запуск'").run(day)
    let result='Экспорт запущен'
    try{await start(item.vm)}catch(e){result=e.message}
    db.prepare('UPDATE daily SET result=? WHERE vm=? AND day=?').run(result,item.vm,day)
  }
  return {save,get,tick}
}
