const {webkit,chromium}=require('playwright')
const assert=require('node:assert/strict')

async function test(engine){
  const browser=await engine.launch()
  try{
    const page=await browser.newPage()
    page.setDefaultTimeout(4000)
    const errors=[]
    page.on('pageerror',error=>errors.push(error.message))
    await page.setContent('<main></main>')
    await page.addScriptTag({path:'host-monitor.js'})
    await page.evaluate(()=>{
      const sample=(load,name)=>({
        time:1800000000000+load*1000,cpu:{load,logical:[load]},memory:{available:load*2**20},
        processes:[{pid:1,name,memory:1000}],gpus:[{name:'GPU',load}],
        engines:[],disks:[{name:'Disk'}],network:[{name:'Network'}]
      })
      const replies=[503,sample(25,'First'),{...sample(80,'Invalid'),network:[null]},
        {time:0},503,sample(35,'Recovered'),{...sample(40,'Partial'),gpus:[],network:[]}]
      window.memory=[]
      window.fetch=async()=>{
        const value=replies.shift()
        return value===503?new Response(null,{status:503}):Response.json(value)
      }
      window.setTimeout=(fn,ms)=>{
        if(ms!==4000)throw Error('Unexpected interval')
        window.nextPoll=fn
        return 1
      }
      window.mountHostMonitor(document.querySelector('main'),v=>window.memory.push(v),2**30)
    })
    await page.waitForFunction(()=>typeof window.nextPoll==='function')
    const status=page.locator('main > p')
    const cpu=page.locator('.host-monitor-grid .metric').first()
    const poll=()=>page.evaluate(()=>window.nextPoll())
    assert.match(await status.textContent(),/недоступны/)
    await poll()
    assert.equal(await cpu.textContent(),'25%')
    for(let i=0;i<3;i++){
      await poll()
      assert.equal(await cpu.textContent(),'25%')
      assert.equal(await page.locator('tbody td').first().textContent(),'First')
      assert.match(await status.textContent(),/Показан замер/)
      assert(await status.evaluate(el=>el.classList.contains('warning')))
      assert.deepEqual(await page.evaluate(()=>window.memory),[25*2**20])
    }
    await poll()
    assert.equal(await cpu.textContent(),'35%')
    assert.equal(await page.locator('tbody td').first().textContent(),'Recovered')
    assert.deepEqual(await page.evaluate(()=>window.memory),[25*2**20,35*2**20])
    assert(!await status.evaluate(el=>el.classList.contains('warning')))
    await poll()
    assert.equal(await cpu.textContent(),'40%')
    assert.match(await status.textContent(),/сеть, GPU/)
    await page.evaluate(async()=>{
      let resolveSample
      const late=new Promise(resolve=>{resolveSample=resolve})
      window.fetch=async()=>({ok:true,json:()=>late})
      const pending=window.nextPoll()
      await Promise.resolve()
      window.fetch=async()=>new Response(null,{status:503})
      window.mountHostMonitor(document.createElement('section'),()=>{},2**30)
      resolveSample({time:1800000010000,cpu:{load:99,logical:[]},memory:{available:0},
        processes:[],gpus:[],engines:[],disks:[],network:[]})
      await pending
    })
    assert.equal(await cpu.textContent(),'40%')
    assert.deepEqual(await page.evaluate(()=>window.memory),[25*2**20,35*2**20,40*2**20])
    await page.evaluate(()=>{
      const sample={time:1800000000000,cpu:{load:10,logical:[10]},memory:{available:42},
        processes:[],gpus:[],engines:[],disks:[],network:[]}
      window.refreshList=async length=>{
        sample.processes=Array.from({length},(_,i)=>({
          pid:i+1,name:'P'+(i+1),cpu:i,memory:length-i,io:i===3?100:0
        })).reverse()
        await window.nextPoll()
      }
      window.fetch=async()=>Response.json(sample)
      const target=document.querySelector('main')
      target.replaceChildren()
      window.mountHostMonitor(target,()=>{},2**30)
    })
    const refresh=n=>page.evaluate(n=>window.refreshList(n),n)
    const toggle=page.locator('main button')
    const names=()=>page.locator('tbody td:first-child').allTextContents()
    await refresh(22)
    assert.equal((await names()).length,15)
    assert.equal((await names())[0],'P22')
    await page.locator('select').selectOption('memory')
    assert.equal((await names())[0],'P1')
    await toggle.click()
    assert.equal((await names()).length,22)
    assert.equal(await toggle.getAttribute('aria-expanded'),'true')
    await page.locator('select').selectOption('io')
    assert.deepEqual((await names()).slice(0,3),['P4','P1','P2'])
    await refresh(19)
    assert.equal((await names()).length,19)
    assert.equal((await names())[0],'P4')
    await refresh(0)
    assert(await toggle.isHidden())
    await refresh(15)
    assert(await toggle.isHidden())
    await refresh(90)
    assert.equal((await names()).length,90)
    await toggle.click()
    assert.equal((await names()).length,15)
    assert.equal(await toggle.getAttribute('aria-expanded'),'false')
    assert.match(await page.locator('main').textContent(),/15 из 90 в замере/)
    assert.deepEqual(errors,[])
    console.log(engine.name(),'monitor recovery and process sorting OK')
  }finally{await browser.close()}
}
;(async()=>{for(const engine of [webkit,chromium])await test(engine)})().catch(err=>{console.error(err);process.exitCode=1})
