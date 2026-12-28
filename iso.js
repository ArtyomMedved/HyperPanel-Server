'use strict'
const isoTransferPanel = (() => {
  let panel, changed
  let fileTransfer, linkTransfer

  function element(parent, tag, text='', className='') {
    const node=document.createElement(tag)
    node.textContent=text
    node.className=className
    parent.append(node)
    return node
  }
  const format = bytes => (bytes/2**20).toLocaleString('ru',{maximumFractionDigits:1}) + ' МиБ'
  const wait = () => new Promise(resolve => setTimeout(resolve,900))
  const library = '/api/iso'

  async function api(path, {body, type, signal}={}) {
    const response=await fetch(library + path,{
      method:body===undefined?'GET':'POST',
      headers:{'X-HyperPanel':'1', ...(type?{'Content-Type':type}:{})},
      body, signal
    })
    let job
    try { job=await response.json() }
    catch { throw Error('Не удалось получить ответ HyperPanel.') }
    if (!response.ok) {
      const error=Error(job.error || 'Операция не выполнена.')
      error.status=response.status
      throw error
    }
    return job
  }
  const json = (body,signal) => ({body:JSON.stringify(body),type:'application/json',signal})
  const keyFor = file => 'hyperpanel.iso:' + JSON.stringify([file.name,file.size,file.lastModified])
  function remember(key,value) {
    try {
      if (value) localStorage.setItem(key,value)
      else localStorage.removeItem(key)
    } catch { /* The current session can still transfer files. */ }
  }
  function lookup(key) {
    try { return localStorage.getItem(key) }
    catch { return null }
  }
  function view(card) {
    const progress=element(card,'progress','','iso-progress')
    progress.hidden=true
    progress.setAttribute('aria-label','Ход передачи ISO')
    const message=element(card,'p','','status muted')
    message.setAttribute('role','status')
    const checksum=element(card,'code','','iso-digest')
    checksum.hidden=true
    function update(job) {
      progress.hidden=false
      if(job.size){
        progress.max=job.size
        progress.value=Math.min(job.offset||0,job.size)
      } else {
        progress.removeAttribute('value')
      }
      const prefix=job.status==='verifying' ? 'Проверяем ISO и считаем SHA‑256' : job.name
      notice(prefix+' · '+format(job.offset||0)+(job.size?' из '+format(job.size):''))
    }
    function notice(text,error=false) {
      message.textContent=text
      message.classList.toggle('warning',error)
    }
    function done(job) {
      progress.hidden=true
      notice('Добавлен в библиотеку · '+job.name)
      checksum.textContent='SHA‑256 '+job.sha256
      checksum.hidden=false
      changed?.()
    }
    return {update,notice,done,reset:()=>{
      progress.hidden=true
      checksum.hidden=true
    }}
  }

  async function monitor(url, output, signal) {
    for (;;) {
      if (signal?.aborted) throw signal.reason
      const job=await api(url,{signal})
      if(job.status==='error') throw Error(job.error)
      if(job.status==='done')return job
      output.update(job)
      await wait()
    }
  }

  function fileCard(parent) {
    const card=element(parent,'article','','card')
    element(card,'h2','Загрузить с устройства')
    const drop=element(card,'label','','iso-drop')
    element(drop,'span','Перетащи ISO сюда или выбери файл')
    const choose=element(drop,'input')
    Object.assign(choose,{type:'file',accept:'.iso'})
    choose.setAttribute('aria-label','Выбрать ISO')
    element(card,'p','Для докачки после паузы выбери тот же файл.','muted')
    const pause=element(card,'button','Пауза')
    pause.type='button'
    pause.hidden=true
    pause.onclick=()=>fileTransfer?.abort()
    const discard=element(card,'button','Удалить черновик')
    discard.type='button'
    discard.hidden=true
    let resumable
    const output=view(card)
    discard.onclick=async()=>{
      if(!resumable || fileTransfer || !await window.confirmPanelAction('Удалить неполный ISO в библиотеке?') || fileTransfer)return
      discard.disabled=true
      try{
        await api('/uploads/'+resumable.id+'/discard',json({}))
        remember(resumable.key,null)
        resumable=undefined
        discard.hidden=true
        output.reset()
        output.notice('Черновик удалён.')
      }catch(error){output.notice(error.message,true)}
      finally{discard.disabled=false}
    }
    const begin = async file => {
      if (!file || fileTransfer) return
      output.reset()
      const controller=new AbortController()
      fileTransfer=controller
      const {signal}=controller
      const key=keyFor(file)
      pause.hidden=false
      discard.hidden=true
      resumable=undefined
      choose.disabled=true
      let job
      try {
        const previous=lookup(key)
        if(previous){
          try { job=await api('/uploads/'+previous,{signal}) }
          catch(error){ if(error.status!==404)throw error }
        }
        if(job?.status==='done') {remember(key,null);output.done(job);return}
        if(!job)job=await api('/uploads',json({name:file.name,size:file.size},signal))
        remember(key,job.id)
        resumable={id:job.id,key}
        const path='/uploads/'+job.id
        while(job.offset<file.size){
          output.update(job)
          const block=file.slice(job.offset,job.offset+job.chunkSize)
          job=await api(path+'/'+job.offset,{body:block,type:'application/octet-stream',signal})
        }
        await api(path+'/finish',json({},signal))
        const complete=await monitor(path,output,signal)
        remember(key,null)
        resumable=undefined
        output.done(complete)
      } catch(error) {
        output.notice(signal.aborted?'Пауза. Выбери тот же файл, чтобы продолжить.':error.message,!signal.aborted)
      } finally {
        choose.disabled=false
        choose.value=''
        fileTransfer=undefined
        pause.hidden=true
        discard.hidden=!resumable
      }
    }
    choose.onchange=()=>begin(choose.files[0])
    drop.ondragover=event=>{event.preventDefault();drop.classList.add('receiving')}
    drop.ondragleave=()=>drop.classList.remove('receiving')
    drop.ondrop=event=>{
      event.preventDefault()
      drop.classList.remove('receiving')
      if (event.dataTransfer.files.length!==1) {
        if(!fileTransfer)output.notice('Выбери один ISO-файл.',true)
        return
      }
      begin(event.dataTransfer.files[0])
    }
  }

  function linkCard(parent) {
    const card=element(parent,'article','','card')
    element(card,'h2','Скачать по ссылке')
    const form=element(card,'form','','form')
    const url=element(element(form,'label','Прямая HTTPS-ссылка'),'input')
    Object.assign(url,{type:'url',required:true,maxLength:3000,placeholder:'https://example.org/system.iso'})
    const name=element(element(form,'label','Имя файла, если его нет в ссылке'),'input')
    Object.assign(name,{maxLength:180,placeholder:'system.iso'})
    const start=element(form,'button','Скачать на сервере','primary')
    start.type='submit'
    const output=view(card)
    const monitorKey='hyperpanel.iso.active-download'
    async function watch(id) {
      remember(monitorKey,id)
      output.done(await monitor('/downloads/'+id,output))
      remember(monitorKey,null)
    }
    form.onsubmit=async event=>{
      event.preventDefault()
      if(linkTransfer)return
      linkTransfer=true
      start.disabled=true
      output.reset()
      output.notice('Подключаемся к источнику…')
      try {
        const job=await api('/downloads',json({url:url.value.trim(),name:name.value.trim()}))
        await watch(job.id)
        form.reset()
      } catch(error) {
        remember(monitorKey,null)
        output.notice(error.message,true)
      } finally { linkTransfer=false;start.disabled=false }
    }
    const previous=lookup(monitorKey)
    if(previous){
      linkTransfer=true
      start.disabled=true
      watch(previous).catch(error=>{
        remember(monitorKey,null)
        output.notice(error.message,true)
      }).finally(()=>{linkTransfer=false;start.disabled=false})
    }
  }

  return function mount(onChange) {
    changed=onChange
    if(!panel){
      panel=document.createElement('section')
      panel.setAttribute('aria-label','Добавить образ ISO')
      panel.className='grid iso-transfers'
      fileCard(panel)
      linkCard(panel)
    }
    return panel
  }
})()
