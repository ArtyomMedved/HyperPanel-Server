'use strict';

window.panelFileSize = bytes => bytes ? (bytes/2**20).toLocaleString('ru',{maximumFractionDigits:2})+' МиБ' : '0 Б'
window.confirmPanelPurge = (plan,id,registered) => {
  const text = value => typeof value==='string' && value.trim().length>0
  const size = value => Number.isSafeInteger(value) && value>=0
  if (!text(id) || !text(plan?.id) || plan.id.toLowerCase()!==id.toLowerCase() ||
      typeof registered!=='boolean' || plan.registered!==registered)
    throw Error('Состояние ВМ изменилось. Обнови страницу и проверь выбранную ВМ.')
  if (!text(plan.name) || !Array.isArray(plan.files) || !Array.isArray(plan.kept) ||
      !plan.kept.every(text) || !plan.files.every(f=>text(f?.path) && size(f.bytes)) ||
      !size(plan.bytes) || plan.files.reduce((sum,f)=>sum+f.bytes,0)!==plan.bytes ||
      !text(plan.token) || !/^[A-F0-9]{64}$/.test(plan.token))
    throw Error('Не удалось проверить список файлов. Обнови страницу и повтори проверку.')
  const action = plan.registered ? 'Полностью удалить ВМ' : 'Удалить остатки ВМ'
  const files = plan.files.map(f=>f.path+' ('+window.panelFileSize(f.bytes)+')')
  return window.confirmPanelAction([
    action+' «'+plan.name+'»? Это действие необратимо.',
    'Будет удалено файлов: '+files.length+' · '+window.panelFileSize(plan.bytes),
    ...files,...plan.kept.map(p=>'Сохранится подключённый диск '+p),
    'Библиотека ISO и резервные копии сохранятся.'
  ].join('\n'))
}

window.confirmPanelAction = (() => {
  let active
  return message => {
    if (active) return Promise.resolve(false)
    return new Promise(resolve => {
      const dialog = document.createElement('dialog')
      active = dialog
      dialog.className = 'action-dialog'
      dialog.setAttribute('aria-labelledby','action-dialog-title')
      dialog.setAttribute('aria-describedby','action-dialog-description')
      dialog.innerHTML = '<h2 id="action-dialog-title">Подтвердить действие</h2><p id="action-dialog-description"></p><div class="row"><button type="button" autofocus>Отмена</button><button type="button" class="primary">Подтвердить</button></div>'
      dialog.querySelector('p').textContent = message
      const [cancel,accept] = dialog.querySelectorAll('button')
      const previous = document.activeElement
      dialog.addEventListener('close', () => {
        active = undefined
        dialog.remove()
        previous?.focus()
        resolve(dialog.returnValue === 'accept')
      }, {once:true})
      cancel.onclick = () => dialog.close()
      accept.onclick = () => dialog.close('accept')
      document.body.append(dialog)
      try { dialog.showModal(); cancel.focus() }
      catch { active=undefined; dialog.remove(); resolve(false) }
    })
  }
})();

(() => {
  const state = document.querySelector('[data-host-state]')
  const help = document.querySelector('[data-install-help]')
  const button = document.querySelector('[data-install-button]')
  const installed = matchMedia('(display-mode: standalone)')
  const nativeDesktop = window.__HYPERPANEL_DESKTOP__ === true
  const logout = document.querySelector('[data-desktop-logout]')
  const promo = document.querySelector('[data-app-promo]')
  const platform = navigator.userAgentData?.platform || navigator.platform || ''
  const mobile = navigator.userAgentData?.mobile === true ||
    /Android|iPhone|iPad|iPod/i.test(navigator.userAgent) ||
    (platform === 'MacIntel' && navigator.maxTouchPoints > 1)
  const downloadable = location.protocol === 'https:' && location.hostname.endsWith('.ts.net')
  let prompt, timer, pending

  function showInstall() {
    const standalone = nativeDesktop || installed.matches || navigator.standalone === true
    for (const link of document.querySelectorAll('[data-browser-only]')) link.hidden = standalone
    if (promo) promo.hidden = standalone || location.pathname !== '/'
    if (!help) return
    button.hidden = standalone || !prompt
    document.querySelector('[data-install-steps]').hidden = standalone
    help.textContent = standalone ? 'HyperPanel открыт как приложение.' :
      isSecureContext ? 'Панель откроется в отдельном окне. Для доступа из другой сети нужен Tailscale.' :
      'Для установки открой панель по HTTPS через Tailscale.'
  }
  window.addEventListener('beforeinstallprompt', event => {
    if (!button || nativeDesktop) return
    event.preventDefault()
    prompt = event
    showInstall()
  })
  window.addEventListener('appinstalled', () => { prompt = undefined; showInstall() })
  installed.addEventListener?.('change', showInstall)
  if (button) button.onclick = async () => {
    if (!prompt) return
    const invitation = prompt
    prompt = undefined
    try { await invitation.prompt() }
    catch { /* Browser-specific installation remains available in the help. */ }
    showInstall()
  }
  if (promo) {
    const intro = promo.querySelector('[data-promo-help]')
    const link = promo.querySelector('[data-promo-link]')
    if (mobile) intro.textContent = 'Добавь панель на главный экран, чтобы открывать её одним касанием.'
    else {
      intro.textContent = 'Скачай исходники Rust-клиента. Инструкция по сборке и установке есть для Windows, Linux и macOS.'
      link.textContent = 'Скачать Rust-клиент'
      link.href = '/app#desktop-build'
    }
  }
  const download = document.getElementById('desktop-source')
  if (download) {
    download.hidden = !downloadable
    document.getElementById('desktop-source-help').hidden = downloadable
    if (!mobile) {
      const currentPlatform = /^Win/i.test(platform) ? 'windows' :
        /^Mac/i.test(platform) ? 'mac' : /Linux/i.test(platform) ? 'linux' : ''
      const instructions = document.querySelector('[data-build-platform="' + currentPlatform + '"]')
      if (instructions) instructions.open = true
    }
    const feedback = document.querySelector('[data-build-feedback]')
    for (const copy of document.querySelectorAll('[data-copy-build]')) {
      copy.hidden = !navigator.clipboard
      copy.onclick = async () => {
        const commands = copy.closest('details').querySelector('pre').textContent.trim()
        try {
          await navigator.clipboard.writeText(commands)
          feedback.textContent = 'Команды скопированы.'
        } catch { feedback.textContent = 'Скопируй команды из блока вручную.' }
        feedback.hidden = false
      }
    }
  }
  showInstall()
  if (isSecureContext && 'serviceWorker' in navigator) {
    navigator.serviceWorker.register('/app-worker.js').catch(() => {})
  }

  function showState(label, kind) {
    state.textContent = label
    state.dataset.state = kind
  }
  async function check() {
    clearTimeout(timer)
    if (pending || document.hidden) return
    if (!navigator.onLine) { showState('Нет сети', 'down'); return }
    pending = true
    try {
      const result = await fetch('/api/reachability', {
        headers:{'X-HyperPanel':'1'}, cache:'no-store', signal:AbortSignal.timeout(4500)
      })
      if (result.status === 401 || result.status === 403) showState('Требуется вход', 'down')
      else if (result.status === 204) showState('Сервер на связи', 'up')
      else showState('Панель недоступна', 'down')
    } catch { showState('Нет связи с сервером', 'down') }
    finally {
      pending = false
      if (!document.hidden) timer = setTimeout(check, 20000)
    }
  }
  if (state) {
    window.addEventListener('online', check)
    window.addEventListener('offline', () => showState('Нет сети','down'))
    document.addEventListener('visibilitychange', check)
    check()
  }
  if (nativeDesktop && logout) {
    logout.hidden = false
    logout.onclick = async () => {
      logout.disabled = true
      try {
        const reply = await fetch('/desktop/logout',{
          method:'POST', cache:'no-store', signal:AbortSignal.timeout(4500)
        })
        if (!reply.ok) throw new Error('logout')
        location.assign('/desktop/login')
      } catch {
        showState('Не удалось выйти. Попробуй ещё раз.', 'down')
        logout.disabled = false
      }
    }
  }
})()

// A single submitted value, with a second, unnamed control for coarse changes.
window.resourceField = (parent, title, name, value, min, max) => {
  const box = document.createElement('div')
  box.className = 'resource-field'
  parent.append(box)
  const add = (tag, text='') => {
    const item = document.createElement(tag)
    item.textContent = text
    box.append(item)
    return item
  }
  const label = add('label', title)
  const id = 'resource-' + document.querySelectorAll('.resource-field').length
  const field = add('input')
  Object.assign(field, {type:'number', inputMode:'numeric', required:true, id, name, value})
  label.htmlFor = id
  const slider = add('input')
  slider.type = 'range'
  slider.setAttribute('aria-label',title + ' · шкала')
  const hint = add('small')
  hint.id = id + '-range'
  field.setAttribute('aria-describedby',hint.id)
  const note = add('small')
  note.setAttribute('role','status')
  const format = n => n.toLocaleString('ru')
  function display(message='') {
    const n = field.valueAsNumber
    slider.value = Number.isFinite(n) ? n : field.min
    note.textContent = message || (field.validity.rangeUnderflow || field.validity.rangeOverflow ||
      field.validity.stepMismatch ? 'Укажи целое число в пределах шкалы.' : '')
  }
  field.setBounds = (lower, upper) => {
    for (const control of [field,slider]) Object.assign(control,{min:lower,max:upper})
    slider.disabled = upper === lower
    hint.textContent = format(lower) + ' – ' + format(upper)
    display()
  }
  field.setBounds(min,max)
  field.addEventListener('input',()=>{
    if (/^0\d/.test(field.value)) field.value = field.value.replace(/^0+(?=\d)/,'')
    if (field.valueAsNumber > Number(field.max)) {
      field.value = field.max
      display('Выбран максимум для этого поля.')
    } else display()
  })
  // Reject decimal/exponent input and handle very long pastes before native
  // number inputs convert an overflowing value to the empty string.
  field.addEventListener('beforeinput',event=>{
    if (event.data && !/^\d+$/.test(event.data) && event.cancelable) event.preventDefault()
  })
  field.onpaste = event => {
    const raw = event.clipboardData.getData('text').trim()
    if (/^0\d+$/.test(raw) && Number(raw)<=Number(field.max)) {
      event.preventDefault()
      field.value = String(Number(raw))
      field.dispatchEvent(new Event('input',{bubbles:true}))
      return
    }
    if (!/^\d+$/.test(raw) || Number(raw)>Number(field.max)) {
      event.preventDefault()
      if (!/^\d+$/.test(raw)) {
        note.textContent = 'Вставь целое число без единиц измерения.'
        return
      }
      field.value = field.max
      field.dispatchEvent(new Event('input',{bubbles:true}))
      display('Выбран максимум для этого поля.')
    }
  }
  slider.oninput = () => {
    field.value = slider.value
    field.dispatchEvent(new Event('input',{bubbles:true}))
  }
  return field
}

window.resourceLimits = (host,generation) => {
  const limit = (n,cap) => Number.isSafeInteger(n) && n>0 ? Math.min(n,cap) : 0
  return {
    cpu:limit(host.hostCpu,Number(generation)===1 ? 64 : 2048),
    ram:limit(host.hostMemoryMiB,1048576),
    disk:limit(host.diskLimitGiB,2048)
  }
}

window.linkMemory = (startup,minimum,maximum,dynamic) => {
  const refresh = () => {
    for (const field of [minimum,maximum]) {
      field.disabled = !dynamic.checked
      field.parentElement.hidden = field.disabled
    }
    if (!startup.validity.valid) return
    const n = startup.valueAsNumber
    minimum.setBounds(32,n)
    maximum.setBounds(n,Number(maximum.max))
  }
  startup.addEventListener('input',refresh)
  dynamic.onchange = refresh
  refresh()
}
