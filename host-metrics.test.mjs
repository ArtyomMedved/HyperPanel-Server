import {execFileSync} from 'node:child_process'
import {history} from './monitoring.mjs'
import assert from 'node:assert/strict'
import {fileURLToPath} from 'node:url'

if(process.platform==='win32'){
  const file=fileURLToPath(new URL('./scripts/host-metrics.ps1',import.meta.url))
  const valid=x=>Number.isFinite(x)&&x>=0
  const percent=x=>valid(x)&&x<=100
  for(const flags of [[],['-TestNative']]){
    const raw=execFileSync(process.env.HYPERPANEL_PWSH||'pwsh.exe',
      ['-NoProfile','-NonInteractive','-File',file,...flags],
      {windowsHide:true,timeout:12000,maxBuffer:256*1024,encoding:'utf8'})
    const m=JSON.parse(raw)
    assert(percent(m.cpu.load))
    assert(m.cpu.logical.length>0 && m.cpu.logical.every(percent))
    if(m.cpu.threads) assert.equal(m.cpu.logical.length,m.cpu.threads)
    for(const k of ['available','committed','limit','cache','paged','nonpaged','free','standby','modified','pagesIn','pagesOut'])
      assert(valid(m.memory[k]),k)
    assert(m.memory.limit>=m.memory.committed && m.memory.available>0)
    assert(m.processes.length>0 && m.processes.length<=90)
    assert.equal(new Set(m.processes.map(p=>p.pid)).size,m.processes.length)
    assert(m.processes.every(p=>p.name && p.pid>0 && valid(p.memory) && percent(p.cpu) && valid(p.io)))
    assert(m.processes.some(p=>p.memory>0))
    assert(m.disks.length && m.disks.every(d=>valid(d.read)&&valid(d.write)&&percent(d.load)))
    assert(m.network.length && m.network.every(n=>valid(n.received)&&valid(n.sent)))
    const db=history(':memory:')
    db.add(m)
    for(const hours of [1,24,168,720]){
      const [row]=db.list(hours).rows
      assert.equal(row.cpu,m.cpu.load)
      assert.equal(row.ram,m.memory.available)
      for(const k of ['read','write','received','sent']) assert(valid(row[k])&&row[k]===row[k+'Peak'],k)
    }
    console.log(flags.length?'native':'auto',m.cpu.logical.length,m.disks.length,m.network.length,m.processes.length,'history OK')
  }
}
