const {webkit,chromium}=require('playwright')
const assert=require('node:assert/strict')
async function test(engine){
  const browser=await engine.launch()
  try{
    const page=await browser.newPage()
    page.setDefaultTimeout(4000)
    const errors=[]
    page.on('pageerror',error=>errors.push(error.message))
    await page.route('**/*',route=>route.fulfill({contentType:'text/html',
      body:['title','context','actions','content','status'].map(id=>'<div id="'+id+'"></div>').join('')}))
    await page.goto('https://panel.example.invalid/history')
    await page.evaluate(()=>{
      window.pending=[]
      window.fetch=url=>new Promise(resolve=>window.pending.push({url,resolve}))
    })
    await page.addScriptTag({path:'panel.js'})
    const finish=(index,hours,load)=>page.evaluate(async({index,hours,load})=>{
      const {url,resolve}=window.pending[index]
      if(url!=='/api/host/history?hours='+hours)throw Error('Wrong period')
      const asOf=1800000000000
      const step=({1:1,24:5,168:30,720:120})[hours]*60000
      resolve(load===null ? Response.json({error:'Unavailable'},{status:503}) :
        Response.json({asOf,step,rows:[{n:1,t:asOf,cpu:load,cpuPeak:load}]}))
      await new Promise(done=>setTimeout(done,0))
    },{index,hours,load})
    const period=page.locator('select')
    const refresh=page.locator('button')
    const status=page.locator('#status')
    const caption=page.locator('article p').first()
    await period.selectOption('1')
    await finish(1,1,25)
    await finish(0,24,null)
    assert.equal(await status.textContent(),'')
    assert.match(await caption.textContent(),/25 %/)
    await refresh.click()
    await finish(2,1,null)
    assert.match(await caption.textContent(),/25 %/)
    assert.match(await status.textContent(),/Unavailable/)
    await period.selectOption('168')
    assert.equal(await page.locator('canvas').count(),0)
    await finish(3,168,null)
    assert.equal(await page.locator('canvas').count(),0)
    assert.doesNotMatch(await page.locator('#content').textContent(),/Загружаем/)
    await refresh.click()
    await period.selectOption('720')
    await finish(5,720,70)
    await finish(4,168,10)
    assert.equal(await status.textContent(),'')
    assert.match(await caption.textContent(),/70 %/)
    assert.equal(await page.locator('canvas').evaluate(canvas=>canvas.getContext('2d').getImageData(676,130,1,1).data[3]),255)
    assert.deepEqual(errors,[])
    console.log(engine.name(),'history refresh OK')
  }finally{await browser.close()}
}
;(async()=>{for(const engine of [webkit,chromium])await test(engine)})().catch(err=>{console.error(err);process.exitCode=1})
