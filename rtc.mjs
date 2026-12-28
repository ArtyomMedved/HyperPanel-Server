import {createInterface} from 'node:readline'
import {once} from 'node:events'
import {spawn} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {child,encode} from './nvenc.mjs'
import {exchangeAgent} from './session-agent.mjs'

let count=0
export function inputQueue(res,apply){
  let active=false,lastMotion=0,lastAction=0
  const queue=[]
  async function drain(){
    if(active)return
    active=true
    try{
      while(queue.length&&!res.destroyed){
        const {event,seq,time}=queue.shift()
        let error
        try{
          if(!['up','release'].includes(event.kind)&&performance.now()-time>900)throw Error('Событие устарело')
          await apply(event)
        }catch(e){error=e.message||'Ввод отклонён'}
        if(!res.destroyed&&(!['move','drag','hold'].includes(event.kind)||error)){
          if(!res.write(JSON.stringify({seq,kind:event.kind,error})+'\n')){res.destroy();return}
        }
      }
    }finally{active=false}
  }
  return line=>{
    if(res.destroyed)return
    try{
      const {Channel,Payload:{seq,event}}=JSON.parse(line)
      if(!Number.isSafeInteger(seq)||seq<1||!event)throw Error()
      const move=event.kind==='move'
      if(Channel!==(move?'motion':'input'))throw Error()
      if(move){
        if(seq<=lastMotion||seq<=lastAction)return
        lastMotion=seq
        if(queue.at(-1)?.event.kind==='move')queue.pop()
      }else{
        if(seq<=lastAction)return
        lastAction=seq
        if(event.kind==='drag'&&queue.at(-1)?.event.kind==='drag')queue.pop()
        if(queue.at(-1)?.event.kind==='move'&&queue.at(-1).seq<seq&&['click','scroll'].includes(event.kind))queue.pop()
      }
      if(queue.length>=32)throw Error()
      queue.push({seq,event,time:performance.now()})
      void drain()
    }catch{res.destroy()}
  }
}

export async function negotiate(res,settings,frame,ticket,apply){
  if(count>=3||settings.type!=='offer'||typeof settings.sdp!=='string'||res.destroyed)return res.writeHead(409).end()
  count++
  const cancel=new AbortController()
  const {signal}=cancel
  const stop=()=>res.destroy()
  const peer=child('hp-rtc',[],stop)
  let ff,capture
  const heartbeat=setInterval(()=>{if(res.headersSent)res.write('\n')},3000)
  const deadline=setTimeout(stop,12000)
  res.once('close',()=>{
    count--
    clearInterval(heartbeat)
    clearTimeout(deadline)
    cancel.abort()
    peer.kill()
    ff?.kill()
    capture?.kill()
  })
  try{
    const lines=createInterface({input:peer.stdout})
    const reply=once(lines,'line',{signal})
    peer.stdin.write(JSON.stringify({type:'offer',sdp:settings.sdp})+'\n')
    const [answer]=await reply
    lines.on('line',inputQueue(res,apply))
    clearTimeout(deadline)
    res.writeHead(200,{'Content-Type':'application/x-ndjson','X-Accel-Buffering':'no','X-HyperPanel-View':ticket||''})
    res.write(answer+'\n')
    const low=settings.low!==false
    if(!frame){
      const response=await exchangeAgent({action:'video',low},signal)
      if(!response.ok)throw Error()
      for await(const part of response.body){
        if(!peer.stdin.write(part))await once(peer.stdin,'drain',{signal})
      }
      stop()
    }else{
      ff=encode(false,low,stop)
      ff.stdout.pipe(peer.stdin)
      capture=spawn(process.env.HYPERPANEL_PWSH,['-NoProfile','-NonInteractive','-File',
        fileURLToPath(new URL('./scripts/rtc-capture.ps1',import.meta.url)),'-Id',frame,'-Quality',low?'low':'high'],
        {windowsHide:true,stdio:['ignore','pipe','inherit']})
      capture.on('error',stop)
      capture.on('close',stop)
      capture.stdout.pipe(ff.stdin)
    }
  }catch{stop()}
}
