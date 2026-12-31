const { chromium, webkit } = require('playwright')
const assert = require('node:assert/strict')
const fs = require('node:fs')

async function test(engine) {
  const browser = await engine.launch()
  try {
    const page = await browser.newPage()
    page.setDefaultTimeout(4000)
    const errors = []
    page.on('pageerror', error => errors.push(error.message))
    await page.setContent(fs.readFileSync('console.html','utf8').replace('<body>', '<body data-console="host">'))
    await page.evaluate(() => {
      // Keep video pending. Only the HTTPS input endpoint completes.
      window.fetch = async path => {
        if (!path.endsWith('/consoleInput')) return new Promise(() => {})
        return new Promise(resolve => { window.answer = resolve })
      }
    })
    await page.addScriptTag({path:'console.js'})
    await page.evaluate(() => {
      connected = control = true
      ticket = 'test'
    })
    async function batch(kind, failure, newerMessage, reconnect = false) {
      return page.evaluate(async ({kind, failure, newerMessage, reconnect}) => {
        const status = document.getElementById('inputStatus')
        pendingInput.push({event:{kind}, time:performance.now()})
        const done = flushInput()
        if (reconnect) stream = new AbortController()
        if (newerMessage) status.textContent = newerMessage
        window.answer(new Response(JSON.stringify({error:failure}), {status:failure ? 503 : 200}))
        await done
        return status.textContent
      }, {kind, failure, newerMessage, reconnect})
    }
    for (const kind of ['key','scroll','move','drag','up']) {
      assert.equal(await batch('key','Temporary failure'), 'Temporary failure')
      assert.equal(await batch(kind), '', kind)
    }
    assert.equal(await batch('click'), 'Windows приняла клик.')
    assert.equal(await batch('move'), 'Windows приняла клик.')
    assert.equal(await batch('down','Rejected'), 'Rejected')
    assert.equal(await batch('up',null,'New warning'), 'New warning')
    assert.equal(await batch('click',null,'Queue full'), 'Queue full')
    assert.equal(await batch('key','Old failure','Reconnected',true), 'Reconnected')
    assert.deepEqual(errors, [])
    console.log(engine.name(), 'HTTPS input status OK')
  } finally {
    await browser.close()
  }
}

Promise.all([chromium, webkit].map(test)).catch(error => { console.error(error); process.exitCode = 1 })
