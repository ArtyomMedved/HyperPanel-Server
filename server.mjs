import {negotiate} from './rtc.mjs'
import {createServer} from 'node:http'
import {createConnection} from 'node:net'
import {readFileSync} from 'node:fs'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
import {once} from 'node:events'
import {setTimeout as delay} from 'node:timers/promises'
import {isoApi} from './iso-library.mjs'
import {guestConnections} from './guest-connection.mjs'
import {activityOutcomes, openActivity} from './activity.mjs'
import {hostDesktop, hostDesktopPath} from './host-desktop.mjs'
import {backendAuth} from './backend-auth.mjs'

const address = '127.0.0.1:5187'
const origin = 'http://' + address
const script = fileURLToPath(new URL('./scripts/status.ps1', import.meta.url))
const page = readFileSync(new URL('./index.html', import.meta.url))
const consolePage = readFileSync(new URL('./console.html', import.meta.url))
const desktopPage = consolePage.toString().replace('<body>','<body data-console="host">')
const desktop = hostDesktop()
const authenticate = backendAuth()
const metricsScript = fileURLToPath(new URL('./scripts/host-metrics.ps1', import.meta.url))
const consoleScript = readFileSync(new URL('./console.js', import.meta.url))
const vmPage = readFileSync(new URL('./vm.html', import.meta.url))
const vmScript = readFileSync(new URL('./vm.js', import.meta.url))
const panelScript = readFileSync(new URL('./panel.js', import.meta.url))
const panelStyle = readFileSync(new URL('./panel.css', import.meta.url))
const isoScript = readFileSync(new URL('./iso.js', import.meta.url))
const panelRoutes = new Set(['/', '/vms', '/vms/new', '/archives','/history', '/storage', '/network', '/connections', '/activity', '/app'])
const appAssets = new Map([
  ['app.webmanifest','application/manifest+json'],
  ['app.js','text/javascript'],
  ['host-monitor.js','text/javascript'],
  ['app-worker.js','text/javascript'],
  ['app-icon-192.png','image/png'],
  ['app-icon-512.png','image/png']
].map(([file,type])=>['/'+file,{type,body:readFileSync(new URL('./'+file,import.meta.url))}]))
const pipeName = process.env.HYPERPANEL_PIPE
const framePipe = process.env.HYPERPANEL_FRAME_PIPE
const run = promisify(execFile)
const guid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
let activity
try { activity = openActivity(process.env.LOCALAPPDATA) }
catch { console.error('Не удалось открыть журнал операций HyperPanel.') }
const vmNames = new Map()
let pending, last, expires = 0
let metricsPending, metricsLast, metricsExpire = 0
const controlLane = {tail:Promise.resolve(),queued:0}
const frameLane = {tail:Promise.resolve(),queued:0}
let streams = 0
const frameJobs = new Map()

class WorkerError extends Error {}
class WorkerConnectError extends Error {}

function workerExchange(request, targetPipe) {
  return new Promise((resolve, reject) => {
    const socket = createConnection('\\\\.\\pipe\\' + targetPipe)
    let reply = ''
    let sent = false
    const failed = error => reject(sent ? error : new WorkerConnectError(error.message))
    const timeout = () => socket.destroy(new Error('Истекло время ожидания Hyper‑V.'))
    socket.setEncoding('utf8')
    socket.setTimeout(1000, timeout)
    socket.on('error', failed)
    socket.on('close', () => failed(new Error('Процесс Hyper‑V закрыл соединение.')))
    socket.on('data', chunk => {
      if (!sent) {
        if (!chunk.startsWith('R')) return socket.destroy(new Error('Рабочий процесс Hyper‑V не готов.'))
        chunk = chunk.slice(1)
        sent = true
        socket.setTimeout(60_000)
        socket.write(JSON.stringify(request) + '\n')
      }
      reply += chunk
      if (reply.length > 4 * 1024 * 1024) return socket.destroy(new Error('Ответ Hyper‑V слишком большой.'))
      const lineEnd = reply.indexOf('\n')
      if (lineEnd < 0) return
      try {
        const response = JSON.parse(reply.slice(0, lineEnd))
        if (response.ok) resolve(response.data)
        else reject(new WorkerError(response.error))
      } catch (error) {
        reject(error)
      } finally {
        socket.destroy()
      }
    })
  })
}

function worker(request) {
  if (!pipeName) return Promise.reject(new Error('Процесс Hyper‑V не запущен.'))
  const capture = framePipe && ['frame','streamFrame'].includes(request.action)
  const lane = capture ? frameLane : controlLane
  if (lane.queued >= 12) return Promise.reject(new Error('Hyper‑V занят. Повтори запрос позже.'))
  lane.queued++
  const result = lane.tail.then(async () => {
    for (let attempt = 0; ; attempt++) {
      try { return await workerExchange(request, capture ? framePipe : pipeName) }
      catch (error) {
        if (!(error instanceof WorkerConnectError) || attempt >= 2) throw error
        await delay(10)
      }
    }
  }).finally(() => { lane.queued-- })
  lane.tail = result.catch(() => {})
  return result
}

function rememberVm(id,name) {
  if (!guid.test(id) || typeof name !== 'string') return
  const key = id.toLowerCase()
  vmNames.delete(key)
  vmNames.set(key,name.slice(0,100))
  if (vmNames.size > 512) vmNames.delete(vmNames.keys().next().value)
}

async function change(request) {
  if (request.action === 'consoleInput') return worker(request)
  const vm = request.id?.toLowerCase()
  let event
  try { event = activity?.begin({action:request.action,vm,name:vmNames.get(vm)}) }
  catch { console.error('Не удалось записать начало операции HyperPanel.') }
  let outcome = 'unknown'
  let target
  try {
    const result = await worker(request)
    outcome = 'ok'
    if (request.action === 'create' && result[0]) {
      const {Id,Name} = result[0]
      rememberVm(Id,Name)
      if (guid.test(Id)) target = {vm:Id.toLowerCase(),name:vmNames.get(Id.toLowerCase())}
    }
    if (['remove','purge'].includes(request.action)) vmNames.delete(vm)
    if (['purge','cleanup','remove','create'].includes(request.action)) expires=0
    return result
  } catch (error) {
    if (error instanceof WorkerError) outcome = 'failed'
    throw error
  } finally {
    if (event !== undefined) {
      try { activity.finish(event,outcome,target) }
      catch { console.error('Не удалось записать результат операции HyperPanel.') }
    }
  }
}

async function snapshot() {
  if (Date.now() < expires) return last
  if (!pending) {
    pending = run(process.env.HYPERPANEL_PWSH || 'pwsh.exe',
      ['-NoProfile', '-NonInteractive', '-File', script], {windowsHide: true, timeout: 12_000})
      .then(({stdout}) => {
        last = JSON.parse(stdout)
        expires = Date.now() + 5000
        return last
      }).finally(() => { pending = null })
  }
  return pending
}

async function hostMetrics() {
  if (performance.now() < metricsExpire) return metricsLast
  if (!metricsPending) {
    metricsPending = run(process.env.HYPERPANEL_PWSH || 'pwsh.exe',
      ['-NoProfile','-NonInteractive','-File',metricsScript],
      {windowsHide:true,timeout:12000,maxBuffer:256*1024}).then(({stdout})=>{
        metricsLast = JSON.parse(stdout)
        metricsExpire = performance.now()+3000
        return metricsLast
      }).finally(()=>{metricsPending=undefined})
  }
  return metricsPending
}

async function readJson(req, limit = 1024) {
  if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] || '')) throw new Error()
  let text = ''
  req.setEncoding('utf8')
  for await (const chunk of req) {
    text += chunk
    if (text.length > limit) throw new Error('Запрос превышает допустимый размер.')
  }
  const value = JSON.parse(text)
  if (!value || Array.isArray(value) || typeof value !== 'object') throw new Error()
  return value
}

function hostInputEvent(event) {
  const {kind,x,y}=event
  if(kind==='hold'||kind==='release')return {kind}
  if(['down','drag','up'].includes(kind))return {...inputEvent({kind:'move',x,y}),kind}
  return inputEvent(event)
}

function inputEvent(event) {
  const {kind,key,mods=[],x,y,button,delta} = event
  if(kind==='cad')return {kind}
  if(kind==='key' && Number.isInteger(key) && key>=8 && key<=254 &&
    Array.isArray(mods) && mods.length<=3 && mods.every(mod=>[16,17,18].includes(mod)))return {kind,key,mods}
  if(!['move','click','scroll'].includes(kind) || ![x,y].every(value=>Number.isFinite(value)&&value>=0&&value<=1)) throw new Error()
  if(kind==='click' && ![1,2,3].includes(button)) throw new Error()
  if(kind==='scroll' && ![-120,120].includes(delta)) throw new Error()
  return {kind,x:Math.round(x*10000)/10000,y:Math.round(y*10000)/10000,button:kind==='click'?button:undefined,delta:kind==='scroll'?delta:undefined}
}

const desktopKeys = new Set([8,9,13,20,27,32,33,34,35,36,37,38,39,40,45,46,106,107,109,110,111,186,187,188,189,190,191,192,219,220,221,222,226])
for (const [first,last] of [[48,57],[65,90],[96,105],[112,123]]) {
  for (let key=first;key<=last;key++) desktopKeys.add(key)
}

function streamPacket(id, profile) {
  const key = id + '/' + profile
  if (!frameJobs.has(key)) {
    const job = worker({id, action: 'streamFrame', profile}).then(([frame]) => jpegPacket(frame.image))
      .finally(() => frameJobs.delete(key))
    frameJobs.set(key, job)
  }
  return frameJobs.get(key)
}

function jpegPacket(image) {
  const jpeg = Buffer.from(image, 'base64')
  if (!jpeg.length || jpeg.length > 1024 * 1024) throw new Error('Некорректный кадр.')
  const packet = Buffer.allocUnsafe(4 + jpeg.length)
  packet.writeUInt32BE(jpeg.length)
  jpeg.copy(packet, 4)
  return packet
}

function desktopPacket(patch,cursor) {
  const image = patch ? Buffer.from(patch.image,'base64') : Buffer.alloc(0)
  const packet = Buffer.alloc(20+image.length)
  packet.writeUInt32BE(packet.length-4)
  if (patch) {
    for (const [i,key] of ['width','height','x','y','w','h'].entries()) packet.writeUInt16BE(patch[key],4+2*i)
    image.copy(packet,20)
  }
  packet.writeUInt16BE(cursor[0],16)
  packet.writeUInt16BE(cursor[1],18)
  return packet
}

async function streamConsole(res, getPacket, {fps=24, headers={}, maxBytesPerSecond} = {}) {
  const disconnect = new AbortController()
  res.once('close', () => disconnect.abort())
  const {signal} = disconnect
  let lastFrame, lastSent = 0
  streams++
  try {
    while (!signal.aborted) {
      const started = performance.now()
      const packet = await getPacket()
      if (signal.aborted) break
      if (!res.headersSent) {
        res.writeHead(200, {'Content-Type': 'application/octet-stream', 'X-Accel-Buffering': 'no', ...headers})
        res.flushHeaders()
      }
      const duplicate = lastFrame?.equals(packet) && started-lastSent < 1000
      let interval = 1000 / fps
      if (!duplicate) {
        if (!res.write(packet)) await once(res, 'drain', {signal})
        {
          lastFrame = packet
          lastSent = started
          if(maxBytesPerSecond) interval = Math.max(interval,packet.length * 1000 / maxBytesPerSecond)
        }
      }
      const wait = interval - (performance.now() - started)
      if (wait > 0) await delay(Math.ceil(wait), undefined, {signal})
    }
  } catch (error) {
    if (!signal.aborted && !res.headersSent) {
      res.writeHead(error instanceof WorkerError ? 409 : 503, {'Content-Type': 'application/json; charset=utf-8'})
      res.end(JSON.stringify({error: error.message}))
    }
  } finally {
    streams--
    if (!res.destroyed && !res.writableEnded) res.end()
  }
}

import {dailyBackup} from './schedule.mjs'
const daily=dailyBackup(source=>change({action:'archive',settings:{mode:'backup',source,name:''}}))
setInterval(()=>daily.tick().catch(console.error),30000).unref()
import {history,powerQueue} from './monitoring.mjs'
let records
try{
  records=history()
  const collect=()=>hostMetrics().then(records.add).catch(e=>console.error('История нагрузки',e.message))
  setInterval(collect,60000).unref()
  collect()
}catch(e){console.error(e.message)}
const power=powerQueue(action=>change({action:action==='restart'?'restartHost':'shutdownHost'}))
const server = createServer({requestTimeout: 120_000}, async (req, res) => {
  res.setHeader('Cache-Control', 'no-store')
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin')
  res.setHeader('X-Content-Type-Options', 'nosniff')
  res.setHeader('Content-Security-Policy', "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' blob:; connect-src 'self'; manifest-src 'self'; worker-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
  function send(code, body = '', type = 'text/plain') {
    res.writeHead(code, {'Content-Type': type.startsWith('image/') ? type : type + '; charset=utf-8'})
    res.end(body)
  }
  const json = (code, value) => send(code, JSON.stringify(value), 'application/json')
  if (req.headers.host !== address || (req.headers.origin && req.headers.origin !== origin)) return send(403)
  if (!authenticate(req)) {
    res.setHeader('WWW-Authenticate','Basic realm="HyperPanel", charset="UTF-8"')
    return send(401)
  }
  if(req.url==='/api/rtc'){
    if(req.method!=='POST'||req.headers.origin!==origin||!desktop.authorized(req)||req.headers['x-hyperpanel']!=='1')return send(403)
    let settings
    try{settings=await readJson(req,32768)}catch{return send(400)}
    const target=settings.target
    if(target==='host'){
      const ticket=desktop.attach(res,req.headers['x-hyperpanel-control-session'])
      if(!ticket)return send(409)
      const session=req.headers['x-hyperpanel-control-session']
      return negotiate(res,settings,null,ticket,raw=>{
        const event=hostInputEvent(raw)
        if(event.kind==='cad'||(event.kind==='key'&&!desktopKeys.has(event.key)))throw Error('Недопустимая клавиша')
        return desktop.input(ticket,session,[event])
      })
    }
    if(typeof target!=='string'||!guid.test(target))return send(400)
    return negotiate(res,settings,target,null,raw=>worker({action:'consoleInput',id:target,events:[inputEvent(raw)]}))
  }
  if (hostDesktopPath(req.url)) {
    if (!desktop.authorized(req)) return send(403)
    if (req.method === 'GET' && req.url === '/host-desktop') return send(200,desktopPage,'text/html')
    if (req.headers['x-hyperpanel'] !== '1') return send(403)
    if (req.method === 'GET' && req.url.startsWith('/api/host-desktop/stream')) {
      const ticket = desktop.attach(res,req.headers['x-hyperpanel-control-session'])
      if (!ticket) return json(409,{error:'Рабочий стол сервера уже открыт в другом окне.'})
      const profile = req.url.endsWith('-low') ? 'economy' : 'normal'
      let initial = true
      return streamConsole(res, async()=>{
        const {patch,cursor} = await desktop.frame(profile,initial)
        initial = false
        return desktopPacket(patch,cursor)
      }, {
        fps:profile === 'economy' ? 20 : 15,
        maxBytesPerSecond:profile === 'economy' ? 360_000 : 720_000,
        headers:{'X-HyperPanel-View':ticket}
      })
    }
    if (req.method !== 'POST' || req.url !== '/api/host-desktop/consoleInput') return send(405)
    if (req.headers.origin !== origin) return send(403)
    let payload, events
    try {
      payload = await readJson(req,2048)
      if (!Array.isArray(payload.events) || !payload.events.length || payload.events.length > 8) throw new Error()
      events = payload.events.map(hostInputEvent)
      if (events.some(event=>event.kind === 'cad' || (event.kind === 'key' && !desktopKeys.has(event.key)))) throw new Error()
    } catch { return json(400,{error:'Некорректное событие ввода сервера.'}) }
    try { return json(200,await desktop.input(payload.ticket,req.headers['x-hyperpanel-control-session'],events)) }
    catch (error) { return json(409,{error:error.message}) }
  }
  if (req.method === 'GET' && appAssets.has(req.url)) {
    const asset = appAssets.get(req.url)
    return send(200,asset.body,asset.type)
  }
  if (req.method === 'GET' && panelRoutes.has(req.url.split('?')[0])) return send(200, page, 'text/html')
  if (req.method === 'GET' && req.url === '/panel.js') return send(200, panelScript, 'text/javascript')
  if (req.method === 'GET' && req.url === '/panel.css') return send(200, panelStyle, 'text/css')
  if (req.method === 'GET' && req.url === '/iso.js') return send(200, isoScript, 'text/javascript')
  if (req.method === 'GET' && req.url.split('?')[0] === '/console') return send(200, consolePage, 'text/html')
  if (req.method === 'GET' && req.url === '/console.js') return send(200, consoleScript, 'text/javascript')
  if (req.method === 'GET' && req.url.split('?')[0] === '/vm') return send(200, vmPage, 'text/html')
  if (req.method === 'GET' && req.url === '/vm.js') return send(200, vmScript, 'text/javascript')
  if (req.headers['x-hyperpanel'] !== '1') return send(403)
  if(req.url.startsWith('/api/host/history?')&&req.method==='GET'){
    try{return json(200,records.list(Number(new URL(req.url,origin).searchParams.get('hours'))))}
    catch{return json(400,{error:'История за этот период недоступна.'})}
  }
  if(req.url==='/api/host/power'){
    if(!desktop.authorized(req))return json(403,{error:'Требуется доступ владельца через Tailscale.'})
    if(req.method==='GET')return json(200,power.status())
    if(req.method!=='POST'||req.headers.origin!==origin)return send(403)
    try{
      const {action,confirmation}=await readJson(req)
      return json(200,power.request(action,confirmation))
    }catch(error){return json(409,{error:error.message})}
  }
  if(req.url==='/api/archives'){
    try{
      if(req.method==='GET')return json(200,{...(await worker({action:'archives'}))[0],daily:daily.get()})
      if(req.method!=='POST'||req.headers.origin!==origin)return send(403)
      const {mode,source,name}=await readJson(req)
      if(typeof source!=='string'||source.length>64||typeof mode!=='string'||mode.length>12||typeof name!=='string'||name.length>48)return json(400,{error:'Проверь параметры'})
      if(mode==='daily')return json(200,{daily:daily.save(source,Number(name))})
      return json(202,(await change({action:'archive',settings:{mode,source,name}}))[0])
    }catch(error){return json(409,{error:error.message})}
  }
  if (req.method === 'GET' && req.url === '/api/reachability') return send(204)
  if (req.method === 'GET' && req.url === '/api/host/metrics') {
    try { return json(200,await hostMetrics()) }
    catch { return json(503,{error:'Счётчики нагрузки сервера недоступны.'}) }
  }
  if (req.method === 'GET' && req.url.split('?')[0] === '/api/activity') {
    const params = new URLSearchParams(req.url.split('?')[1])
    const vm = params.get('vm')
    const outcome = params.get('outcome')
    const before = params.get('before')
    if ((vm && !guid.test(vm)) || (outcome && !activityOutcomes.includes(outcome)) ||
        (before && (!/^\d+$/.test(before) || !Number.isSafeInteger(Number(before)) || Number(before) < 1))) {
      return json(400,{error:'Некорректный фильтр журнала.'})
    }
    try { return json(200,activity.list({vm:vm?.toLowerCase(),outcome,before:Number(before)})) }
    catch { return json(503,{error:'Журнал операций недоступен.'}) }
  }
  if (req.url === '/api/iso/remove' || req.url === '/api/network/switches' || req.url === '/api/network/switches/remove') {
    const read = req.method === 'GET' && req.url === '/api/network/switches'
    if (!read && req.method !== 'POST') return send(405)
    if (!read && req.headers.origin !== origin) return send(403)
    try {
      const action = req.url === '/api/iso/remove' ? 'isoRemove' :
        req.url.endsWith('/remove') ? 'switchRemove' : read ? 'switches' : 'switchCreate'
      const settings = read ? undefined : await readJson(req)
      const result = await (read ? worker : change)({action,settings})
      expires = 0
      return json(200, result[0] || {})
    } catch (error) {
      return json(error instanceof WorkerError ? 409 : 400, {error:error.message || 'Запрос не выполнен.'})
    }
  }
  if (req.url.startsWith('/api/iso/')) {
    if (req.method !== 'GET' && req.headers.origin !== origin) return send(403)
    return isoApi(req, json, readJson, () => { expires = 0 })
  }

  if (req.url === '/api/status' && req.method === 'GET') {
    try {
      const status = {...await snapshot(), time: Date.now(), machines: null, vmError: null}
      try {
        const [inventory] = await worker({action: 'list'})
        status.machines = inventory.machines
        for (const vm of inventory.machines) rememberVm(vm.Id,vm.Name)
        status.switches = inventory.switches
        status.hostCpu = inventory.hostCpu
        status.hostMemoryMiB = inventory.hostMemoryMiB
        status.diskLimitGiB = inventory.diskLimitGiB
      } catch (error) {
        status.vmError = error.message
      }
      return json(200, status)
    } catch (error) {
      console.error(error.message)
      return json(503, {error: 'Не удалось прочитать состояние хоста.'})
    }
  }

  if (req.url === '/api/connections' && req.method === 'GET') {
    try {
      const listing = await worker({action:'connections'})
      const result = []
      for (let i=0;i<listing.length;i+=6) {
        result.push(...await Promise.all(listing.slice(i,i+6).map(guestConnections)))
      }
      return json(200, result)
    } catch (error) {
      return json(503, {error:error.message})
    }
  }

  if(req.url==='/api/leftovers' && req.method==='GET'){
    try {return json(200,(await worker({action:'leftovers'}))[0])}
    catch(error){return json(409,{error:error.message})}
  }
  const actionPath = /^\/api\/vms\/([^/]+)\/(purgePreview|purge|cleanup|attachDisk|enableTpm|start|shutdown|poweroff|pause|resume|remove|mountIso|ejectIso|frame|stream|stream-low|consoleInput|details|gpu|gpuQuota|gpuRemove|general|firmware|cpu|memory|network|vlan|addDisk|growDisk|checkpointMode|checkpoint|restoreCheckpoint|removeCheckpoint|connection|sshRelay|guestSetup|cloudInit)$/.exec(req.url)
  if (req.url !== '/api/vms' && !actionPath) return send(404)
  if (actionPath && !guid.test(actionPath[1])) return json(400, {error: 'Некорректный ID виртуальной машины.'})
  if (['stream', 'stream-low'].includes(actionPath?.[2])) {
    if (req.method !== 'GET') return send(405)
    if (streams >= 4) return json(503, {error: 'Уже открыто четыре потока консоли.'})
    const profile = actionPath[2] === 'stream-low' ? 'economy' : 'normal'
    return streamConsole(res,()=>streamPacket(actionPath[1],profile))
  }
  if (['details', 'gpu','purgePreview'].includes(actionPath?.[2])) {
    if (req.method !== 'GET') return send(405)
    try {
      const [[details], host] = await Promise.all([
        worker({id: actionPath[1], action: actionPath[2]}),
        actionPath[2] === 'details' ? snapshot().catch(() => null) : null
      ])
      if (details.machine) rememberVm(details.machine.Id,details.machine.Name)
      return json(200, host ? {...details, images: host.images || []} : details)
    } catch (error) {
      return json(error instanceof WorkerError ? 409 : 503, {error: error.message})
    }
  }
  if (actionPath?.[2] === 'frame') {
    if (req.method !== 'GET') return send(405)
    if (!guid.test(actionPath[1])) return json(400, {error: 'Некорректный ID виртуальной машины.'})
    try {
      const [{image}] = await worker({id: actionPath[1], action: 'frame'})
      res.writeHead(200, {'Content-Type': 'image/png'})
      return res.end(Buffer.from(image, 'base64'))
    } catch (error) {
      return json(error instanceof WorkerError ? 409 : 503, {error: error.message})
    }
  }
  if (actionPath?.[2] === 'connection') {
    if (req.method !== 'GET') return send(405)
    try {
      const lookup = {id:actionPath[1],action:'connection'}
      const [details] = await worker(lookup)
      const connection = await guestConnections(details)
      const servers = connection.addresses.filter(item => item.ssh)
      connection.sshRelay = connection.sshRelayAllowed && servers.some(item => item.verified)
      return json(200, connection)
    } catch (error) {
      return json(503, {error:error.message})
    }
  }
  if (req.method !== 'POST') return send(405)
  if (req.headers.origin !== origin) return send(403)

  let request
  if (actionPath) {
    const [, id, action] = actionPath
    if (!guid.test(id)) return json(400, {error: 'Некорректный ID виртуальной машины.'})
    request = {id, action}
    if (['attachDisk','general', 'firmware', 'cpu', 'memory', 'network', 'vlan', 'gpuQuota', 'addDisk', 'growDisk', 'checkpointMode', 'checkpoint', 'restoreCheckpoint', 'removeCheckpoint', 'sshRelay', 'guestSetup', 'cloudInit'].includes(action)) {
      try {
        request.settings = await readJson(req)
      } catch {
        return json(400, {error: 'Не удалось прочитать параметры.'})
      }
    }
    if (action==='purge'||action==='cleanup') {
      try {
        const {token}=await readJson(req)
        if(typeof token!=='string'||!/^[A-F0-9]{64}$/.test(token))throw Error()
        request.token=token
      }catch{return json(400,{error:'Сначала проверь список файлов.'})}
    }
    if (action === 'mountIso') {
      try {
        const {iso, secureBoot = 'keep'} = await readJson(req)
        if (typeof iso !== 'string' || iso.length > 200) throw new Error()
        if (!['keep', 'windows', 'uefi', 'off'].includes(secureBoot)) throw new Error()
        request.iso = iso
        request.secureBoot = secureBoot
      } catch {
        return json(400, {error: 'Выбери ISO из библиотеки.'})
      }
    }
    if (action === 'consoleInput') {
      try {
        const body = await readJson(req, 2048)
        const events = body.events ?? [body]
        if (!Array.isArray(events) || !events.length || events.length > 8) throw new Error()
        request.events = events.map(inputEvent)
      } catch {
        return json(400, {error: 'Некорректное событие консоли.'})
      }
    }
  } else {
    try {
      const {name, generation, memoryMiB, dynamicMemory, diskGiB, switchId, iso, secureBoot, cpuCount, cpuLimit, memoryMin, memoryMax, gpuQuota, guestAccess, checkpointType} = await readJson(req)
      if (typeof name !== 'string' || name.length < 1 || name.length > 48 || !Number.isInteger(memoryMiB)) throw new Error()
      if (diskGiB != null && !Number.isInteger(diskGiB)) throw new Error()
      if (switchId && (typeof switchId !== 'string' || !guid.test(switchId))) throw new Error()
      if (generation !== undefined && ![1, 2].includes(generation)) throw new Error()
      if (dynamicMemory !== undefined && typeof dynamicMemory !== 'boolean') throw new Error()
      if (iso && (typeof iso !== 'string' || iso.length > 200)) throw new Error()
      if (secureBoot !== undefined && !['keep','windows','uefi','off'].includes(secureBoot)) throw new Error()
      request = {action: 'create', name, generation, memoryMiB, dynamicMemory, diskGiB, switchId, iso, secureBoot, cpuCount, cpuLimit, memoryMin, memoryMax, gpuQuota, guestAccess, checkpointType}
    } catch {
      return json(400, {error: 'Проверь имя и объём памяти.'})
    }
  }
  try {
    return json(req.url === '/api/vms' ? 201 : 200, await change(request))
  } catch (error) {
    return json(error instanceof WorkerError ? 409 : 503, {error: error.message})
  }
})
server.listen(5187, '127.0.0.1', () => console.log(origin))
