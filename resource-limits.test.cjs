const assert = require('node:assert/strict')
const {chromium,webkit} = require('playwright')
const origin = 'https://panel.example.invalid'
const id = '726cc970-a004-483f-94cb-32412a03663e'
const base = '/api/vms/'+id+'/'
const GiB = 2**30

async function test(engine) {
  const browser = await engine.launch()
  try {
    const page = await browser.newPage({serviceWorkers:'block', viewport:{width:1280,height:900}})
    page.setDefaultTimeout(5000)
    const calls = [], errors = []
    const host = {hostName:'Home PC', hostMemoryMiB:6144, hostCpu:12, diskLimitGiB:96}
    const machine = {Id:id, Name:'Studio', Generation:2, State:'Off'}
    const disk = {file:'Studio.vhdx', slot:'SCSI:0:1', capacity:32*GiB, fileSize:14*GiB, canGrow:true, growLimitGiB:53}
    page.on('pageerror', e=>errors.push(e.message))
    await page.route('**/*', route=>{
      const req = route.request()
      const {pathname:path} = new URL(req.url())
      if (path==='/vms/new' || path==='/vm')
        return route.fulfill({contentType:'text/html',path:path==='/vm'?'vm.html':'index.html'})
      if (['/app.js','/panel.js','/vm.js','/panel.css','/iso.js','/host-monitor.js'].includes(path))
        return route.fulfill({path:path.slice(1)})
      if (path==='/api/status') return route.fulfill({json:{...host,machines:[],disks:[],images:[],switches:[]}})
      if (path===base+'details') return route.fulfill({json:{
        ...host,machine,general:{startDelay:0},cpu:{count:2,maximum:100},
        memory:{dynamic:true,minimum:512,startup:2048,maximum:4096},
        disks:[disk],adapters:[],switches:[],dvds:[],checkpoints:[]
      }})
      if (req.method()==='POST') {
        calls.push([path,req.postDataJSON()])
        return route.fulfill({json:[machine]})
      }
      return route.fulfill({status:204})
    })
    const button = name=>page.getByRole('button',{name,exact:true})
    const next = ()=>button('Далее').click()
    async function save(name) {
      const completed = page.waitForResponse(res=>res.request().method()==='POST')
      await button(name).click()
      await completed
      await page.waitForFunction(()=>!document.querySelector('main[aria-busy]') &&
        document.querySelector('#status').textContent.includes('обновлено'))
    }
    const field = name=>page.locator('#content input[type=number][name="'+name+'"]:visible')
    const section = async name=>{
      await page.goto(origin+'/vm?id='+id+'&section='+name)
      await page.locator('#content article:visible').waitFor()
    }
    const wizard = async generation=>{
      await page.goto(origin+'/vms/new')
      await page.locator('#content form input').first().fill('Studio')
      await next()
      await page.locator('#content select').selectOption(String(generation))
      await next()
    }
    const paste = (input,raw)=>input.evaluate((el,text)=>{
      // Simulate clipboard data without touching the machine's clipboard.
      const event = new Event('paste',{cancelable:true,bubbles:true})
      Object.defineProperty(event,'clipboardData',{value:{getData:()=>text}})
      return !el.dispatchEvent(event)
    },raw)
    async function bounds(input,min,max) {
      assert.equal(await input.getAttribute('min'),String(min))
      assert.equal(await input.getAttribute('max'),String(max))
      const group = input.locator('..')
      const slider = group.locator('input[type=range]')
      assert.equal(await slider.getAttribute('max'),String(max))
      await input.fill(String(min-1))
      assert.equal(await input.evaluate(el=>el.checkValidity()),false)
      await input.fill(String(min))
      assert.equal(await input.evaluate(el=>el.checkValidity()),true)
      assert.equal(await paste(input,'0'.repeat(4096)+min),true)
      assert.equal(await input.inputValue(),String(min))
      assert.equal(await paste(input,'1e6'),true)
      assert.equal(await input.inputValue(),String(min))
      assert.equal(await paste(input,'9'.repeat(4096)),true)
      assert.equal(await input.inputValue(),String(max))
      assert(await group.locator('[role=status]').isVisible())
      await slider.press('Home')
      assert.equal(await input.inputValue(),String(min))
      await input.focus()
      await input.selectText()
      await page.keyboard.insertText('9'.repeat(50))
      assert.equal(await input.inputValue(),String(max))
      assert.equal(await slider.inputValue(),String(max))
      assert.equal(await input.evaluate(el=>el.checkValidity()),true)
    }
    const fits = async ()=>{
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'layout overflows viewport')
    }

    await wizard(2)
    await bounds(field('cpuCount'),1,12)
    await bounds(field('cpuLimit'),1,100)
    await bounds(field('memoryMiB'),512,6144)
    assert.equal(await field('memoryMax').evaluate(el=>el.checkValidity()),false)
    await page.locator('#content input[type=checkbox]').uncheck()
    assert.equal(await field('memoryMax').count(),0)
    await page.locator('#content input[type=checkbox]').check()
    await field('memoryMiB').fill('3072')
    await bounds(field('memoryMin'),32,3072)
    await bounds(field('memoryMax'),3072,6144)
    await field('memoryMin').fill('1024')
    await fits()
    await next()
    await next()
    await bounds(field('diskGiB'),8,96)
    await next()
    await next()
    await next()
    await button('Создать ВМ').click()
    await page.waitForURL(origin+'/vm?id='+id)
    assert.equal(calls.length,1)
    assert.equal(calls[0][0],'/api/vms')
    const draft = calls[0][1]
    assert.deepEqual([draft.cpuCount,draft.cpuLimit,draft.memoryMiB,draft.memoryMin,draft.memoryMax,draft.diskGiB],
      [12,100,3072,1024,6144,96])

    machine.Generation=1
    host.hostCpu=128
    await wizard(1)
    await bounds(field('cpuCount'),1,64)
    await section('cpu')
    await bounds(field('count'),1,64)
    await save('Сохранить')
    assert.deepEqual(calls.at(-1),[base+'cpu',{count:64,maximum:100}])

    await section('memory')
    await bounds(field('startup'),128,6144)
    await field('startup').fill('2048')
    await bounds(field('minimum'),32,2048)
    await bounds(field('maximum'),2048,6144)
    await page.setViewportSize({width:375,height:812})
    await fits()
    await section('storage')
    await bounds(field('capacity'),33,53)
    await bounds(field('size'),8,96)
    await fits()
    await save('Увеличить')
    assert.deepEqual(calls.at(-1),[base+'growDisk',{slot:disk.slot,sizeGiB:53}])

    await field('size').fill('96')
    await save('Добавить VHDX')
    assert.deepEqual(calls.at(-1),[base+'addDisk',{sizeGiB:96}])

    host.diskLimitGiB=disk.growLimitGiB=0
    await wizard(2)
    await fits()
    await next()
    await next()
    const createDisk = page.locator('#content input[type=checkbox]')
    assert(await createDisk.isDisabled())
    assert.equal(await createDisk.isChecked(),false)
    await next()
    await next()
    await next()
    assert.match(await page.innerText('#content'),/Без диска/)

    host.hostMemoryMiB=host.hostCpu=0
    await wizard(2)
    assert(await button('Далее').isDisabled())
    assert(await button('Назад').isEnabled())
    for (const key of ['cpu','memory','storage']) {
      await section(key)
      if (key==='storage') assert.equal(await page.locator('#content form:visible').count(),0)
      else assert(await button('Сохранить').isDisabled())
    }
    assert.equal(calls.length,4)
    assert.deepEqual(errors,[])
    console.log(engine.name(),'wizard and settings limits OK')
  } finally { await browser.close() }
}
;(async()=>{for(const engine of [chromium,webkit]) await test(engine)})()
