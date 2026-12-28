import {spawn} from 'node:child_process'
import {createHmac, randomBytes, timingSafeEqual} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {createInterface} from 'node:readline'
import {fileURLToPath} from 'node:url'

const script = fileURLToPath(new URL('./scripts/host-desktop.ps1',import.meta.url))

export function hostDesktopToken(password) {
  return createHmac('sha256',password).update('HyperPanel host desktop adapter').digest('hex')
}

function authorizedAdapter() {
  try {
    const file = join(process.env.LOCALAPPDATA,'HyperPanel','lan','config.json')
    return Buffer.from(hostDesktopToken(JSON.parse(readFileSync(file,'utf8')).password))
  } catch { return null }
}

export const hostDesktopPath = path => path === '/host-desktop' || /^\/api\/host-desktop\/(?:stream|stream-low|consoleInput)$/.test(path)

import {exchangeAgent} from './session-agent.mjs'
export function workerLane() {
  if(process.env.HYPERPANEL_SERVICE==='1')return exchangeAgent
  let processRef, reader, idle, busy = false
  return async function exchange(request) {
    if (busy) throw new Error('Канал рабочего стола занят.')
    busy = true
    clearTimeout(idle)
    try {
      if (!processRef || processRef.exitCode !== null || processRef.killed) {
        processRef = spawn(process.env.HYPERPANEL_PWSH || 'pwsh.exe',
          ['-NoProfile','-NonInteractive','-File',script],{windowsHide:true,stdio:['pipe','pipe','ignore']})
        processRef.on('error',()=>{})
        processRef.stdin.on('error',()=>{})
        reader = createInterface({input:processRef.stdout})
      }
      const child = processRef
      const lines = reader
      const reply = await new Promise((resolve,reject)=>{
        const timeout = setTimeout(failed,6500)
        function finish() {
          clearTimeout(timeout)
          child.off('close',failed)
          lines.off('line',received)
        }
        function failed() {
          finish()
          child.kill()
          reject(new Error('Рабочий стол сервера не отвечает.'))
        }
        function received(line) { finish(); resolve(line) }
        child.once('close',failed)
        lines.once('line',received)
        child.stdin.write(JSON.stringify(request)+'\n', error => { if(error)failed() })
      })
      const result = JSON.parse(reply)
      if (!result.ok) throw new Error(result.error)
      return result
    } finally {
      busy = false
      idle = setTimeout(()=>processRef?.kill(),45000)
      idle.unref()
    }
  }
}

export function hostDesktop() {
  const secret = authorizedAdapter()
  const capture = workerLane()
  const inject = workerLane()
  let viewer
  return {
    authorized(req) {
      const supplied = req.headers['x-hyperpanel-host-desktop']
      return typeof supplied === 'string' && secret && supplied.length === secret.length &&
        timingSafeEqual(Buffer.from(supplied,'latin1'),secret)
    },
    attach(res,session) {
      if (viewer || !session) return null
      const ticket = randomBytes(24).toString('base64url')
      const owner = randomBytes(16).toString('hex')
      const current = viewer = {ticket,session,owner,held:false}
      res.once('close',()=>{
        if (viewer !== current) return
        viewer = undefined
        if (current.held) void inject({action:'input',owner,events:[{kind:'release'}]}).catch(()=>{})
      })
      return ticket
    },
    frame:(profile,reset) => capture({action:'frame',profile,reset}),
    input(ticket,session,events) {
      if (!viewer || ticket !== viewer.ticket || session !== viewer.session) throw new Error('Подключи экран сервера заново.')
      const current = viewer
      if (events.some(e=>e.kind==='down')) current.held=true
      return inject({action:'input',owner:current.owner,events}).then(result=>{
        for(const e of events){
          if(e.kind==='down') current.held=true
          if(e.kind==='up'||e.kind==='release') current.held=false
        }
        return result
      })
    }
  }
}

