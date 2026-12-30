const assert = require('node:assert/strict')
const {chromium,webkit} = require('playwright')
const origin = 'https://inventory.example.invalid'

function vm(n,Name,State,CPUUsage,ram,ProcessorCount) {
  return {Id:'10000000-0000-4000-8000-'+String(n).padStart(12,'0'),
    Name,State,CPUUsage,MemoryAssigned:ram*2**30,ProcessorCount,Generation:2,Busy:false}
}

async function test(engine) {
  const browser = await engine.launch()
  try {
    const page = await browser.newPage({serviceWorkers:'block',viewport:{width:1360,height:850}})
    page.setDefaultTimeout(5000)
    const calls = [], errors = []
    const machines = [
      vm(1,'Ubuntu 24.04','Paused',0,2,2),
      vm(2,'Build 10','Running',8,8,6),
      vm(3,'Windows 11 Pro','Saved',0,0,4),
      vm(4,'Build 2','Running',42,4,4),
      vm(5,'Debian 12','Off',0,0,2)
    ]
    let reads = 0
    page.on('pageerror',e=>errors.push(e.message))
    await page.route('**/*',route=>{
      const req = route.request()
      const url = new URL(req.url()), path = url.pathname
      if (url.origin !== origin || req.method() !== 'GET') {
        calls.push([req.method(),path])
        return route.abort()
      }
      if (path === '/vms') return route.fulfill({path:'index.html'})
      if (['/panel.js','/app.js','/panel.css','/iso.js','/host-monitor.js'].includes(path))
        return route.fulfill({path:path.slice(1)})
      if (path === '/api/status') {
        reads++
        return route.fulfill({json:{hostName:'Home PC',machines}})
      }
      return route.fulfill({status:204})
    })
    const search = page.locator('#vm-search')
    const state = page.locator('#vm-state')
    const sort = page.locator('#vm-sort')
    const rows = page.locator('#content tbody tr:visible')
    const names = () => rows.locator('td:first-child a').allTextContents()
    const row = name => rows.filter({has:page.getByRole('link',{name,exact:true})})
    const button = name => page.getByRole('button',{name,exact:true})
    const fits = async () => {
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth))
      for (const item of [search,state,sort,rows.first(),rows.last()]) {
        const rect = await item.boundingBox()
        assert(rect && rect.x>=0 && rect.x+rect.width<=375.5, 'clipped inventory item')
      }
    }
    await page.goto(origin+'/vms')
    await search.waitFor()
    assert.equal(await search.getAttribute('type'),'search')
    assert.deepEqual(await names(),['Build 2','Build 10','Debian 12','Ubuntu 24.04','Windows 11 Pro'])
    await page.setViewportSize({width:375,height:812})
    await fits()
    // A wide grid column can still contain a table cell stuck at 26% width.
    const build = row('Build 10').locator('td:first-child')
    assert((await build.boundingBox()).width>=110, 'first column collapses on mobile')
    const off = row('Debian 12')
    const more = off.locator('details summary',{hasText:'Ещё'})
    assert.equal(await rows.getByText('Удалить полностью',{exact:true}).count(),1)
    assert(!await button('Удалить полностью').isVisible())
    await more.click()
    assert(await off.locator('details').getByText('Удалить полностью',{exact:true}).isVisible())
    assert(await off.locator('details').getByText('Снять с регистрации',{exact:true}).isVisible())
    await fits()
    await off.getByText('Настройки',{exact:true}).press('Escape')
    assert(!await button('Удалить полностью').isVisible())
    assert(await more.evaluate(el=>document.activeElement===el))
    await sort.selectOption('cpu')
    assert.deepEqual((await names()).slice(0,2),['Build 2','Build 10'])
    await sort.selectOption('memory')
    assert.deepEqual((await names()).slice(0,3),['Build 10','Build 2','Ubuntu 24.04'])
    for (const [key,label] of [['Paused','Ubuntu 24.04'],['Saved','Windows 11 Pro'],['Off','Debian 12']]) {
      await state.selectOption(key)
      assert.deepEqual(await names(),[label])
    }
    await state.selectOption('Running')
    await search.fill('bUiLD')
    assert.deepEqual(await names(),['Build 10','Build 2'])
    await search.fill('build 1')
    assert.deepEqual(await names(),['Build 10'])
    assert.equal(reads,1)
    machines[1].Name='Build 11'
    machines[4].Busy=true
    machines[4].Status='Экспорт'
    await button('Обновить').click()
    await row('Build 11').waitFor()
    assert.equal(await search.inputValue(),'build 1')
    assert.equal(await state.inputValue(),'Running')
    assert.equal(await sort.inputValue(),'memory')
    await search.fill('missing')
    assert.equal(await rows.count(),0)
    await button('Сбросить фильтры').click()
    assert.equal(await search.inputValue(),'')
    assert.equal(await state.inputValue(),'')
    assert.equal(await rows.count(),5)
    await state.selectOption('Busy')
    assert.deepEqual(await names(),['Debian 12'])
    const actions = await rows.locator('button:enabled').allTextContents()
    assert(!actions.some(name=>/Запустить|Удалить полностью|Снять с регистрации/.test(name)))
    assert.equal(reads,2)
    assert.deepEqual(calls,[])
    assert.deepEqual(errors,[])
    console.log(engine.name(),'VM inventory and compact actions OK')
  } finally { await browser.close() }
}
;(async()=>{for(const engine of [chromium,webkit])await test(engine)})()
