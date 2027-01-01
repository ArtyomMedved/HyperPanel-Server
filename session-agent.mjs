import {createServer} from 'node:http'
import {randomBytes,createHmac,timingSafeEqual} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
const url='http://127.0.0.1:5191/'
const keyFile=fileURLToPath(new URL('./State/HyperPanel/agent.json',import.meta.url))
export const signAgent=(nonce,body)=>createHmac('sha256',JSON.parse(readFileSync(keyFile,'utf8')).key).update('Desktop Agent v1 '+nonce+' '+body).digest('hex')
import {desktopFeed} from './nvenc.mjs'
export function serveAgent(exchange){
  const challenges=new Set()
  createServer(async(req,res)=>{
    const reject=()=>res.writeHead(403).end()
    try{
      if(req.method==='GET'&&req.url==='/challenge'){
        const id=randomBytes(32).toString('hex')
        if(challenges.size>=64)challenges.delete(challenges.values().next().value)
        challenges.add(id)
        setTimeout(()=>challenges.delete(id),5000).unref()
        return res.end(id+signAgent(id,'hello'))
      }
      const nonce=req.headers.nonce
      if(req.method!=='POST'||req.url!=='/exchange'||!challenges.delete(nonce))return reject()
      let text=''
      for await(const part of req){text+=part;if(text.length>8192)return reject()}
      if(!timingSafeEqual(Buffer.from(signAgent(nonce,text)),Buffer.from(req.headers.signature||'')))return reject()
      const message=JSON.parse(text)
      if(message.action==='video')return await desktopFeed(res,message.low,()=>exchange({action:'active'}))
      if(!['frame','input'].includes(message.action))return reject()
      res.end(JSON.stringify(await exchange(message)))
    }catch{res.writeHead(503).end()}
  }).listen(5191,'127.0.0.1')
}
export async function exchangeAgent(message,signal){
  try{
    const options={signal:AbortSignal.timeout(8000),redirect:'error'}
    const greeting=await (await fetch(url+'challenge',options)).text()
    const nonce=greeting.slice(0,64)
    if(!/^[a-f0-9]{64}$/.test(nonce)||greeting!==nonce+signAgent(nonce,'hello'))throw Error()
    const body=JSON.stringify(message)
    if(message.action==='video')return fetch(url+'exchange',{...options,signal,method:'POST',body,headers:{nonce,signature:signAgent(nonce,body)}})
    return await (await fetch(url+'exchange',{...options,method:'POST',body,headers:{nonce,signature:signAgent(nonce,body)}})).json()
  }catch{throw Error('Для рабочего стола нужен вход владельца в Windows и запущенный агент HyperPanel.')}
}
