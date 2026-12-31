'use strict'
const get = id => document.getElementById(id)
const query = new URLSearchParams(location.search)
const id = query.get('id') || ''
const groups = [
  ['Управление',[['general','Имя и запуск'],['connection','Подключение'],['checkpoints','Контрольные точки']]],
  ['Оборудование',[['firmware','Загрузка и безопасность'],['memory','Оперативная память'],['cpu','Процессор'],['storage','Контроллеры и диски'],['network','Сетевые адаптеры'],['gpu','Графика GPU']]]
]
const tabs = new Map(groups.flatMap(([,items])=>items))
const section = tabs.has(query.get('section')) ? query.get('section') : 'general'
const base = '/api/vms/' + encodeURIComponent(id) + '/'
const headers = {'X-HyperPanel': '1'}
const states = {Off:'Выключена',Running:'Работает',Paused:'На паузе',Saved:'Сохранена'}
let busy = false

function element(parent, tag, text = '', className = '') {
  const node = document.createElement(tag)
  node.textContent = text
  node.className = className
  parent.append(node)
  return node
}

function card(title, key) {
  const box = element(get('content'), 'article', '', 'card')
  box.hidden = key !== section
  element(box, 'h2', title)
  return box
}
function tabMenu() {
  const menu = get('vm-navigation')
  for (const [label, items] of groups) {
    element(menu,'div',label,'section-label')
    for (const [key, title] of items) {
      const link = element(menu,'a',title)
      link.href = '/vm?' + new URLSearchParams({id,section:key})
      if (key === section) link.setAttribute('aria-current','page')
    }
  }
}

function numberField(form, label, name, value, min, max) {
  const field = element(element(form, 'label', label), 'input')
  Object.assign(field, {type:'number', name, value, min, max, required:true})
  return field
}

function formFor(container, action, callback, enabled = true, label = 'Сохранить') {
  const form = element(container, 'form')
  const fields = element(form, 'fieldset')
  fields.disabled = !enabled
  form.onsubmit = event => {
    event.preventDefault()
    if (!busy) operation(action, callback(new FormData(form)))
  }
  return {fields, save: () => element(fields, 'button', label)}
}

function actionButton(parent, label, action, {enabled = true, question, data} = {}) {
  const button = element(parent, 'button', label, question ? 'warn' : '')
  button.disabled = !enabled
  button.onclick = async () => {
    if (!busy && (!question || await window.confirmPanelAction(question)) && !busy) operation(action, data)
  }
}

async function request(action, settings, method = 'POST') {
  const response = await fetch(base + action, {
    method,
    headers: {...headers, ...(settings ? {'Content-Type':'application/json'} : {})},
    body: settings ? JSON.stringify(settings) : undefined
  })
  const value = await response.json()
  if (!response.ok) throw new Error(value.error || 'Hyper‑V не выполнил запрос.')
  return value
}

function status(message, error = false) {
  get('status').textContent = message
  get('status').classList.toggle('error', error)
}

async function operation(action, settings) {
  if (busy) return
  busy = true
  const main = document.querySelector('main')
  main.setAttribute('aria-busy', 'true')
  status('Выполняется…')
  let failure
  try { await request(action, settings) }
  catch (error) { failure = error.message }
  try {
    await load()
    status(failure || (action === 'shutdown' ? 'Запрос на штатное завершение отправлен гостевой ОС.' : 'Состояние ВМ обновлено.'), Boolean(failure))
  } catch (error) {
    status(failure || error.message, true)
  } finally {
    busy = false
    main.removeAttribute('aria-busy')
  }
}

function render(details) {
  const {machine, cpu, memory, disks, adapters, switches, dvds, secureBoot, checkpoints} = details
  const off = machine.State === 'Off'
  get('name').textContent = machine.Name
  get('summary').textContent = (states[machine.State] || machine.State) + ' · Поколение ' + machine.Generation
    + (machine.Busy ? ' · Занята: ' + (machine.Status || 'операция Hyper‑V') : '')
  const power = get('power')
  power.replaceChildren()
  get('content').replaceChildren()
  const screen = element(power, 'a', 'Открыть консоль')
  screen.href = '/console?' + new URLSearchParams({id, name:machine.Name})
  const operations = element(power,'a','История операций')
  operations.href = '/activity?' + new URLSearchParams({vm:id})
  actionButton(power, 'Обновить', 'details')
  power.lastChild.onclick = () => load().catch(error => status(error.message, true))
  if (off || machine.State === 'Saved') actionButton(power, 'Запустить', 'start')
  if (machine.State === 'Running') {
    actionButton(power, 'Пауза', 'pause')
    actionButton(power, 'Завершить работу', 'shutdown')
  }
  if (machine.State === 'Paused') actionButton(power, 'Продолжить', 'resume')
  if (['Running','Paused'].includes(machine.State)) actionButton(power, 'Выключить принудительно', 'poweroff', {question:'Отключить питание ВМ? Несохранённые данные могут быть потеряны.'})

  const general = card('Имя и запуск','general')
  const options = formFor(general,'general',data=>({
    name:data.get('name'), notes:data.get('notes'),
    startAction:data.get('startAction'), stopAction:data.get('stopAction'), startDelay:Number(data.get('startDelay'))
  }))
  const nameInput = element(element(options.fields,'label','Имя ВМ'),'input')
  Object.assign(nameInput,{name:'name',value:machine.Name,required:true,maxLength:48})
  const notes = element(element(options.fields,'label','Заметки'),'input')
  Object.assign(notes,{name:'notes',value:details.general.notes || '',maxLength:300})
  selectField(options.fields,'При включении сервера','startAction',[
    ['Запускать, если ВМ работала','StartIfRunning'],['Всегда запускать','Start'],['Оставлять выключенной','Nothing']
  ],details.general.startAction)
  numberField(options.fields,'Задержка автозапуска, с','startDelay',details.general.startDelay,0,3600)
  selectField(options.fields,'При выключении сервера','stopAction',[
    ['Сохранить состояние','Save'],['Завершить работу гостевой ОС','ShutDown'],['Отключить питание','TurnOff']
  ],details.general.stopAction)
  options.save()
  if (off) {
    const danger=element(general,'div','','item')
    const purge=element(danger,'button','Удалить полностью','warn')
    purge.onclick=async()=>{
      if(busy)return
      busy=true
      try{
        const plan=await request('purgePreview',undefined,'GET')
        if(!await window.confirmPanelPurge(plan,id,true))return
        await request('purge',{token:plan.token})
        location.assign('/vms')
      }catch(error){status(error.message,true)}
      finally{busy=false}
    }
    const remove=element(danger,'button','Удалить регистрацию ВМ','warn')
    remove.onclick=async()=>{
      if (busy || !await window.confirmPanelAction('Удалить конфигурацию ВМ «'+machine.Name+'»? Файлы виртуальных дисков сохранятся.') || busy) return
      busy=true
      try { await request('remove'); location.assign('/vms') }
      catch(error){status(error.message,true);busy=false}
    }
  }

  const firmware=card('Загрузка и безопасность','firmware')
  element(firmware,'p',machine.Generation===2 ? 'UEFI · поколение 2' : 'BIOS · поколение 1','muted')
  if (machine.Generation===2) {
    element(firmware,'p',details.tpm?'vTPM включён':'vTPM выключен')
    if(off&&!details.tpm)actionButton(firmware,'Включить vTPM','enableTpm',{question:'Включить vTPM? При отсутствии защиты будет создан локальный ключ сервера. Сохрани ключ восстановления BitLocker отдельно.'})
    const mode = secureBoot==='Off'?'off':(details.secureBootTemplate==='MicrosoftUEFICertificateAuthority'?'uefi':'windows')
    const secure = formFor(firmware,'firmware',data=>({secureBoot:data.get('secureBoot')}),off)
    selectField(secure.fields,'Secure Boot','secureBoot',[
      ['Сертификаты Windows','windows'],['Сторонние сертификаты UEFI','uefi'],['Отключён','off']
    ],mode)
    secure.save()
  }
  const media=element(firmware,'div','','item')
  for (const dvd of dvds) element(media,'p','DVD · '+(dvd||'пусто'))
  if (!dvds.length) element(media,'p','DVD-привод отсутствует.')
  if (!off) element(media,'p','Для смены загрузочного носителя выключи ВМ.','muted')
  if (off && details.images?.length) {
    const mount=formFor(media,'mountIso',data=>({iso:data.get('iso'),secureBoot:'keep'}),true,'Подключить ISO и загрузиться с DVD')
    selectField(mount.fields,'Установочный образ','iso',details.images.map(image=>[image.Name,image.Name]),details.images[0].Name)
    mount.save()
  }
  if (off && dvds.some(Boolean)) actionButton(element(media,'div','','item'),'Извлечь ISO и загрузиться с диска','ejectIso')

  const limits = window.resourceLimits(details,machine.Generation)
  const field = window.resourceField
  const cpuCard = card('Процессор','cpu')
  if (!off) element(cpuCard, 'p', 'Для изменения выключи ВМ.')
  if (!limits.cpu) element(cpuCard,'p','Не удалось определить число процессоров хоста. Обнови страницу.','warning')
  const cpuForm = formFor(cpuCard, 'cpu', data => ({count:Number(data.get('count')),maximum:Number(data.get('maximum'))}), off && !!limits.cpu)
  field(cpuForm.fields, 'Виртуальные процессоры', 'count', cpu.count, 1, limits.cpu || cpu.count)
  field(cpuForm.fields, 'Лимит CPU, %', 'maximum', cpu.maximum, 1, 100)
  cpuForm.save()

  const ramCard = card('Оперативная память','memory')
  if (!off) element(ramCard, 'p', 'Для изменения выключи ВМ.')
  if (limits.ram<128) element(ramCard,'p','Нет данных о доступной памяти хоста. Обнови страницу.','warning')
  else element(ramCard,'p',limits.ram.toLocaleString('ru')+' МиБ памяти хоста','muted')
  const ramForm = formFor(ramCard, 'memory', data => ({
    startup:Number(data.get('startup')), dynamic:data.has('dynamic'),
    minimum:Number(data.get('minimum')), maximum:Number(data.get('maximum'))
  }), off && limits.ram>=128)
  const startup = field(ramForm.fields, 'Память при запуске, МиБ', 'startup', memory.startup, 128, Math.min(32768,limits.ram || 32768))
  const dynamic = element(element(ramForm.fields, 'label', 'Динамическая память', 'row'), 'input')
  Object.assign(dynamic, {type:'checkbox', name:'dynamic', checked:memory.dynamic})
  const minimum = field(ramForm.fields,'Минимум, МиБ','minimum',memory.minimum,32,memory.startup)
  const maximum = field(ramForm.fields,'Максимум, МиБ','maximum',memory.maximum,memory.startup,limits.ram || 1048576)
  window.linkMemory(startup,minimum,maximum,dynamic)
  ramForm.save()

  const network = card('Сетевые адаптеры','network')
  if (!adapters.length) element(network, 'p', 'Сетевых адаптеров нет.')
  for (const adapter of adapters) {
    const box = element(network, 'div', '', 'item')
    element(box, 'strong', adapter.name)
    element(box, 'p', [adapter.mac, ...(adapter.ips || [])].filter(Boolean).join(' · '))
    const networkForm = formFor(box, 'network', data => ({adapterId:adapter.id,switchId:data.get('switchId')}))
    const select = element(element(networkForm.fields, 'label', 'Виртуальный коммутатор'), 'select')
    select.name = 'switchId'
    select.append(new Option('Отключён', ''), ...switches.map(item => new Option(item.name, item.id)))
    select.value = switches.find(item => item.name === adapter.switch)?.id || ''
    networkForm.save()
    if (['Untagged','Access'].includes(adapter.vlanMode)) {
      const vlan = formFor(element(box,'div','','item'),'vlan',data=>({adapterId:adapter.id,id:Number(data.get('vlanId'))}),true,'Сохранить VLAN')
      numberField(vlan.fields,'VLAN ID (0 — без тега)','vlanId',adapter.vlanMode==='Access'?adapter.vlanId:0,0,4094)
      vlan.save()
    } else if(adapter.vlanMode) element(box,'p','Настройка VLAN · '+adapter.vlanMode,'muted')
  }

  const storage = card('Контроллеры и диски','storage')
  for (const disk of disks) {
    const box = element(storage, 'div', '', 'item')
    element(box, 'strong', disk.file || 'Физический диск')
    const format = bytes => (bytes / 2**30).toLocaleString('ru', {maximumFractionDigits:2}) + ' ГиБ'
    element(box, 'p', disk.slot + (disk.capacity ? ' · ' + format(disk.capacity) + ' · файл ' + format(disk.fileSize) : ''))
    if (off && disk.canGrow && !checkpoints.length && disk.capacity < 2048 * 2**30) {
      const minimum = Math.max(8, Math.floor(disk.capacity / 2**30) + 1)
      if (!(disk.growLimitGiB>=minimum)) {
        element(box,'p','Для увеличения диска недостаточно места или том недоступен.','muted')
        continue
      }
      const grow = formFor(box, 'growDisk', data => ({slot:disk.slot,sizeGiB:Number(data.get('capacity'))}), true, 'Увеличить')
      field(grow.fields,'Новый размер, ГиБ','capacity',minimum,minimum,Math.min(2048,disk.growLimitGiB))
      grow.save()
    }
  }
  if (!disks.length) element(storage, 'p', 'Виртуальные диски не подключены.')
  if (off && limits.disk<8) {
    element(storage,'p','Для нового VHDX нужно от 8 ГиБ. Места недостаточно или том недоступен.','warning')
  } else if (off) {
    const addDisk = formFor(storage, 'addDisk', data => ({sizeGiB:Number(data.get('size'))}), true, 'Добавить VHDX')
    field(addDisk.fields,'Новый динамический диск, ГиБ','size',Math.min(32,limits.disk),8,limits.disk)
    addDisk.save()
  } else {
    element(storage, 'p', 'Для добавления и увеличения дисков выключи ВМ.')
  }
  if(off&&details.availableDisks?.length){
    const attach=formFor(storage,'attachDisk',data=>({file:data.get('file')}),true,'Подключить существующий VHDX')
    selectField(attach.fields,'Диски из папки Hyper-V','file',details.availableDisks.map(file=>[file,file]),details.availableDisks[0])
    element(attach.fields,'p','Подключай только самостоятельный диск без зависимых снимков. ВМ сможет изменять его содержимое.','warning')
    attach.save()
  }
  if (checkpoints.length) element(storage,'p','Для увеличения диска сначала удали контрольные точки.')

  const history = card('Контрольные точки','checkpoints')
  const mode = formFor(history, 'checkpointMode', data => ({type:data.get('type'),automatic:data.has('automatic')}))
  const types = element(element(mode.fields,'label','Тип контрольной точки'), 'select')
  types.name = 'type'
  types.append(new Option('Производственная с откатом к стандартной','Production'),
    new Option('Только производственная','ProductionOnly'),new Option('Стандартная','Standard'),
    new Option('Отключены','Disabled'))
  types.value = details.checkpointType
  const automatic = element(element(mode.fields,'label','Автоматические точки','row'),'input')
  Object.assign(automatic,{type:'checkbox',name:'automatic',checked:details.automaticCheckpoints})
  mode.save()
  const checkpointForm = formFor(element(history,'div','','item'), 'checkpoint', data => ({name:data.get('name')}), details.checkpointType !== 'Disabled', 'Создать')
  const name = element(element(checkpointForm.fields, 'label', 'Имя точки'), 'input')
  Object.assign(name,{name:'name', required:true, maxLength:60})
  checkpointForm.save()
  for (const entry of checkpoints) {
    const item = element(history, 'div', '', 'item')
    element(item, 'strong', entry.name)
    element(item, 'p', new Date(entry.created).toLocaleString('ru'))
    const controls = element(item, 'div', '', 'row')
    actionButton(controls, 'Восстановить', 'restoreCheckpoint', {
      enabled:off, question:'Восстановить эту контрольную точку? Текущее состояние ВМ будет заменено.',
      data:{checkpointId:entry.id}
    })
    actionButton(controls, 'Удалить точку', 'removeCheckpoint', {
      question:'Удалить эту контрольную точку?', data:{checkpointId:entry.id}
    })
  }
  if (!off && checkpoints.length) element(history, 'p', 'Для восстановления выключи ВМ.')
  const graphics = card('Графика GPU','gpu')
  if (section==='gpu') loadGraphics(graphics)
  const connection=card('Подключение к гостевой ОС','connection')
  if(section==='connection') loadConnection(connection)
}

function rdpFile(address) {
  const url=URL.createObjectURL(new Blob([
    'full address:s:'+address+':3389\r\nauthentication level:i:2\r\nenablecredsspsupport:i:1\r\nprompt for credentials:i:1\r\n'
  ],{type:'application/x-rdp'}))
  const anchor=element(document.body,'a')
  anchor.download='HyperPanel-'+address+'.rdp'
  anchor.href=url
  anchor.click()
  anchor.remove()
  setTimeout(()=>URL.revokeObjectURL(url),2000)
}

async function loadConnection(box) {
  const progress=element(box,'p','Проверяем гостевое подключение…','muted')
  try{
    const info=await request('connection',undefined,'GET')
    element(box,'h2','Доступные подключения')
    const tailnet = location.protocol === 'https:' && /^[a-z0-9][a-z0-9.-]*\.ts\.net$/.test(location.hostname)
    if(tailnet){
      actionButton(box,info.sshRelayAllowed?'Запретить новые подключения SSH через Tailscale':'Разрешить SSH через Tailscale','sshRelay',{
        question:info.sshRelayAllowed?'Запретить новые подключения через HTTPS к этой ВМ?':'Разрешить владельцу панели подключаться к SSH этой ВМ через HTTPS?',
        data:{enabled:!info.sshRelayAllowed}
      })
    }
    if(info.state!=='Running'){
      element(box,'p','Проверка SSH и RDP выполняется, пока ВМ запущена.')
    }else if(!info.addresses.length)element(box,'p','сервера пока не обнаружил доступный частный IPv4 этой ВМ. Проверь, что адаптер подключён и гостевая ОС получила адрес.','muted')
    else element(box,'p','Службы проверяются с сервером. Команды для внешнего подключения помечены «через Tailscale».','muted')
    if(tailnet && info.sshRelay) renderSshCommand(element(box,'div','','item'),location.hostname,true)
    else if(tailnet && info.sshRelayAllowed && info.addresses.some(item=>item.ssh)){
      element(box,'p','SSH ответил, но сервера ещё не подтвердил, что IP принадлежит сетевому адаптеру этой ВМ. Обнови проверку.','muted')
    }
    for(const result of info.addresses){
      const item=element(box,'div','','item')
      element(item,'strong',result.address+' · '+result.switch)
      if(result.ssh){
        if(result.switch==='Default Switch') element(item,'p','SSH отвечает с сервером. Адрес Default Switch доступен внутри хоста.','muted')
        else renderSshCommand(item,result.address)
      }
      if(result.rdp){
        const row=element(item,'div','','row')
        element(row,'code',result.address+':3389')
        const download=element(row,'button','Скачать файл RDP')
        download.onclick=()=>rdpFile(result.address)
      }
      if(!result.verified)element(item,'p','сервера ещё не подтвердил адрес ВМ. Проверка SSH и RDP отложена. Обнови данные после подключения ВМ к сети.','muted')
      else if(!result.ssh&&!result.rdp)element(item,'p','SSH на 22 и RDP на 3389 не ответили.','muted')
    }
    if(!info.enabled){
      element(box,'p','Автоматическая настройка гостевой ОС доступна для ВМ, у которых она разрешена в мастере создания.','muted')
    }else{
      element(box,'h2','Настройка в гостевой ОС')
      renderLinuxConnectionSetup(box,info)
      if(info.state==='Running')renderWindowsConnectionSetup(box)
    }
    progress.remove()
  }catch(error){
    progress.textContent=error.message
    progress.className='error'
  }
}

function renderSshCommand(item,host,viaHttps) {
  if(viaHttps){
    const help=element(item,'p','SSH через HTTPS панели. Один раз установи скрипт на Mac. Для скачивания и туннеля используется пароль HyperPanel. ','muted')
    const link=element(help,'a','Скачать скрипт для Mac')
    link.href='/downloads/hyperpanel-ssh-v2.rb'
    const setup=element(item,'button','Скопировать команду установки')
    setup.onclick=()=>copyConnectionCommand('curl -fS --user hyperpanel -o "$HOME/Downloads/hyperpanel-ssh-v2.rb" https://'+host+link.getAttribute('href'))
  }else element(item,'p','Прямой SSH · нужен маршрут до гостевого IP','muted')
  const row=element(item,'div','','row')
  const user=element(element(row,'label','Пользователь SSH'),'input')
  Object.assign(user,{value:'',maxLength:48,placeholder:'Имя в гостевой ОС'})
  const command=element(row,'code')
  user.oninput=()=>{
    const login=/^[A-Za-z_][A-Za-z0-9_.-]{0,47}$/.test(user.value)?user.value:'USER'
    const tunnel=viaHttps?"-o 'ProxyCommand=/usr/bin/ruby ~/Downloads/hyperpanel-ssh-v2.rb "+host+' '+id+"' -o HostKeyAlias=hyperpanel-"+id+' ':''
    command.textContent='ssh '+tunnel+login+'@'+host
  }
  user.oninput()
  const copy=element(row,'button','Скопировать SSH')
  copy.onclick=()=>copyConnectionCommand(command.textContent)
}

function copyConnectionCommand(command) {
  navigator.clipboard.writeText(command).then(()=>status('Команда скопирована.')).catch(()=>status('Скопируй команду вручную.',true))
}

function renderLinuxConnectionSetup(box,info) {
  const linux=element(box,'details','','item')
  element(linux,'summary','Linux · SSH')
  if(info.seeded){
    element(linux,'p','К ВМ подготовлен диск cloud-init. Совместимый образ применит настройки при первом запуске.')
    return
  }
  if(!info.canSeed){
    element(linux,'p','Для уже установленной ОС включи SSH в самой ВМ. В Debian или Ubuntu это можно сделать из консоли с правами администратора.','muted')
    element(linux,'code','sudo apt install openssh-server && sudo systemctl enable --now ssh')
    return
  }
  element(linux,'p','Для первого запуска совместимого облачного образа Debian или Ubuntu. HyperPanel подключит диск cloud-init с открытым ключом SSH. Для обычного установочного ISO используй настройки установщика.','muted')
  const form=element(linux,'form')
  const user=element(element(form,'label','Новый пользователь Linux'),'input')
  Object.assign(user,{required:true,maxLength:31,pattern:'[a-z_][a-z0-9_\\-]*',autocomplete:'off'})
  const key=element(element(form,'label','Открытый ключ SSH Ed25519'),'input')
  Object.assign(key,{required:true,maxLength:512,placeholder:'ssh-ed25519 …',spellcheck:false,autocomplete:'off'})
  const apply=element(form,'button','Подготовить cloud-init')
  apply.type='submit'
  form.onsubmit=event=>{
    event.preventDefault()
    if(busy)return
    operation('cloudInit',{username:user.value,key:key.value.trim().split(/\s+/).slice(0,2).join(' ')})
  }
}

function renderWindowsConnectionSetup(box) {
    const windows=element(box,'details','','item')
    element(windows,'summary','Windows · RDP и OpenSSH')
    element(windows,'p','PowerShell Direct может включить RDP или запустить установленный OpenSSH Server. Нужен администратор установленной гостевой Windows. Правило входа создаётся для локальной подсети гостя.','muted')
    const form=element(windows,'form')
    const service=selectField(form,'Служба','service',[['RDP','rdp'],['OpenSSH Server','ssh']],'rdp')
    const login=element(element(form,'label','Администратор гостевой Windows'),'input')
    const password=element(element(form,'label','Пароль гостевой Windows'),'input')
    Object.assign(login,{required:true,maxLength:100,autocomplete:'off'})
    Object.assign(password,{required:true,maxLength:100,type:'password',autocomplete:'off'})
    const apply=element(form,'button','Настроить в гостевой ОС')
    apply.type='submit'
    form.onsubmit=event=>{
      event.preventDefault()
      if(busy)return
      const secret=password.value
      password.value=''
      operation('guestSetup',{service:service.value,username:login.value,password:secret})
    }
}

function selectField(form,label,name,items,value) {
  const select=element(element(form,'label',label),'select')
  select.name=name
  select.append(...items.map(([text,key])=>new Option(text,key)))
  select.value=value
  return select
}

async function loadGraphics(box) {
  const progress=element(box,'p','Проверяем возможности Hyper‑V…','muted')
  try {
    const data=await request('gpu',undefined,'GET')
    progress.remove()
    if(data.hostModels.length) element(box,'p','GPU хоста · '+data.hostModels.join(', '))
    if(data.error) element(box,'p',data.error,'warning')
    else element(box,'p','Устройств, которые Hyper‑V возвращает в списке GPU-P: '+data.detected)
    if(data.client){
      element(box,'p','GPU-P на Windows 11 Pro — экспериментальный режим. Сохранение квоты в Hyper‑V проверено, ускорение в гостевой ОС зависит от совместимости драйверов.','warning')
      const docs=element(box,'a','Требования Microsoft к GPU-P')
      docs.href='https://learn.microsoft.com/en-us/troubleshoot/windows-server/virtualization/troubleshoot-hyper-v-gpu-assignment-partitioning-passthrough-issues'
      docs.target='_blank'
      docs.rel='noopener'
    }
    if(!data.adapters.length) element(box,'p','У этой ВМ нет адаптера GPU-P.')
    for(const device of data.adapters) {
      element(box,'p','Квота VRAM в единицах драйвера · минимум '+device.minimum+' · цель '+device.optimal+' · предел '+device.maximum)
    }
    if(data.canEdit){
      element(box,'p','Проценты относятся к верхней границе квоты драйвера. Они не гарантируют конкретный объём выделенной VRAM в ГиБ.','muted')
      const current=data.adapters[0]
      const percentage=(value,fallback)=>Math.min(100,Math.max(1,Math.round(value??fallback)))
      const config=formFor(box,'gpuQuota',data=>({
        targetPercent:Number(data.get('targetPercent')),
        limitPercent:Number(data.get('limitPercent'))
      }),true,current?'Сохранить квоту':'Подключить GPU-P')
      const target = window.resourceField(config.fields,'Целевая квота VRAM, %','targetPercent',percentage(current?.targetPercent,25),1,100)
      const limit = window.resourceField(config.fields,'Верхний предел VRAM, %','limitPercent',percentage(current?.limitPercent,50),target.valueAsNumber,100)
      target.oninput=()=>{if(target.validity.valid)limit.setBounds(target.valueAsNumber,100)}
      config.save()
    }else if(!data.error){
      element(box,'p','Изменение квоты доступно на выключенной ВМ второго поколения при наличии одного доступного GPU-P устройства.','muted')
    }
    if(data.canRemove){
      const controls=element(box,'div','','item')
      actionButton(controls,'Отключить GPU-P','gpuRemove',{question:'Удалить графический адаптер GPU-P из конфигурации ВМ?'})
    }
  } catch(error) {
    progress.textContent=error.message
    progress.className='error'
  }
}

async function load() {
  render(await request('details', undefined, 'GET'))
}

if (/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id)) {
  tabMenu()
  load().then(() => status('')).catch(error => status(error.message, true))
} else {
  status('Виртуальная машина не указана.', true)
}
