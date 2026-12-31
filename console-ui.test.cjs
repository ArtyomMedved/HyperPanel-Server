const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const {chromium, webkit} = require('playwright')
const read = file => fs.readFileSync(path.join(__dirname, file), 'utf8')

// A single in-memory frame in the two HTTPS formats. No live desktop or input.
function mockStream(host) {
  const canvas = document.createElement('canvas')
  canvas.width = 1280
  canvas.height = 720
  const ctx = canvas.getContext('2d')
  const fill = ctx.createLinearGradient(0, 0, canvas.width, canvas.height)
  fill.addColorStop(0, '#193f61')
  fill.addColorStop(1, '#1b706d')
  ctx.fillStyle = fill
  ctx.fillRect(0, 0, canvas.width, canvas.height)
  ctx.fillStyle = '#d1fff6'
  ctx.font = '32px sans-serif'
  ctx.textAlign = 'center'
  ctx.fillText(host ? 'Windows 11 Pro' : 'Debian 12', 640, 360)
  const jpeg = atob(canvas.toDataURL('image/jpeg').split(',')[1])
  const offset = host ? 20 : 4
  const bytes = new Uint8Array(offset + jpeg.length)
  const view = new DataView(bytes.buffer)
  view.setUint32(0, bytes.length - 4)
  if (host) [1280,720,0,0,1280,720,65535,65535].forEach((value,i) => view.setUint16(4+i*2,value))
  bytes.set(Uint8Array.from(jpeg, c => c.charCodeAt(0)), offset)
  window.sent = []
  window.streams = []
  window.fetch = async (url, opts) => {
    if (url.endsWith('consoleInput')) window.sent.push(...JSON.parse(opts.body).events)
    if (url.endsWith('/stream-low') || url.endsWith('/stream')) {
      window.streams.push(url)
      return new Response(new ReadableStream({start(controller) { controller.enqueue(bytes) }}),
        {headers:{'X-HyperPanel-View':'test'}})
    }
    return new Response(null, {status:204})
  }
}

async function test(browser, host, width) {
  const page = await browser.newPage({viewport:{width,height:width < 640 ? 780 : 800}, serviceWorkers:'block'})
  page.setDefaultTimeout(4500)
  const errors = []
  page.on('pageerror', error => errors.push(error.message))
  const html = read('console.html')
  await page.route('https://panel.invalid/**', route => {
    const file = new URL(route.request().url()).pathname
    if (file === '/console.js' || file === '/app.js')
      return route.fulfill({contentType:'text/javascript',body:read(file.slice(1))})
    if (file === '/console' || file === '/host-desktop')
      return route.fulfill({contentType:'text/html',body:host ? html.replace('<body>','<body data-console="host">') : html})
    return route.fulfill({status:404})
  })
  await page.addInitScript(mockStream, host)
  const id = '11111111-1111-4111-8111-111111111111'
  await page.goto('https://panel.invalid/' + (host ? 'host-desktop' : 'console?id='+id+'&name=Debian%2012'))
  await page.waitForSelector('#display[data-state=live]')
  assert.equal(await page.textContent('h1'), host ? 'Рабочий стол сервера' : 'Debian 12')
  assert.equal(await page.getAttribute('#back','href'), host ? '/' : '/vms')
  async function checkLayout() {
    assert(await page.evaluate(() => {
      const frame = document.querySelector('#frame').getBoundingClientRect()
      const screen = document.querySelector('#display').getBoundingClientRect()
      return document.documentElement.scrollWidth <= innerWidth && frame.width > 0 &&
        Math.abs(frame.width/frame.height - 16/9) < 0.01 &&
        frame.top >= screen.top && frame.bottom <= screen.bottom &&
        screen.top >= document.querySelector('header').getBoundingClientRect().bottom
    }))
  }
  await checkLayout()
  assert(!await page.isVisible('#extra-keys'))
  assert(!await page.isVisible('#settings'))
  await page.click('#keys-toggle')
  await checkLayout()
  assert.equal(await page.isVisible('#cad'), !host)
  assert.equal(await page.isDisabled('#escape'), host)
  await page.click('#focus')
  assert(await page.evaluate(() => document.activeElement.id === 'display'))
  await page.click('#escape')
  await page.waitForFunction(() => window.sent.some(e => e.kind === 'key' && e.key === 27))
  await page.click('#focus')
  if (host) await page.click('#focus')
  await page.keyboard.press('Shift+Escape')
  assert.equal(await page.isDisabled('#escape'), host)
  await page.click('#settings-toggle')
  assert(!await page.isVisible('#extra-keys'))
  assert.equal(await page.isVisible('#guest-access'), !host)
  await checkLayout()
  await page.selectOption('#quality','stream')
  await page.waitForFunction(() => window.streams.at(-1).endsWith('/stream'))
  await page.click('#reconnect')
  await page.waitForFunction(() => window.streams.length >= 3)
  await page.focus('#reconnect')
  await page.keyboard.press('Escape')
  assert(!await page.isVisible('#settings'))
  assert(await page.evaluate(() => document.activeElement.id === 'settings-toggle'))
  assert.deepEqual(errors, [])
  await page.close()
}

;(async () => {
  for (const engine of [chromium, webkit]) {
    const browser = await engine.launch()
    try {
      for (const host of [false,true]) for (const width of [1280,375]) await test(browser, host, width)
      console.log(engine.name(), 'VM and host controls OK')
    } finally { await browser.close() }
  }
})().catch(error => { console.error(error); process.exitCode = 1 })
