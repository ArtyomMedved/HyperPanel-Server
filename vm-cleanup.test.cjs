const {webkit,chromium}=require('playwright')
const assert=require('node:assert/strict')
const origin='https://server.example.ts.net'
const id='726cc970-a004-483f-94cb-32412a03663e'
const base='/api/vms/'+id+'/'
async function test(engine){
  const browser=await engine.launch()
  try{
    const page=await browser.newPage()
    page.setDefaultTimeout(5000)
    const calls=[],errors=[]
    let registered=true,override={}
    const plan={id,name:'HPReuse',bytes:2097152,files:[{path:'D:\\Virtual Hard Disks\\sample.vhdx',bytes:2097152}],kept:['shared.vhdx'],token:'A'.repeat(64)}
    page.on('pageerror',e=>errors.push(e.message))
    await page.route('**/*',r=>{
      const req=r.request(),path=new URL(req.url()).pathname
      if(['/vms','/storage'].includes(path))return r.fulfill({contentType:'text/html',path:'index.html'})
      if(['/app.js','/panel.js','/panel.css','/iso.js','/host-monitor.js'].includes(path))return r.fulfill({path:path.slice(1)})
      if(path==='/api/status')return r.fulfill({json:{hostName:'test',machines:registered?[{Id:id,State:'Off',Name:plan.name}]:[],disks:[],images:[]}})
      if(path===base+'purgePreview')return r.fulfill({json:{...plan,registered,...override}})
      if(path==='/api/leftovers')return r.fulfill({json:{items:[plan],warnings:[]}})
      if(req.method()==='POST'){
        calls.push([path,req.postDataJSON()])
        registered=false
        return r.fulfill({json:[{count:1,bytes:plan.bytes}]})
      }
      return r.fulfill({status:204})
    })
    const click=name=>page.getByRole('button',{name,exact:true}).click()
    await page.goto(origin+'/vms')
    await page.locator('.vm-results summary').click()
    for(const invalid of [{id:'other'},{registered:null},{registered:false},{token:''},
                          {bytes:0},{files:[null]},{kept:null},{name:''}]){
      override=invalid
      await page.locator('#status').evaluate(el=>el.textContent='')
      await click('Удалить полностью')
      await page.waitForFunction(()=>document.querySelector('#status.warning')?.textContent)
      assert.equal(await page.locator('dialog[open]').count(),0)
      assert.deepEqual(calls,[])
    }
    override={id:id.toUpperCase()}
    await click('Удалить полностью')
    const message=await page.innerText('dialog p')
    for(const word of ['HPReuse','sample.vhdx','shared.vhdx','2 МиБ','необратимо'])assert(message.includes(word))
    await click('Отмена')
    assert.deepEqual(calls,[])
    await click('Удалить полностью')
    await click('Подтвердить')
    await page.waitForSelector('text=Удалено файлов')
    assert.deepEqual(calls,[[base+'purge',{token:plan.token}]])
    await page.goto(origin+'/storage')
    await click('Проверить остатки')
    override={registered:true}
    await click('Очистить')
    await page.waitForFunction(()=>document.querySelector('#status.warning')?.textContent)
    assert.equal(await page.locator('dialog[open]').count(),0)
    assert.equal(calls.length,1)
    override={}
    await click('Очистить')
    await click('Подтвердить')
    await page.waitForSelector('text=Удалено файлов')
    assert.deepEqual(calls[1],[base+'cleanup',{token:plan.token}])
    assert.deepEqual(errors,[])
    console.log(engine.name(),'preview, cancel, purge, cleanup OK')
  }finally{await browser.close()}
}
;(async()=>{for(const engine of [webkit,chromium])await test(engine)})()
