'use strict'
const get = id => document.getElementById(id)
const path = location.pathname
const content = get('content')
const headers = {'X-HyperPanel':'1'}
const states = {Off:'Выключена',Running:'Работает',Paused:'На паузе',Saved:'Сохранена'}
const active = path === '/vms/new' ? '/vms' : path
const nav = document.querySelector('.nav a[href="' + active + '"]')
if (nav) nav.setAttribute('aria-current','page')
let inventory
let networkModel
let connectionModel
let busy = false

function node(parent, tag, text = '', className = '') {
  const item = document.createElement(tag)
  item.textContent = text
  item.className = className
  parent.append(item)
  return item
}
function link(parent, text, url, className = '') {
  const item = node(parent,'a',text,className)
  item.href = url
  return item
}
function button(parent, text, handler, className = '') {
  const item = node(parent,'button',text,className)
  item.type = 'button'
  item.onclick = handler
  return item
}
function status(text, error = false) {
  get('status').textContent = text
  get('status').classList.toggle('warning',error)
}
function heading(title, context) {
  get('title').textContent = title
  get('context').textContent = context
  document.title = title + ' · HyperPanel'
}
function vmUrl(id) { return '/vm?' + new URLSearchParams({id}) }
function consoleUrl(vm) { return '/console?' + new URLSearchParams({id:vm.Id,name:vm.Name}) }
const gib = n => (n / 2**30).toLocaleString('ru',{maximumFractionDigits:1}) + ' ГиБ'

async function request(url, data, method = 'POST') {
  const reply = await fetch(url,{
    method, headers:{...headers,...(data ? {'Content-Type':'application/json'} : {})},
    body:data ? JSON.stringify(data) : undefined,
    signal:method === 'GET' ? AbortSignal.timeout(15000) : undefined
  })
  const value = await reply.json()
  if (!reply.ok) throw Error(value.error || 'Запрос не выполнен.')
  return value
}
async function load() {
  inventory = await request('/api/status',undefined,'GET')
  if(path==='/network' && !inventory.vmError)networkModel=await request('/api/network/switches',undefined,'GET')
  if(path==='/connections' && !inventory.vmError)connectionModel=await request('/api/connections',undefined,'GET')
  render()
}
async function changeResource(url,data,question) {
  if(busy || (question && !await window.confirmPanelAction(question)) || busy) return
  busy=true
  status('Выполняется…')
  request(url,data).then(load).then(()=>status('Готово.'))
    .catch(error=>status(error.message,true)).finally(()=>{busy=false})
}
function run(action,id,question) {
  return async () => {
    if (busy || (question && !await window.confirmPanelAction(question)) || busy) return
    busy = true
    status('Выполняется…')
    try {
      await request('/api/vms/' + encodeURIComponent(id) + '/' + action)
      await load()
      status('Состояние ВМ обновлено.')
    } catch (error) {
      status(error.message,true)
    } finally { busy = false }
  }
}

function table(container, columns) {
  const box = node(container,'div','','card table-wrap')
  const table = node(box,'table','','table')
  const header = node(node(table,'thead'),'tr')
  for (const column of columns) {
    const th = node(header,'th',column)
    th.scope = 'col'
  }
  return node(table,'tbody')
}
function meter(grid,title,total,free) {
  const box = node(grid,'article','','card')
  node(box,'h2',title)
  node(box,'div',gib(total-free),'metric')
  const bar=node(box,'progress')
  bar.value=total ? (total-free)/total : 0
  bar.setAttribute('aria-label',title)
  node(box,'p','Свободно ' + gib(free) + ' из ' + gib(total),'muted')
}

function overview() {
  if(location.hostname.endsWith('.ts.net'))powerControls()
  heading(inventory.hostName,'Обзор хоста')
  const grid=node(content,'section','','grid')
  const host=node(grid,'article','','card')
  node(host,'h2','Гипервизор')
  node(host,'p',inventory.os)
  if (inventory.vmError) node(host,'p',inventory.vmError,'warning')
  else {
    const running=inventory.machines.filter(vm=>vm.State==='Running').length
    node(host,'p','Запущено ВМ: ' + running + ' из ' + inventory.machines.length,'metric')
    link(host,'Виртуальные машины','/vms')
  }
  if (location.protocol==='https:' && location.hostname.endsWith('.ts.net')) {
    link(get('actions'),'Рабочий стол сервера','/host-desktop','button primary')
  }
  const ram=node(grid,'article','','card')
  node(ram,'h2','Оперативная память')
  const available=node(ram,'div','','metric')
  const used=node(ram,'p','','muted')
  const ramTotal=inventory.memory
  const updateMemory=free=>{
    available.textContent=gib(free)+' свободно'
    used.textContent='Занято '+gib(Math.max(0,ramTotal-free))+' из '+gib(ramTotal)
  }
  updateMemory(inventory.free)
  const monitoring=node(content,'section','','host-monitor')
  node(monitoring,'h2','Нагрузка в реальном времени')
  window.mountHostMonitor(monitoring,updateMemory,ramTotal)
  const volumes=node(content,'details','','card host-volumes')
  node(volumes,'summary','Свободное место на томах Windows')
  node(volumes,'p','Место на системном томе и томах данных. Для ISO и управления файлами ВМ открой хранилище.','muted')
  const volumeGrid=node(volumes,'div','','grid')
  for(const disk of inventory.disks) if(disk.Size) meter(volumeGrid,'Том ' + disk.DeviceID,disk.Size,disk.FreeSpace)
}
// Keep the view when an operation or a manual refresh replaces the inventory.
// Names and filter values stay in this document, never in URLs or storage.
const vmView = {query:'',state:'',sort:'name'}
function machines() {
  heading('Виртуальные машины',inventory.hostName)
  if (!inventory.vmError) link(get('actions'),'Создать ВМ','/vms/new','button primary')
  if (inventory.vmError || !inventory.machines.length) {
    node(content,'p',inventory.vmError || 'Виртуальных машин пока нет.',inventory.vmError ? 'card warning' : 'card')
    return
  }
  const all=inventory.machines
  const tools=node(content,'div','','vm-tools')
  const search=labeled(tools,'Поиск')
  Object.assign(search,{id:'vm-search',type:'search',placeholder:'Имя виртуальной машины',value:vmView.query,autocomplete:'off'})
  const filter=choices(tools,'Состояние',[
    ['Все состояния',''],['Работает','Running'],['Выключена','Off'],['На паузе','Paused'],
    ['Сохранена','Saved'],['Занята','Busy']
  ],vmView.state)
  filter.id='vm-state'
  const order=choices(tools,'Сортировка',[
    ['По имени','name'],['Сначала высокий CPU','cpu'],['Сначала больше памяти','memory']
  ],vmView.sort)
  order.id='vm-sort'
  const summary=node(content,'div','','vm-summary')
  const count=node(summary,'span')
  count.setAttribute('role','status')
  const reset=button(summary,'Сбросить фильтры',()=>{
    search.value=filter.value=''
    draw()
    search.focus()
  })
  const results=node(content,'div','','vm-results')
  const names=new Intl.Collator('ru',{numeric:true,sensitivity:'base'})
  function draw(){
    Object.assign(vmView,{query:search.value,state:filter.value,sort:order.value})
    const query=search.value.trim().toLowerCase()
    const state=filter.value
    const key={cpu:'CPUUsage',memory:'MemoryAssigned'}[order.value]
    const rows=all.filter(vm=>vm.Name.toLowerCase().includes(query) &&
      (!state || (state==='Busy' ? vm.Busy : vm.State===state)))
    rows.sort((a,b)=>(key && ((b[key] ?? -1)-(a[key] ?? -1))) || names.compare(a.Name,b.Name))
    reset.hidden=!state && !search.value
    count.textContent='Показано '+rows.length+' из '+all.length+' · Работает '+all.filter(vm=>vm.State==='Running').length
    results.replaceChildren()
    if(!rows.length){
      node(results,'p','Совпадений нет. Измени имя или выбери другое состояние.','card muted')
      return
    }
    const body=table(results,['Имя','Состояние','Процессор','Память','Действия'])
    for(const vm of rows) machineRow(body,vm)
  }
  search.oninput=filter.onchange=order.onchange=draw
  draw()
}

function machineRow(body,vm){
  const row=node(body,'tr')
  const name=node(row,'td')
  link(name,vm.Name,vmUrl(vm.Id))
  if(vm.Generation) node(name,'small','Поколение '+vm.Generation)
  const state=node(row,'td')
  const badge=node(state,'span',states[vm.State] || vm.State,'badge')
  badge.dataset.state=vm.State
  if(vm.Busy)node(state,'small','Занята · '+(vm.Status || 'операция Hyper‑V'),'warning')
  const cpu=node(row,'td',Number.isFinite(vm.CPUUsage) ? vm.CPUUsage+'%' : '—')
  if(vm.ProcessorCount)node(cpu,'small',vm.ProcessorCount+' vCPU')
  const ram=node(row,'td',Number.isFinite(vm.MemoryAssigned) ? gib(vm.MemoryAssigned) : '—')
  node(ram,'small','Выделено')
  const actions=node(node(row,'td'),'div','','row')
  if(vm.State==='Running') link(actions,'Консоль',consoleUrl(vm),'button')
  if(!vm.Busy && ['Off','Saved'].includes(vm.State)) button(actions,'Запустить',run('start',vm.Id))
  if(!vm.Busy && vm.State==='Paused') button(actions,'Продолжить',run('resume',vm.Id))
  const more=node(actions,'details')
  more.name='vm-actions'
  const toggle=node(more,'summary','Ещё')
  toggle.title='Действия с ВМ «'+vm.Name+'»'
  more.onkeydown=event=>{
    if(event.key==='Escape'){more.open=false;toggle.focus()}
  }
  const menu=node(more,'div','','vm-options')
  link(menu,'Настройки',vmUrl(vm.Id))
  link(menu,'Подключиться',vmUrl(vm.Id)+'&section=connection')
  if(vm.State==='Off' && !vm.Busy){
    button(menu,'Снять с регистрации',run('remove',vm.Id,'Удалить ВМ «'+vm.Name+'» из Hyper‑V? Файлы VHDX сохранятся.'),'warning')
    button(menu,'Удалить полностью',()=>purgeVM(vm.Id),'warning')
  }
}
function connections(){
  heading('Доступ SSH / RDP',inventory.hostName)
  node(content,'p','Проверка идёт с сервером по обнаруженным адресам ВМ. Для прямого подключения Mac должен иметь маршрут до адреса гостя.','muted')
  if(inventory.vmError){node(content,'p',inventory.vmError,'card warning');return}
  if(!connectionModel.length){node(content,'p','Виртуальных машин пока нет.','card');return}
  const rows=table(content,['Виртуальная машина','Адрес','SSH','RDP','Действия'])
  for(const entry of connectionModel) {
    const row=node(rows,'tr')
    link(node(row,'td'),entry.name,vmUrl(entry.id)+'&section=connection')
    node(row,'td',entry.addresses.map(item=>item.address).join(', ') || (entry.state==='Running'?'Не обнаружен':states[entry.state] || entry.state))
    for(const protocol of ['ssh','rdp']) {
      const responds=entry.addresses.some(item=>item[protocol])
      const tunneled=protocol==='ssh' && entry.sshRelayAllowed && entry.addresses.some(item=>item.ssh&&item.verified)
      const checked=entry.addresses.some(item=>item.verified)
      node(row,'td',tunneled?'Через Tailscale':responds?'Отвечает':checked?'Нет ответа':entry.addresses.length?'Адрес не подтверждён':'—')
    }
    link(node(row,'td'),'Подключиться',vmUrl(entry.id)+'&section=connection')
  }
}
const activityActions = {
  attachDisk:'Подключение VHDX',   restartHost:'Перезагрузка сервера',shutdownHost:'Выключение сервера',enableTpm:'Включение vTPM', archive:'Запуск задания копирования', create:'Создание ВМ', remove:'Удаление регистрации ВМ', purge:'Полное удаление ВМ', cleanup:'Очистка остатков ВМ', start:'Запуск', shutdown:'Запрос завершения работы',
  poweroff:'Принудительное выключение', pause:'Пауза', resume:'Возобновление', mountIso:'Подключение ISO',
  ejectIso:'Извлечение ISO', general:'Общие параметры', firmware:'Прошивка и загрузка', cpu:'Процессор',
  memory:'Память', network:'Сетевой адаптер', vlan:'VLAN', gpuQuota:'Квота GPU', gpuRemove:'Отключение GPU',
  addDisk:'Подключение диска', growDisk:'Увеличение диска', checkpointMode:'Тип контрольных точек',
  checkpoint:'Создание контрольной точки', restoreCheckpoint:'Восстановление контрольной точки',
  removeCheckpoint:'Удаление контрольной точки', sshRelay:'Разрешение SSH через Tailscale',
  guestSetup:'Настройка гостевой Windows', cloudInit:'Подготовка cloud-init', isoRemove:'Удаление ISO',
  switchCreate:'Создание коммутатора', switchRemove:'Удаление коммутатора'
}
const activityLabels = {running:'Выполняется',ok:'Успешно',failed:'Ошибка Hyper‑V',unknown:'Результат неизвестен'}
const activityDate = new Intl.DateTimeFormat('ru',{dateStyle:'medium',timeStyle:'medium'})

function activityPage() {
  const vm = new URLSearchParams(location.search).get('vm')
  heading('Журнал операций', vm ? 'История выбранной ВМ' : 'Сервер')
  const filters = node(content,'div','','row activity-controls')
  const result = choices(filters,'Результат',[['Все',''],...Object.entries(activityLabels).map(([key,text])=>[text,key])],'')
  if (vm) link(filters,'Все ВМ и хост','/activity')
  const rows = table(content,['Время','Операция','Объект','Результат','Длительность'])
  const empty = node(content,'p','','muted')
  const more = button(content,'Показать ещё',()=>loadActivity(false))
  more.hidden = true
  let cursor, revision = 0

  async function loadActivity(reset) {
    const current = ++revision
    status('Загружаем журнал…')
    more.disabled = true
    const params = new URLSearchParams()
    if (vm) params.set('vm',vm)
    if (result.value) params.set('outcome',result.value)
    if (!reset && cursor) params.set('before',cursor)
    try {
      const {entries,next} = await request('/api/activity?' + params,undefined,'GET')
      if (current !== revision) return
      if (reset) rows.replaceChildren()
      empty.textContent = rows.childElementCount || entries.length ? '' : 'Операций с таким фильтром пока нет.'
      for (const entry of entries) {
        const row = node(rows,'tr')
        node(row,'td',activityDate.format(entry.started))
        node(row,'td',activityActions[entry.action] ?? entry.action)
        const target = node(row,'td')
        if (entry.vm && !vm) link(target,entry.name ?? entry.vm,'/activity?' + new URLSearchParams({vm:entry.vm}))
        else node(target,'span',entry.name ?? entry.vm ?? 'Хост')
        node(row,'td',activityLabels[entry.outcome] ?? entry.outcome)
        node(row,'td',entry.finished === null ? '—' : Math.max(0,(entry.finished-entry.started)/1000).toLocaleString('ru',{maximumFractionDigits:2})+' с')
      }
      cursor = next
      more.hidden = !cursor
      status('')
    } catch (error) {
      if (current === revision) status(error.message,true)
    } finally { if (current === revision) more.disabled = false }
  }
  result.onchange = () => loadActivity(true)
  button(get('actions'),'Обновить',()=>loadActivity(true))
  loadActivity(true)
}

async function purgeVM(id,orphan=false) {
  if(busy)return
  busy=true
  try {
    const base='/api/vms/'+encodeURIComponent(id)+'/'
    const plan=await request(base+'purgePreview',undefined,'GET')
    if(!await window.confirmPanelPurge(plan,id,!orphan))return
    status('Удаляем выбранные файлы…')
    const [result]=await request(base+(orphan?'cleanup':'purge'),{token:plan.token})
    await load()
    status('Удалено файлов: '+result.count+' · '+window.panelFileSize(result.bytes))
  } catch(error){status(error.message,true)}
  finally{busy=false}
}
function leftoverPanel(){
  const box=node(content,'article','','card')
  node(box,'h2','Остатки виртуальных машин')
  node(box,'p','Проверяем файлы, созданные панелью для снятых с регистрации ВМ. Общие диски и резервные копии защищены.','muted')
  const rows=node(box,'div')
  const scan=button(box,'Проверить остатки',async()=>{
    scan.disabled=true
    rows.replaceChildren()
    try {
      const {items,warnings}=await request('/api/leftovers',undefined,'GET')
      node(rows,'p','Доступно для очистки · '+window.panelFileSize(items.reduce((sum,p)=>sum+p.bytes,0)),'metric')
      for(const plan of items){
        const row=node(rows,'div','','row')
        node(row,'strong',plan.name)
        node(row,'span',plan.files.length+' файл(ов) · '+window.panelFileSize(plan.bytes))
        button(row,'Очистить',()=>purgeVM(plan.id,true),'warning')
      }
      for(const message of warnings)node(rows,'p',message,'warning')
    }catch(error){node(rows,'p',error.message,'warning')}
    finally{scan.disabled=false}
  })
}
function storage() {
  leftoverPanel()
  heading('Хранилище и ISO',inventory.hostName)
  const grid=node(content,'div','','grid')
  for(const disk of inventory.disks) if(disk.Size) meter(grid,'Том ' + disk.DeviceID,disk.Size,disk.FreeSpace)
  content.append(isoTransferPanel(() => load().catch(error => status(error.message,true))))
  const title=node(content,'div','','row')
  node(title,'h2','Образы ISO')
  node(title,'p',inventory.library,'muted')
  if (inventory.isoError || !inventory.images?.length) {
    node(content,'p',inventory.isoError ? 'Папка ISO недоступна.' : 'Образов пока нет.','card')
    return
  }
  const body=table(content,['Файл','Размер','Действия'])
  for(const image of inventory.images){
    const row=node(body,'tr')
    node(row,'td',image.Name)
    node(row,'td',gib(image.Length))
    button(node(row,'td'),'Удалить ISO',()=>changeResource('/api/iso/remove',{name:image.Name},'Навсегда удалить ISO «'+image.Name+'» из библиотеки?'),'warning')
  }
}
function network() {
  heading('Виртуальная сеть',inventory.hostName)
  if (inventory.vmError) {
    node(content,'p',inventory.vmError,'card')
    return
  }
  const switches=networkModel.switches
  const types={External:'Внешний',Internal:'Внутренний',Private:'Частный'}
  const body=table(content,['Коммутатор','Тип','Адаптеры ВМ','Действия'])
  for (const item of switches) {
    const row=node(body,'tr')
    node(row,'td',item.name)
    node(row,'td',types[item.type] || item.type || '—')
    node(row,'td',String(item.connected))
    const actions=node(row,'td')
    if(item.managed && !item.connected)button(actions,'Удалить',()=>changeResource('/api/network/switches/remove',{id:item.id},
      'Удалить коммутатор «'+item.name+'»?'+(item.type==='External'?' Сеть сервера может кратковременно прерваться.':'')),'warning')
    else if(item.connected)node(actions,'span','Используется','muted')
  }
  const box=node(content,'p','Подключение адаптеров доступно в разделе «Сетевые адаптеры» конкретной ВМ.','muted')
  box.classList.add('status')
  const card=node(content,'article','','card')
  node(card,'h2','Создать виртуальный коммутатор')
  const form=node(card,'form','','form')
  const name=labeled(form,'Имя коммутатора')
  Object.assign(name,{required:true,maxLength:48,placeholder:'Домашняя сеть'})
  const type=choices(form,'Тип',[['Внешний · ВМ в домашней сети','External'],['Внутренний · ВМ и сервера','Internal'],['Частный · только ВМ','Private']],'Internal')
  const physical=node(form,'div','','form')
  const uplink=choices(physical,'Физический адаптер',networkModel.uplinks.map(item=>[item.name+' · '+item.description,item.id]),networkModel.uplinks[0]?.id||'')
  uplink.required=true
  node(physical,'p','Внешний коммутатор оставляет сервер подключённым к адаптеру. При создании сеть сервера может кратковременно прерваться. ВМ получает адрес у роутера, если в гостевой ОС включён DHCP.','warning')
  const acknowledge=node(node(physical,'label','Разрешить краткий обрыв сети сервера','inline'),'input')
  acknowledge.type='checkbox'
  acknowledge.required=true
  type.onchange=()=>{
    const external=type.value==='External'
    physical.hidden=!external
    uplink.disabled=acknowledge.disabled=!external
  }
  type.onchange()
  const create=node(form,'button','Создать коммутатор','primary')
  create.type='submit'
  form.onsubmit=event=>{
    event.preventDefault()
    changeResource('/api/network/switches',{name:name.value.trim(),type:type.value,uplink:uplink.value,acknowledge:acknowledge.checked})
  }
}

const steps=['Имя и расположение','Поколение','Процессор и память','Подключение к сети','Виртуальный диск','Операционная система','Графика и доступ','Сводка']
const draft={name:'',generation:2,memoryMiB:2048,dynamicMemory:true,memoryMin:512,memoryMax:4096,cpuCount:2,cpuLimit:100,
  switchId:'',diskGiB:32,iso:'',secureBoot:'keep',checkpointType:'',gpuQuota:null,guestAccess:false}
let step=0
function labeled(form,label,tag='input') {
  return node(node(form,'label',label),tag)
}
function choices(form,label,items,value) {
  const select=labeled(form,label,'select')
  select.append(...items.map(([name,key]) => new Option(name,key)))
  select.value=String(value)
  return select
}
function number(form,label,value,min,max) {
  const input=labeled(form,label)
  Object.assign(input,{type:'number',value,min,max,required:true})
  return input
}
function lineList(container, entries) {
  const list=node(container,'dl','','key-list')
  for(const [label,value] of entries){node(list,'dt',label);node(list,'dd',String(value))}
}
function wizard() {
  heading('Создать виртуальную машину',inventory.hostName + ' / Виртуальные машины')
  if (inventory.vmError) {node(content,'p',inventory.vmError,'card warning');return}
  const split=node(content,'div','','split')
  const progress=node(split,'ol','','card steps')
  steps.forEach((name,index)=>{
    const entry=node(progress,'li',name)
    if(index===step)entry.setAttribute('aria-current','step')
  })
  const box=node(split,'article','','card')
  node(box,'h2',steps[step])
  const form=node(box,'form','','form')
  const limits=window.resourceLimits(inventory,draft.generation)
  let blocked=false
  let commit=()=>{}
  if(step===0){
    const input=labeled(form,'Имя ВМ')
    Object.assign(input,{value:draft.name,maxLength:48,required:true,pattern:'[\\p{L}\\d][\\p{L}\\d _\\-]{0,47}'})
    input.oninput=()=>input.setCustomValidity('')
    commit=()=>{
      draft.name=input.value.trimEnd()
      return Boolean(draft.name)
    }
    node(form,'p','Файлы ВМ сохраняются в расположении Hyper‑V по умолчанию.','muted')
  } else if(step===1){
    const select=choices(form,'Поколение',[['Поколение 2 · UEFI',2],['Поколение 1 · BIOS',1]],draft.generation)
    node(form,'p','Поколение нельзя изменить после создания ВМ.','muted')
    commit=()=>{
      draft.generation=Number(select.value)
      if(draft.generation===1) draft.secureBoot='keep'
    }
  } else if(step===2){
    if(!limits.cpu || limits.ram<512){
      node(form,'p','Не хватает данных о процессоре или памяти хоста либо доступно меньше 512 МиБ. Обнови страницу.','warning')
      blocked=true
    } else {
      const field=window.resourceField
      node(form,'p','Логические процессоры · '+inventory.hostCpu+'　Память хоста · '+inventory.hostMemoryMiB.toLocaleString('ru')+' МиБ','muted')
      const count=field(form,'Виртуальные процессоры','cpuCount',Math.min(draft.cpuCount,limits.cpu),1,limits.cpu)
      const cap=field(form,'Лимит CPU, %','cpuLimit',draft.cpuLimit,1,100)
      const input=field(form,'Память при запуске, МиБ','memoryMiB',Math.min(draft.memoryMiB,limits.ram),512,Math.min(limits.ram,8192))
      const dynamic=node(node(form,'label','Динамическая память','inline'),'input')
      Object.assign(dynamic,{type:'checkbox',checked:draft.dynamicMemory})
      const minimum=field(form,'Минимальная память, МиБ','memoryMin',draft.memoryMin,32,input.valueAsNumber)
      const maximum=field(form,'Максимальная память, МиБ','memoryMax',Math.min(draft.memoryMax,limits.ram),input.valueAsNumber,limits.ram)
      window.linkMemory(input,minimum,maximum,dynamic)
      commit=()=>{
        draft.cpuCount=Number(count.value);draft.cpuLimit=Number(cap.value)
        draft.memoryMiB=Number(input.value);draft.dynamicMemory=dynamic.checked
        draft.memoryMin=Number(minimum.value);draft.memoryMax=Number(maximum.value)
      }
    }
  } else if(step===3){
    const select=choices(form,'Виртуальный коммутатор',[['Не подключать',''],...inventory.switches.map(item=>[item.name,item.id])],draft.switchId)
    commit=()=>{draft.switchId=select.value}
  } else if(step===4){
    const create=node(node(form,'label','Создать динамический VHDX','inline'),'input')
    Object.assign(create,{type:'checkbox',checked:limits.disk>=8 && draft.diskGiB!==null,disabled:limits.disk<8})
    if(limits.disk<8){
      node(form,'p','Для VHDX нужно от 8 ГиБ. Места недостаточно или том недоступен. Можно продолжить без диска.','warning')
      commit=()=>{draft.diskGiB=null}
    } else {
      const size=window.resourceField(form,'Размер диска, ГиБ','diskGiB',Math.min(draft.diskGiB ?? 32,limits.disk),8,limits.disk)
      const hint=node(form,'p','Предел учитывает свободное место на томе VHDX. Динамический диск растёт по мере записи.','muted')
      create.onchange=()=>{size.disabled=!create.checked;size.parentElement.hidden=hint.hidden=!create.checked}
      create.onchange()
      commit=()=>{draft.diskGiB=create.checked?Number(size.value):null}
    }
  } else if(step===5){
    const iso=choices(form,'Установочный ISO',[['Установить операционную систему позже',''],...(inventory.images||[]).map(item=>[item.Name,item.Name])],draft.iso)
    const boot=draft.generation===2 ? choices(form,'Secure Boot',[
      ['По умолчанию в Hyper‑V','keep'],['Сертификаты Windows','windows'],['Сторонние сертификаты UEFI','uefi'],['Отключить Secure Boot','off']
    ],draft.secureBoot) : null
    commit=()=>{draft.iso=iso.value;draft.secureBoot=boot?.value || 'keep'}
  } else if(step===6){
    const gpu=node(node(form,'label','Подключить экспериментальный GPU-P','inline'),'input')
    Object.assign(gpu,{type:'checkbox',checked:Boolean(draft.gpuQuota),disabled:draft.generation!==2})
    const target=window.resourceField(form,'Целевая квота VRAM, %','targetPercent',draft.gpuQuota?.targetPercent ?? 25,1,100)
    const limit=window.resourceField(form,'Верхний предел VRAM, %','limitPercent',draft.gpuQuota?.limitPercent ?? 50,target.valueAsNumber,100)
    gpu.onchange=target.oninput=()=>{
      if(target.validity.valid)limit.setBounds(target.valueAsNumber,100)
      for(const field of [target,limit]){field.disabled=!gpu.checked||gpu.disabled;field.parentElement.hidden=field.disabled}
    }
    gpu.onchange()
    const checkpoint=choices(form,'Контрольные точки',[
      ['По умолчанию в Hyper‑V',''],['Стандартные','Standard'],['Производственные','Production'],['Только производственные','ProductionOnly'],['Отключены','Disabled']
    ],draft.checkpointType)
    const remote=node(node(form,'label','Разрешить автоматическую настройку SSH/RDP','inline'),'input')
    Object.assign(remote,{type:'checkbox',checked:draft.guestAccess})
    node(form,'p','Статус служб проверяется у всех запущенных ВМ. Флажок разрешает настройку гостя и автоматически включает SSH через Tailscale, когда служба отвечает.','muted')
    commit=()=>{
      draft.gpuQuota=gpu.checked&&!gpu.disabled?{targetPercent:Number(target.value),limitPercent:Number(limit.value)}:null
      draft.guestAccess=remote.checked;draft.checkpointType=checkpoint.value
    }
  } else {
    lineList(form,[['Имя',draft.name],['Поколение',draft.generation],['Память',draft.memoryMiB+' МиБ'+(draft.dynamicMemory?' · диапазон '+draft.memoryMin+'–'+draft.memoryMax+' МиБ':'')],
      ['Сеть',inventory.switches.find(item=>item.id===draft.switchId)?.name || 'Отключена'],['Диск',draft.diskGiB===null?'Без диска':draft.diskGiB+' ГиБ · динамический VHDX'],
      ['CPU',draft.cpuCount+' vCPU · до '+draft.cpuLimit+'%'],['Установка',draft.iso || 'Позже'],
      ['Secure Boot',({keep:'По умолчанию',windows:'Windows',uefi:'Сторонние сертификаты UEFI',off:'Выключен'})[draft.secureBoot]],
      ['GPU-P',draft.gpuQuota ? draft.gpuQuota.targetPercent+'–'+draft.gpuQuota.limitPercent+'%' : 'Отключён'],
      ['Автонастройка SSH/RDP',draft.guestAccess ? 'Разрешена' : 'Отключена']])
  }
  const foot=node(form,'div','','row footer-actions')
  if(step===0) link(foot,'Отмена','/vms')
  else button(foot,'Назад',()=>{if(!busy){if(form.checkValidity())commit();step--;render()}})
  const next=node(foot,'button',step===steps.length-1 ? 'Создать ВМ' : 'Далее','primary')
  next.type='submit'
  next.disabled=blocked
  form.onsubmit=async event=>{
    event.preventDefault()
    if(blocked || busy || commit()===false) return
    if(step<steps.length-1){step++;render();return}
    busy=true
    next.disabled=true
    status('Создаём виртуальную машину…')
    try{
      const [vm]=await request('/api/vms',draft)
      location.assign(vmUrl(vm.Id))
    }catch(error){status(error.message,true);next.disabled=false;busy=false}
  }
}
async function archives(){
  heading('Копии и шаблоны','Сервер')
  const box=node(content,'article','','card')
  node(box,'p','Полные экспорты и копии для клонирования остаются в папке Backups. Проверь место на диске. Не перезапускай сервер во время задания.')
  const state=node(box,'p','Загрузка…','metric')
  const form=node(box,'form')
  const mode=choices(form,'Операция',[['Экспорт ВМ','backup'],['Создать шаблон','template'],['Клонировать ВМ','clone'],['Развернуть из копии или шаблона','restore']],'backup')
  const source=labeled(form,'Источник','select')
  const name=labeled(form,'Имя новой машины')
  name.maxLength=48
  const submit=node(form,'button','Начать','primary')
  submit.type='submit'
  submit.disabled=true
  const plan=node(content,'article','','card')
  node(plan,'h2','Ежедневный экспорт одной ВМ')
  node(plan,'p','По часам сервера в течение выбранного часа. Сервер должен работать. Запущенная ВМ или занятый экспорт пропускаются до следующего дня. Старые копии остаются на диске.')
  const target=choices(plan,'ВМ',[['Отключено',''],...(inventory.machines||[]).map(m=>[m.Name,m.Id])],'')
  const hour=number(plan,'Час запуска (0–23)',3,0,23)
  const report=node(plan,'p','','muted')
  const save=button(plan,'Сохранить расписание',async()=>{
    try{
      await request('/api/archives',{mode:'daily',source:target.value,name:hour.value})
      report.textContent=target.value?'Расписание сохранено':'Расписание отключено'
    }catch(error){status(error.message,true)}
  })
  let first=true
  const rows=table(content,['Источник','Тип','Создано','Размер'])
  const labels={backup:'Экспорт',template:'Шаблон',clone:'Клон'}
  let items=[],running=true
  function select(){
    const restore=mode.value==='restore'
    source.replaceChildren()
    for(const m of restore?items:inventory.machines||[]){
      if(restore)source.add(new Option(m.name+' · '+labels[m.kind]+' · '+new Date(m.date).toLocaleString('ru'),m.id))
      else if(m.State==='Off')source.add(new Option(m.Name,m.Id))
    }
    name.disabled=name.parentElement.hidden=!restore&&mode.value!=='clone'
    name.required=!name.disabled
    submit.disabled=running||!source.value
    if(!source.value)source.add(new Option(restore?'Нет готовых копий':'Нет выключенных ВМ',''))
  }
  mode.onchange=select
  async function poll(){
    if(!box.isConnected)return
    const data=await request('/api/archives',undefined,'GET')
    if(first&&data.daily){
      target.value=data.daily.vm
      hour.value=data.daily.hour
      report.textContent=data.daily.day?data.daily.day+' · '+data.daily.result:'Ожидает запуска'
    }
    first=false
    items=data.items
    running=['Running','NotStarted'].includes(data.state)
    state.textContent=data.message||({Completed:'Задание завершено',Idle:'Готово к работе',Failed:'Ошибка задания'}[data.state]||'Копирование…')
    rows.replaceChildren()
    for(const m of items){
      const row=node(rows,'tr')
      for(const value of [m.name,labels[m.kind],new Date(m.date).toLocaleString('ru'),gib(m.size)])node(row,'td',value)
    }
    select()
    if(running)setTimeout(()=>poll().catch(e=>status(e.message,true)),2000)
  }
  form.onsubmit=async event=>{
    event.preventDefault()
    if(submit.disabled)return
    submit.disabled=true
    try{
      await request('/api/archives',{mode:mode.value,source:source.value,name:name.disabled?'':name.value.trim()})
      status('Задание принято. Новая ВМ останется выключенной и без сети.')
      await poll()
    }catch(e){status(e.message,true);submit.disabled=false}
  }
  await poll()
}
function render(){
  content.replaceChildren()
  get('actions').replaceChildren()
  status('')
  if(path==='/vms/new'){wizard();return}
  button(get('actions'),'Обновить',()=>load().catch(error=>status(error.message,true)))
  if(path==='/archives') archives().catch(e=>status(e.message,true))
  else if(path==='/vms') machines()
  else if(path==='/connections') connections()
  else if(path==='/storage') storage()
  else if(path==='/network') network()
  else overview()
}
if(path==='/app'){
  heading('Установить HyperPanel','')
  get('app-install').hidden=false
  get('desktop-build').hidden=false
  document.querySelector('.app-tools a').setAttribute('aria-current','page')
  if(location.hash==='#desktop-build') get('desktop-build').scrollIntoView()
  status('')
}else if(path==='/history') historyPage()
else if(path==='/activity') activityPage()
else load().catch(error=>status(error.message,true))

function powerControls(){
  const box=node(content,'details','','card')
  node(box,'summary','Питание сервера')
  node(box,'p','Выключи ВМ и заверши загрузки. Удалённое подключение прервётся до следующего входа в Windows. Отменить команду можно в течение минуты.','warning')
  const field=labeled(box,'Для подтверждения введи '+inventory.hostName)
  const row=node(box,'div','','row')
  const note=node(box,'p','','warning')
  const url='/api/host/power'
  let timer
  async function refresh(action){
    if(!box.isConnected)return
    clearTimeout(timer)
    try{
      const data=await (action?request(url,{action,confirmation:field.value}):request(url,undefined,'GET'))
      field.value=''
      row.replaceChildren()
      field.parentElement.hidden=!!data
      box.open=!!data||box.open
      if(data){
        note.textContent=(data.action==='restart'?'Перезагрузка':'Выключение')+' в '+new Date(data.at).toLocaleTimeString('ru')
        button(row,'Отменить команду',()=>refresh('cancel'),'primary')
        timer=setTimeout(()=>refresh(),2000)
      }else{
        note.textContent=action==='cancel'?'Команда отменена.':''
        for(const [key,title] of [['restart','Перезагрузить'],['shutdown','Выключить']]){
          button(row,title,async()=>{
            if(field.value!==inventory.hostName){note.textContent='Введи имя сервера.';return}
            if(inventory.vmError||inventory.machines.some(m=>!['Off','Saved'].includes(m.State))){note.textContent='Проверь ВМ и обнови обзор.';return}
            if(await window.confirmPanelAction(title+' сервера через минуту? Доступ к панели прервётся.'))refresh(key)
          },'warning')
        }
      }
    }catch(error){note.textContent=error.message}
  }
  refresh()
}

function historyPage(){
  heading('История нагрузки','Сервер')
  const range=choices(get('actions'),'Период',[['Час',1],['Сутки',24],['Неделя',168],['30 дней',720]],'24')
  const summary=node(content,'p','','muted')
  const grid=node(content,'section','','grid')
  let revision=0,displayedHours
  async function draw(){
    const current=++revision
    const hours=Number(range.value)
    if(displayedHours!==hours){
      displayedHours=undefined
      grid.replaceChildren()
      summary.textContent='Загружаем историю…'
    }
    status('')
    grid.setAttribute('aria-busy','true')
    try{
      const {rows,step,asOf}=await request('/api/host/history?hours='+hours,undefined,'GET')
      if(revision!==current)return
      const next=document.createDocumentFragment()
      const description=rows.length?'Замеров за период — '+rows.reduce((n,r)=>n+r.n,0)+'. Средние за '+step/60000+' мин. Пропуски означают отсутствие данных.':'Ожидание первого замера…'
      const end=Math.floor((Number.isFinite(asOf)?asOf:Date.now())/step)*step
      for(const [key,title,unit,scale] of [['cpu','Процессор','%',1],['ram','Доступная память','ГиБ',2**30],['gpu','Видеокарта','%',1],['temperature','Температура GPU','°C',1],['read','Чтение дисков','МиБ/с',2**20],['write','Запись дисков','МиБ/с',2**20],['received','Приём сети','МиБ/с',2**20],['sent','Передача сети','МиБ/с',2**20]]){
        const points=rows.filter(r=>Number.isFinite(r[key]))
        const card=node(next,'article','','card')
        node(card,'h2',title)
        if(!points.length){node(card,'p','Нет замеров');continue}
        const peak=Math.max(...points.map(r=>r[key+'Peak']))
        const fmt=v=>(v/scale).toLocaleString('ru',{maximumFractionDigits:2})+' '+unit
        const caption=node(card,'p','','muted')
        const show=r=>caption.textContent=new Date(r.t).toLocaleString('ru')+' · '+fmt(r[key])+' · пик периода '+fmt(peak)
        show(points.at(-1))
        const canvas=node(card,'canvas')
        canvas.style.width='100%'
        canvas.width=680;canvas.height=170
        const ctx=canvas.getContext('2d')
        const x=t=>4+672*(1-(end-t)/(hours*3600000))
        ctx.fillStyle='#78decb'
        for(const r of points){
          const h=Math.max(2,164*r[key]/(unit==='%'?100:Math.max(1,peak)))
          ctx.fillRect(x(r.t)-2,168-h,4,h)
        }
        canvas.onpointermove=e=>{
          const cursor=e.offsetX*680/canvas.clientWidth
          show(points.reduce((a,b)=>Math.abs(x(a.t)-cursor)<Math.abs(x(b.t)-cursor)?a:b))
        }
        canvas.onpointerleave=()=>show(points.at(-1))
      }
      grid.replaceChildren(next)
      displayedHours=hours
      summary.textContent=description
    }catch(e){
      if(revision!==current)return
      if(displayedHours===undefined)summary.textContent='Не удалось загрузить историю. Нажми «Обновить».'
      status((displayedHours===hours?'Показаны данные предыдущего обновления. ':'')+e.message,true)
    }finally{
      if(revision===current)grid.removeAttribute('aria-busy')
    }
  }
  range.onchange=draw
  button(get('actions'),'Обновить',draw)
  setInterval(()=>{if(!document.hidden)draw()},60000)
  draw()
}
