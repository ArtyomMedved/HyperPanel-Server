'use strict';

(() => {
  const number = new Intl.NumberFormat('ru',{maximumFractionDigits:1})
  const nf = value => number.format(value)
  const gib = value => !Number.isFinite(value) ? '—' :
    value < 2**30 ? nf(value/2**20)+' МиБ' : nf(value/2**30)+' ГиБ'
  const rate = value => !Number.isFinite(value) ? '—' :
    value < 2**20 ? nf(value/1024)+' КиБ/с' : nf(value/2**20)+' МиБ/с'
  const percent = value => Number.isFinite(value) ? nf(value)+'%' : '—'
  let mounted

  function add(parent,tag,text='',className='') {
    const child = document.createElement(tag)
    child.textContent=text
    child.className=className
    parent.append(child)
    return child
  }
  function card(grid,title) {
    const section=add(grid,'article','','card')
    add(section,'h2',title)
    return section
  }
  function bar(box,label,value) {
    const line=add(box,'div','','load-row')
    add(line,'span',label)
    const progress=add(line,'progress')
    progress.max=100
    if (Number.isFinite(value)) progress.value=value
    else progress.hidden=true
    progress.setAttribute('aria-label',label)
    add(line,'span',percent(value))
  }
  function history(box,values,current,title,color) {
    values.push(Number.isFinite(current) ? current : null)
    if(values.length>30)values.shift()
    if(!values.some(Number.isFinite))return
    const canvas=add(box,'canvas','','load-history')
    canvas.width=480
    canvas.height=88
    canvas.setAttribute('aria-label',title+' · последние замеры, %')
    const ctx=canvas.getContext('2d')
    ctx.strokeStyle='#344659'
    ctx.beginPath()
    for (const y of [1,44,87]) { ctx.moveTo(0,y); ctx.lineTo(480,y) }
    ctx.stroke()
    ctx.strokeStyle=color
    ctx.lineWidth=2
    ctx.beginPath()
    for (const [i,value] of values.entries()) {
      if(value===null)continue
      const x=475-(values.length-i-1)*16
      const y=84-Math.min(100,Math.max(0,value))*.8
      if (i && values[i-1]!==null) ctx.lineTo(x,y)
      else ctx.moveTo(x,y)
      if(i===values.length-1){
        ctx.fillStyle=color
        ctx.fillRect(x-3,y-3,6,6)
      }
    }
    ctx.stroke()
  }

  window.mountHostMonitor = (parent,updateMemory,ramTotal) => {
    mounted?.abort()
    const lifetime = new AbortController()
    mounted = lifetime
    const status = add(parent,'p','Считываем нагрузку сервера…','muted')
    const grid = add(parent,'div','','grid host-monitor-grid')
    const processes=card(parent,'Процессы')
    processes.hidden=true
    const controls=add(processes,'div','','row')
    const label=add(controls,'label','Сортировка ')
    const order=add(label,'select')
    for (const [value,title] of [['cpu','CPU'],['memory','Память'],['io','Ввод и вывод']]) order.append(new Option(title,value))
    const count=add(controls,'span','','muted')
    const toggle=add(controls,'button')
    toggle.type='button'
    let expanded=false
    toggle.onclick=()=>{expanded=!expanded;drawProcesses()}
    const wrap=add(processes,'div','','table-wrap')
    const table=add(wrap,'table','','table')
    const head=add(add(table,'thead'),'tr')
    for (const title of ['Процесс','PID','CPU','Частная память','Ввод и вывод']) add(head,'th',title)
    const rows=add(table,'tbody')
    const trends={cpu:[],ram:[],gpu:[]}
    let latest, timer, sampling

    function drawProcesses() {
      rows.replaceChildren()
      const sorted=[...(latest?.processes || [])].sort((a,b)=>
        (b[order.value]??-1)-(a[order.value]??-1) || a.pid-b.pid)
      const visible=expanded ? sorted : sorted.slice(0,15)
      processes.hidden=!sorted.length
      count.textContent='Показано '+visible.length+' из '+sorted.length+' в замере'
      toggle.hidden=sorted.length<=15
      toggle.textContent=expanded?'Показать первые 15':'Показать все из замера'
      toggle.setAttribute('aria-expanded',String(expanded && !toggle.hidden))
      for(const proc of visible){
        const row=add(rows,'tr')
        for(const cell of [proc.name,String(proc.pid),percent(proc.cpu),gib(proc.memory),rate(proc.io)]) add(row,'td',cell)
      }
    }

    function render(data) {
      // Reject malformed samples before changing the last good dashboard.
      const record=value=>value!==null && typeof value==='object' && !Array.isArray(value)
      if(!Number.isFinite(data?.time) || !record(data.cpu) || !Array.isArray(data.cpu.logical) ||
         !record(data.memory) || !['disks','network','gpus','engines','processes'].every(key=>
           Array.isArray(data[key]) && data[key].every(record))) throw new Error('Invalid sample')
      const next=document.createDocumentFragment()
      const cpu=card(next,'Процессор')
      add(cpu,'div',percent(data.cpu.load),'metric')
      if (data.cpu.name) add(cpu,'p',data.cpu.name,'muted')
      if (data.cpu.threads) add(cpu,'p',data.cpu.cores+' ядер · '+data.cpu.threads+' потоков','muted')
      history(cpu,trends.cpu,data.cpu.load,'Процессор','#78e7d0')
      const logical=add(cpu,'div','','cpu-threads')
      for(const [i,value] of data.cpu.logical.entries()) bar(logical,'CPU '+i,value)

      const ram=card(next,'Память Windows')
      add(ram,'div',data.memory.available == null?'—':gib(data.memory.available)+' доступно','metric')
      const used = Number.isFinite(data.memory.available) && ramTotal > 0
        ? Math.max(0,100*(ramTotal-data.memory.available)/ramTotal) : null
      history(ram,trends.ram,used,'Занято памяти','#9caeff')
      if (used != null) {
        bar(ram,'Занято',used)
        add(ram,'p',gib(Math.max(0,ramTotal-data.memory.available))+' из '+gib(ramTotal),'muted')
      }
      const details=add(ram,'dl','','key-list')
      for (const [label,value] of [
        ['Выделено',data.memory.committed == null ? null : gib(data.memory.committed)+(data.memory.limit==null?'':' из '+gib(data.memory.limit))],
        ...[['Свободные страницы','free'],['Кэш ожидания','standby'],['Изменённые страницы','modified'],
          ['Системный кэш','cache'],['Выгружаемый пул','paged'],['Невыгружаемый пул','nonpaged']]
          .map(([label,key])=>[label,data.memory[key] == null ? null : gib(data.memory[key])]),
        ['Страниц/с · чтение / запись',data.memory.pagesIn == null || data.memory.pagesOut == null ? null : nf(data.memory.pagesIn)+' / '+nf(data.memory.pagesOut)]
      ]) {
        if (value == null) continue
        add(details,'dt',label); add(details,'dd',value)
      }
      const largest=data.processes.filter(item=>Number.isFinite(item.memory)).sort((a,b)=>b.memory-a.memory).slice(0,5)
      if (largest.length) {
        add(ram,'h3','Память процессов')
        const list=add(ram,'dl','','key-list')
        for (const proc of largest) { add(list,'dt',proc.name+' · '+proc.pid); add(list,'dd',gib(proc.memory)) }
      }

      const gpu=card(next,'Графика')
      if(data.gpus.length) add(gpu,'div',percent(data.gpus[0].load),'metric')
      history(gpu,trends.gpu,data.gpus[0]?.load,'Видеокарта','#f3be7d')
      if(!data.gpus.length) add(gpu,'p','Счётчики GPU недоступны.','muted')
      for(const item of data.gpus){
        add(gpu,'p',item.name)
        if(item.load != null) bar(gpu,'Загрузка GPU',item.load)
        if(item.temperature != null) add(gpu,'p','Температура '+nf(item.temperature)+' °C','muted')
        if(item.total) add(gpu,'p','VRAM '+gib(item.used)+' из '+gib(item.total),'muted')
      }
      for(const engine of data.engines.filter(item=>['3D','Copy','VideoDecode','VideoEncode','Compute'].includes(item.name))) bar(gpu,engine.name,engine.load)

      const disks=card(next,'Дисковая активность')
      if(!data.disks.length) add(disks,'p','Счётчики дисков недоступны.','muted')
      for(const disk of data.disks){
        bar(disks,disk.name,disk.load)
        add(disks,'p','Чтение '+rate(disk.read)+' · запись '+rate(disk.write),'muted')
      }

      const network=card(next,'Сеть')
      if(!data.network.length) add(network,'p','Счётчики сети недоступны.','muted')
      for(const adapter of data.network.filter((item,i)=>i<4 || item.received || item.sent)){
        add(network,'p',adapter.name)
        add(network,'p','↓ '+rate(adapter.received)+' · ↑ '+rate(adapter.sent),'muted')
      }
      grid.replaceChildren(next)
      latest=data
      if (Number.isFinite(data.memory.available)) updateMemory(data.memory.available)
      drawProcesses()
      const missing=[
        [Number.isFinite(data.cpu.load),'CPU'],[Number.isFinite(data.memory.available),'память'],
        [data.disks.length,'диски'],[data.network.length,'сеть'],[data.processes.length,'процессы'],
        [data.gpus.some(item=>Number.isFinite(item.load)),'GPU']
      ].filter(([ok])=>!ok).map(([,name])=>name)
      status.classList.toggle('warning',missing.length>0)
      status.textContent='Замер '+new Date(data.time).toLocaleTimeString('ru')+
        (missing.length?' · Нет данных: '+missing.join(', '):'')
    }

    async function poll() {
      clearTimeout(timer)
      if (document.hidden || sampling || lifetime.signal.aborted) return
      sampling=true
      try {
        const response=await fetch('/api/host/metrics',{headers:{'X-HyperPanel':'1'},signal:AbortSignal.any([lifetime.signal,AbortSignal.timeout(14000)])})
        if(!response.ok) throw new Error()
        const sample=await response.json()
        if(!lifetime.signal.aborted)render(sample)
      } catch {
        if(lifetime.signal.aborted)return
        status.classList.add('warning')
        status.textContent=latest ?
          'Не удалось обновить счётчики. Показан замер '+new Date(latest.time).toLocaleTimeString('ru') :
          'Счётчики сервера пока недоступны.'
      } finally {
        sampling=false
        if(!document.hidden && !lifetime.signal.aborted) timer=setTimeout(poll,4000)
      }
    }
    order.onchange=drawProcesses
    document.addEventListener('visibilitychange',poll,{signal:lifetime.signal})
    lifetime.signal.addEventListener('abort',()=>clearTimeout(timer),{once:true})
    poll()
  }
})()
