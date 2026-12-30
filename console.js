'use strict'
const get = id => document.getElementById(id)
const host = document.body.dataset.console === 'host'
const query = new URLSearchParams(location.search)
const id = query.get('id')
const title = query.get('name')
const guid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
const display = get('display')
let image = get('frame')
const headers = {'X-HyperPanel': '1'}
const touchKeys = [...document.querySelectorAll('[data-key]')]
const buttons = [get('focus'), get('cad'), get('escape'), ...touchKeys]
const base = host ? '/api/host-desktop/' : '/api/vms/' + encodeURIComponent(id) + '/'
let imageUrl, connected = false, stream, retry, lastMove = 0
let control = false, ticket
let remotePointer
const pendingInput = []
let sending = false, inputTimer
let latestFrame, decoding = false, displayedFrames = 0, measuredAt = performance.now()

{
  const canvas = document.createElement('canvas')
  canvas.id = image.id
  canvas.hidden = true
  canvas.setAttribute('role','img')
  canvas.setAttribute('aria-label',host ? 'Основной экран сервера' : 'Экран ВМ')
  image.replaceWith(canvas)
  image = canvas
}
if(host){
  remotePointer = document.createElement('span')
  remotePointer.id = 'remote-pointer'
  remotePointer.hidden = true
  remotePointer.setAttribute('aria-hidden','true')
  display.append(remotePointer)
  document.title = 'Рабочий стол сервера · HyperPanel'
  get('context').textContent = 'Хост'
  document.querySelector('h1').textContent = 'Рабочий стол сервера'
  get('back').href = '/'
  get('back').title = 'Обзор хоста'
  get('back').setAttribute('aria-label','Обзор хоста')
  display.setAttribute('aria-label','Основной экран сервера')
  get('cad').hidden = true
  get('focus').querySelector('span').textContent = 'Управлять сервером'
}
else if (title) {
  const name = document.querySelector('h1')
  name.textContent = name.title = title
  document.title = title + ' · Консоль HyperPanel'
}

// Dock controls outside the frame so opening a shelf never obscures the guest.
const toggles = [...document.querySelectorAll('.toolbar [aria-controls]')]
function showShelf(active) {
  for (const toggle of toggles) {
    get(toggle.getAttribute('aria-controls')).hidden = toggle !== active
    toggle.setAttribute('aria-expanded', String(toggle === active))
  }
}
for (const toggle of toggles) {
  toggle.onclick = () => showShelf(toggle.getAttribute('aria-expanded') === 'true' ? null : toggle)
  get(toggle.getAttribute('aria-controls')).addEventListener('keydown', event => {
    if (event.key === 'Escape' && event.target.tagName !== 'SELECT') {
      showShelf(null)
      toggle.focus()
    }
  })
}
// Desktop clients collect the counters in a new row after the toolbar.
document.addEventListener('DOMContentLoaded', () => {
  const row = document.querySelector('.toolbar + .telemetry')
  if (row) document.querySelector('.diagnostics').append(row)
})

function inputAvailability() {
  for (const button of buttons) button.disabled = !connected || (host && !control && button !== get('focus'))
  if (host) {
    get('focus').setAttribute('aria-pressed',String(control))
    get('focus').querySelector('span').textContent = control ? 'Остановить управление' : 'Управлять сервером'
    if (connected) get('status').textContent = control ?
      'Управление активно. Shift+Esc отключает ввод.' : 'Только просмотр. Для ввода нажми «Управлять сервером».'
  }
}

let heldPointer, heartbeat
function finishDrag(event) {
  if (heldPointer == null || (event && event.pointerId !== heldPointer)) return
  const pointer = heldPointer
  heldPointer = undefined
  clearInterval(heartbeat)
  send(event?.type === 'pointerup' ? {kind:'up', ...position(event)} : {kind:'release'})
  if (image.hasPointerCapture(pointer)) image.releasePointerCapture(pointer)
}
function cancelPending() {
  finishDrag()
  const release = pendingInput.some(({event})=>['up','release'].includes(event.kind))
  pendingInput.length = 0
  if (release && ticket && !direct && connected && !stream?.signal.aborted) {
    pendingInput.push({event:{kind:'release'},time:performance.now()})
  }
}
function stopControl() {
  cancelPending()
  control = false
  inputAvailability()
}

const keyCodes = {
  Backspace:8, Tab:9, Enter:13, NumpadEnter:13, Escape:27, Space:32,
  PageUp:33, PageDown:34, End:35, Home:36, ArrowLeft:37, ArrowUp:38,
  ArrowRight:39, ArrowDown:40, Insert:45, Delete:46, CapsLock:20,
  Semicolon:186, Equal:187, Comma:188, Minus:189, Period:190, Slash:191,
  Backquote:192, BracketLeft:219, Backslash:220, BracketRight:221,
  Quote:222, IntlBackslash:226, NumpadMultiply:106, NumpadAdd:107,
  NumpadSubtract:109, NumpadDecimal:110, NumpadDivide:111
}

function virtualKey(code) {
  if (/^Key[A-Z]$/.test(code)) return code.charCodeAt(3)
  if (/^Digit[0-9]$/.test(code)) return code.charCodeAt(5)
  if (/^Numpad[0-9]$/.test(code)) return 96 + Number(code.at(-1))
  if (/^F(?:[1-9]|1[0-2])$/.test(code)) return 111 + Number(code.slice(1))
  return keyCodes[code]
}

let direct,sequence=0
function send(event, repeated = false) {
  if (!connected || (host && !control) || (repeated && pendingInput.length >= 4)) return
  if(stream?.signal.aborted)return
  const releasing = event.kind==='up'||event.kind==='release'
  if(direct){
    const channel=event.kind==='move'?direct.motion:direct.input
    if(channel.readyState!=='open'||(!releasing&&channel.bufferedAmount>4096)){
      if(event.kind!=='move')get('inputStatus').textContent='Канал ввода занят. Повтори действие.'
      return
    }
    try{channel.send(JSON.stringify({event,seq:++sequence}))}
    catch{get('inputStatus').textContent='Ввод не отправлен. Подключись заново.'}
    return
  }
  if (['move','drag'].includes(event.kind) && pendingInput.at(-1)?.event.kind === event.kind) pendingInput.pop()
  if (host && event.kind === 'click' && pendingInput.at(-1)?.event.kind === 'move') pendingInput.pop()
  if (!releasing && pendingInput.length >= 32) {
    get('inputStatus').textContent = 'Очередь ввода заполнена. Повтори последнюю команду.'
    return
  }
  pendingInput.push({event, repeated, time: performance.now()})
  if (!sending && !inputTimer) inputTimer = setTimeout(flushInput, 2)
}

async function flushInput() {
  inputTimer = undefined
  if (sending || !connected || (host && !control && pendingInput[0]?.event.kind!=='release')) return
  while (pendingInput.length && !['up','release'].includes(pendingInput[0].event.kind) && performance.now() - pendingInput[0].time > (host ? 3500 : 1200)) {
    const expired = pendingInput.shift()
    if (host && expired.event.kind === 'click') get('inputStatus').textContent = 'Клик слишком долго ждал отправки. Повтори его.'
  }
  const events = pendingInput.splice(0,8).map(item=>item.event)
  if (!events.length) return
  sending = true
  const click = host && events.some(event=>event.kind==='click')
  if (click) get('inputStatus').textContent = 'Отправляем клик…'
  try {
    const reply = await fetch(base + 'consoleInput', {
      method: 'POST',
      headers: {...headers, 'Content-Type': 'application/json'},
      body: JSON.stringify(host ? {events,ticket} : {events}),
      signal: AbortSignal.timeout(host ? 5000 : 2500)
    })
    if (!reply.ok) throw Error((await reply.json()).error || 'Ввод не принят.')
    if (click) get('inputStatus').textContent = 'Windows приняла клик.'
    else if (!host) get('inputStatus').textContent = ''
  } catch (error) {
    if (host) {
      for (let i=pendingInput.length-1;i>=0;i--) {
        if (pendingInput[i].event.kind==='move') pendingInput.splice(i,1)
      }
    } else pendingInput.length = 0
    get('inputStatus').textContent = error.message || 'Не удалось передать ввод.'
  } finally {
    sending = false
    if (pendingInput.length) inputTimer = setTimeout(flushInput, 0)
  }
}

async function showFrame(bytes, signal) {
  const nextUrl = URL.createObjectURL(new Blob([bytes], {type:'image/jpeg'}))
  const probe = new Image()
  probe.src = nextUrl
  try {
    await probe.decode()
    if (signal.aborted) return
    const previousUrl = imageUrl
    imageUrl = nextUrl
    const ratio = String(probe.naturalWidth / probe.naturalHeight)
    if (image.style.getPropertyValue('--screen-ratio') !== ratio) image.style.setProperty('--screen-ratio', ratio)
    image.width=probe.naturalWidth
    image.height=probe.naturalHeight
    image.getContext('2d',{alpha:false}).drawImage(probe,0,0)
    if (previousUrl) URL.revokeObjectURL(previousUrl)
    displayedFrames++
    const now = performance.now()
    if (now - measuredAt >= 2000) {
      get('fps').textContent = Math.round(displayedFrames * 1000 / (now - measuredAt)) + ' кадр/с'
      displayedFrames = 0
      measuredAt = now
    }
  } finally {
    if (imageUrl !== nextUrl) URL.revokeObjectURL(nextUrl)
  }
  showConnected(signal)
}

function showConnected(signal) {
  if (!connected && !signal.aborted) {
    frameArrived()
    connected = true
    image.hidden = false
    inputAvailability()
    if (!host) get('status').textContent = 'Нажми на экран для управления. Shift+Esc возвращает ввод браузеру.'
  }
}

async function showDesktopPacket(packet,signal) {
  if (packet.length < 16) throw Error('Некорректный кадр сервера. Обнови страницу.')
  const meta = new DataView(packet.buffer,packet.byteOffset,16)
  const cursorX = meta.getUint16(12), cursorY = meta.getUint16(14)
  remotePointer.hidden = cursorX === 65535 || cursorY === 65535 || !connected
  if (!remotePointer.hidden) {
    const screen = image.getBoundingClientRect(), container = display.getBoundingClientRect()
    remotePointer.style.left = (screen.left-container.left-display.clientLeft+cursorX*screen.width/65534)+'px'
    remotePointer.style.top = (screen.top-container.top-display.clientTop+cursorY*screen.height/65534)+'px'
  }
  if (packet.length === 16) return false
  const [width,height,x,y,w,h] = [0,2,4,6,8,10].map(i=>meta.getUint16(i))
  if (!width || !height || !w || !h || x+w>width || y+h>height) throw Error('Некорректная область кадра.')
  const source = URL.createObjectURL(new Blob([packet.subarray(16)],{type:'image/jpeg'}))
  try {
    const tile = new Image()
    tile.src = source
    await tile.decode()
    if (signal.aborted) return false
    if (image.width !== width || image.height !== height) {
      image.width = width
      image.height = height
      image.style.setProperty('--screen-ratio',String(width/height))
    }
    image.getContext('2d',{alpha:false}).drawImage(tile,x,y,w,h)
    showConnected(signal)
    return true
  } finally { URL.revokeObjectURL(source) }
}
async function offerFrame(bytes, signal) {
  latestFrame = {bytes,signal}
  if(decoding)return
  decoding = true
  try {
    while(latestFrame) {
      const current = latestFrame
      latestFrame = undefined
      if (!current.signal.aborted) {
        try { await showFrame(current.bytes,current.signal) }
        catch { /* Wait for the next complete JPEG. */ }
      }
    }
  } finally { decoding = false }
}

let fallback=false
let reconnecting=false
let startedAt
const startup=document.createElement('span')
startup.id='startup'
get('inputMode').after(startup)
const reconnect=get('reconnect')
function paused(){
  get('status').textContent='Просмотр приостановлен. Вернись в окно, чтобы продолжить.'
  display.dataset.state='paused'
}
function frameArrived(){
  if(startedAt==null)return
  startup.textContent='Первый кадр · '+((performance.now()-startedAt)/1000).toFixed(2).replace('.',',')+' с'
  startedAt=null
  display.dataset.state='live'
}

async function openRTC(controller,watch){
  const {signal}=controller
  const pc=new RTCPeerConnection({iceServers:[]})
  const video=document.createElement('video')
  video.muted=true
  video.playsInline=true
  video.autoplay=true
  let counter=0,at=performance.now(),stats,first=false,firstFrameShown=false
  const fail=()=>{if(signal.aborted)return;fallback=true;controller.abort('WebRTC недоступен. Переключение на HTTPS…')}
  const close=()=>{
    clearInterval(stats)
    pc.close()
    video.srcObject=null
  }
  signal.addEventListener('abort',close,{once:true})
  try{
    get('inputMode').textContent='Подключение ввода…'
    const input=pc.createDataChannel('input',{ordered:true})
    const motion=pc.createDataChannel('motion',{ordered:false,maxRetransmits:0})
    const channelTimeout=setTimeout(()=>{if(!signal.aborted&&!direct)fail()},4500)
    signal.addEventListener('abort',()=>clearTimeout(channelTimeout),{once:true})
    const ready=()=>{
      if(signal.aborted||input.readyState!=='open'||motion.readyState!=='open')return
      clearTimeout(channelTimeout)
      direct={input,motion}
      if(first)showConnected(signal)
      get('inputMode').textContent='Ввод · DataChannel'
    }
    input.onopen=motion.onopen=ready
    input.onclose=motion.onclose=()=>{
      if(signal.aborted||pc.signalingState==='closed')return
      direct=undefined
      fail()
    }
    pc.addTransceiver('video',{direction:'recvonly'})
    pc.onconnectionstatechange=()=>{if(pc.connectionState==='failed')fail()}
    pc.ontrack=({track,receiver})=>{
      try{if('jitterBufferTarget' in receiver)receiver.jitterBufferTarget=0}catch{}
      if(signal.aborted)return
      video.srcObject=new MediaStream([track])
      video.play().catch(fail)
    }
    function paint(now){
      if(signal.aborted)return
      if(video.videoWidth&&video.readyState>=2){
        if(!first||image.width!==video.videoWidth||image.height!==video.videoHeight){
          image.width=video.videoWidth
          image.height=video.videoHeight
          image.style.setProperty('--screen-ratio',String(image.width/image.height))
          if(!first)at=now
          first=true
        }
        image.getContext('2d',{alpha:false}).drawImage(video,0,0)
        if(!firstFrameShown){
          firstFrameShown=true
          frameArrived()
          image.hidden=false
          if(!direct)get('status').textContent='Видео подключено. Ожидание канала ввода…'
        }
        if(direct)showConnected(signal)
        watch()
        counter++
        if(now-at>=1000){
          get('fps').textContent='WebRTC · NVENC · '+Math.round(counter*1000/(now-at))+' кадр/с'
          counter=0;at=now
        }
      }
      video.requestVideoFrameCallback(paint)
    }
    const offer=await pc.createOffer()
    signal.throwIfAborted()
    await pc.setLocalDescription(offer)
    signal.throwIfAborted()
    const result=await fetch('/api/rtc',{method:'POST',headers:{...headers,'Content-Type':'application/json'},signal,
      body:JSON.stringify({target:host?'host':id,low:get('quality').value==='stream-low',type:offer.type,sdp:offer.sdp})})
    signal.throwIfAborted()
    if(!result.ok)throw Error('WebRTC')
    ticket=result.headers.get('X-HyperPanel-View')
    const reader=result.body.pipeThrough(new TextDecoderStream()).getReader()
    let line=''
    while(!line.includes('\n')){
      const part=await reader.read()
      if(part.done)throw Error('SDP')
      line+=part.value
    }
    signal.throwIfAborted()
    await pc.setRemoteDescription(JSON.parse(line.split('\n')[0]))
    signal.throwIfAborted()
    video.requestVideoFrameCallback(paint)
    stats=setInterval(async()=>{
      try{(await pc.getStats()).forEach(s=>{
        if(!signal.aborted&&s.type==='candidate-pair'&&s.nominated&&Number.isFinite(s.currentRoundTripTime))get('latency').textContent='RTT '+Math.round(s.currentRoundTripTime*1000)+' мс'
      })}catch{}
    },2000)
    line=line.slice(line.indexOf('\n')+1)
    while(!signal.aborted){
      const part=await reader.read()
      if(part.done)break
      line+=part.value
      const messages=line.split('\n')
      line=messages.pop()
      for(const value of messages){
        if(!value)continue
        const ack=JSON.parse(value)
        get('inputStatus').textContent=ack.error||('Принято · '+({key:'клавиша',click:'клик',down:'нажатие ЛКМ',up:'отпускание ЛКМ',release:'отпускание ЛКМ',scroll:'прокрутка',cad:'Ctrl+Alt+Del'}[ack.kind]||'ввод')+' №'+ack.seq)
      }
    }
  }finally{
    if(!signal.aborted)fail()
    signal.removeEventListener('abort',close)
  }
}
async function openStream() {
  if (stream) return
  if (document.hidden) { paused(); return }
  clearTimeout(retry)
  reconnecting=false
  startedAt ??= performance.now()
  startup.textContent=''
  display.dataset.state='connecting'
  const controller = new AbortController()
  stream = controller
  const {signal} = controller
  let watchdog, reader, pulse
  displayedFrames = 0
  measuredAt = performance.now()
  const rtc=!fallback&&get('transport').value==='auto'&&location.hostname.endsWith('.ts.net')&&window.RTCPeerConnection&&window.TextDecoderStream&&HTMLVideoElement.prototype.requestVideoFrameCallback
  const armWatchdog = (delay=8000) => {
    clearTimeout(watchdog)
    watchdog = setTimeout(() => {if(rtc)fallback=true;controller.abort('Нет кадров. Переподключение…')}, delay)
  }
  armWatchdog(rtc ? 3800 : 8000)
  try {
    if(rtc){
      get('status').textContent='Подключение WebRTC…'
      // WebKit can leave a signalling read or an RTC promise pending after abort.
      const cancelled = new Promise((_,reject) => {
        signal.addEventListener('abort',()=>reject(signal.reason),{once:true})
      })
      await Promise.race([openRTC(controller,armWatchdog),cancelled])
      throw Error('Канал WebRTC закрыт.')
    }
    get('status').textContent=fallback?'WebRTC недоступен. Подключение по HTTPS…':'Подключение по HTTPS…'
    get('inputMode').textContent='Ввод · HTTPS'
    const reply = await fetch(base + get('quality').value, {headers, signal})
    if (!reply.ok) throw Error((await reply.json()).error || 'Кадр недоступен.')
    if (host) {
      ticket = reply.headers.get('X-HyperPanel-View')
      if (!ticket) throw Error('Канал управления сервера недоступен.')
      const measure = async () => {
        const start = performance.now()
        try {
          const ping = await fetch('/api/reachability',{headers,cache:'no-store',
            signal:AbortSignal.any([signal,AbortSignal.timeout(3000)])})
          if (ping.status === 204 && !signal.aborted) get('latency').textContent = 'HTTPS '+Math.round(performance.now()-start)+' мс'
        } catch { if (!signal.aborted) get('latency').textContent = 'HTTPS: нет ответа' }
        finally { if (!signal.aborted) pulse=setTimeout(measure,5000) }
      }
      void measure()
    }
    reader = reply.body.getReader()
    signal.addEventListener('abort',()=>{void reader.cancel().catch(()=>{})},{once:true})
    const header = new Uint8Array(4)
    const length = new DataView(header.buffer)
    let offset = 0
    let packet = header
    while (!signal.aborted) {
      const {value, done} = await reader.read()
      signal.throwIfAborted()
      if (done) throw Error('Поток остановлен. Переподключение…')
      armWatchdog()
      for (let cursor = 0; cursor < value.length;) {
        const bytes = Math.min(value.length - cursor, packet.length - offset)
        packet.set(value.subarray(cursor, cursor + bytes), offset)
        cursor += bytes
        offset += bytes
        if (offset !== packet.length) continue
        offset = 0
        if (packet === header) {
          const size = length.getUint32(0)
          if (!size || size > 1024 * 1024) throw Error('Некорректный кадр.')
          packet = new Uint8Array(size)
        } else {
          if (host) {
            if (await showDesktopPacket(packet,signal)) displayedFrames++
            const now = performance.now()
            if (now-measuredAt >= 1800) {
              get('fps').textContent = displayedFrames ?
                Math.round(displayedFrames*1000/(now-measuredAt))+' обновл./с' : 'Экран без изменений'
              displayedFrames = 0
              measuredAt = now
            }
          } else void offerFrame(packet, signal)
          packet = header
        }
      }
    }
    signal.throwIfAborted()
  } catch (error) {
    if(rtc && !signal.aborted)fallback=true
    if(!signal.aborted)controller.abort(error.message || 'Соединение прервано.')
    connected = false
    direct = undefined
    image.hidden = true
    get('inputMode').textContent=''
    if (host) remotePointer.hidden = true
    ticket = undefined
    stopControl()
    get('fps').textContent = ''
    get('latency').textContent = ''
    if(document.hidden) paused()
    else {
      display.dataset.state='connecting'
      get('status').textContent=String(signal.reason)
    }
  } finally {
    clearTimeout(watchdog)
    clearTimeout(pulse)
    if (reader) reader.releaseLock()
    stream = undefined
    if (!document.hidden) retry = setTimeout(openStream, reconnecting || rtc ? 120 : host ? 1500 : 1000)
  }
}

display.addEventListener('keydown', event => {
  if (event.code === 'Escape' && event.shiftKey) {
    event.preventDefault()
    if (host) stopControl()
    display.blur()
    return
  }
  if (event.metaKey) return
  const key = virtualKey(event.code)
  if (!key || !connected || (host && !control)) return
  event.preventDefault()
  const mods = [event.shiftKey && 16, event.ctrlKey && 17, event.altKey && 18].filter(Boolean)
  send({kind: 'key', key, mods}, event.repeat)
})
display.addEventListener('keyup', event => {
  const key = virtualKey(event.code)
  if (!key || event.metaKey || !connected) return
  event.preventDefault()
  for (let i = pendingInput.length - 1; i >= 0; i--) {
    const item = pendingInput[i]
    if (item.repeated && item.event.kind === 'key' && item.event.key === key) pendingInput.splice(i, 1)
  }
})
display.addEventListener('blur',cancelPending)

function position(event) {
  const box = image.getBoundingClientRect()
  return {
    x: Math.max(0, Math.min(1, (event.clientX - box.left) / box.width)),
    y: Math.max(0, Math.min(1, (event.clientY - box.top) / box.height))
  }
}

image.addEventListener('pointerdown', event => {
  if (host && !event.isPrimary) return
  event.preventDefault()
  display.focus({preventScroll: true})
  const button = [1, 3, 2][event.button]
  if (host && button===1 && event.pointerType!=='touch' && control && connected) {
    image.setPointerCapture(event.pointerId)
    heldPointer = event.pointerId
    send({kind:'down', ...position(event)})
    heartbeat = setInterval(()=>send({kind:'hold'}),600)
  } else if (button) send({kind: 'click', button, ...position(event)})
})
if (host) {
  for (const type of ['pointerup','pointercancel','lostpointercapture']) image.addEventListener(type,finishDrag)
  window.addEventListener('pagehide',stopControl)
}
image.addEventListener('pointermove', event => {
  if (host && !event.isPrimary) return
  if (heldPointer != null && !(event.buttons & 1)) { finishDrag(event); return }
  if (document.activeElement !== display || pendingInput.length > 3 || performance.now() - lastMove < (direct?12:32)) return
  lastMove = performance.now()
  send({kind: heldPointer == null ? 'move' : 'drag', ...position(event)})
})
image.addEventListener('contextmenu', event => event.preventDefault())
image.addEventListener('wheel', event => {
  if (document.activeElement !== display || !event.deltaY) return
  event.preventDefault()
  send({kind: 'scroll', delta: event.deltaY > 0 ? -120 : 120, ...position(event)})
}, {passive: false})

get('focus').onclick = () => {
  if (host && control) { stopControl(); return }
  if (host) { control = true; inputAvailability() }
  display.focus()
}
get('cad').onclick = () => send({kind: 'cad'})
get('escape').onclick = () => send({kind: 'key', key: 27, mods: []})
for(const button of touchKeys) {
  button.onclick = () => send({kind:'key',key:virtualKey(button.dataset.key),mods:button.dataset.mod === 'ctrl' ? [17] : []})
}
if (document.fullscreenEnabled && display.requestFullscreen) {
  get('fullscreen').hidden = false
  get('fullscreen').onclick = async () => {
    try { await display.requestFullscreen(); display.focus() }
    catch (error) { get('inputStatus').textContent = error.message }
  }
}

if (host || guid.test(id || '')) {
  if (!host) {
    get('guest-access').href = '/vm?' + new URLSearchParams({id,section:'connection'})
    get('guest-access').hidden = false
  } else window.addEventListener('blur',stopControl)
  function restart(){
    fallback=false
    reconnecting=true
    startedAt=null
    clearTimeout(retry)
    stopControl()
    if (stream) stream.abort('Переподключение…')
    else openStream()
  }
  reconnect.onclick=get('transport').onchange=get('quality').onchange=restart
  function resume(){
    if(!document.hidden && (!stream || stream.signal.aborted))restart()
  }
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) { resume(); return }
    clearTimeout(retry)
    stopControl()
    stream?.abort('Консоль приостановлена.')
    paused()
  })
  window.addEventListener('pageshow',event=>{if(event.persisted)resume()})
  window.addEventListener('focus',resume)
  openStream()
} else {
  get('status').textContent = 'Виртуальная машина не указана.'
}
