process.env.COMPUTERNAME='TESTSERVER'
import {history,powerQueue} from './monitoring.mjs'
import assert from 'node:assert/strict'
import {setTimeout as delay} from 'node:timers/promises'
const h=history(':memory:')
const sample=(time,load)=>h.add({time,cpu:{load},memory:{available:123},gpus:[],network:[],disks:[]})
const now=1800000000000
sample(now-31*86400000,88)
sample(now-120000,20);sample(now-60000,40)
assert.equal(h.list(720,now).rows.length,1)
assert.equal(h.list(24,now).rows[0].cpu,30)
assert.equal(h.list(1,now).rows.length,2)
assert.equal(h.list(168,now).rows[0].gpu,null)
// A host clock correction must not pull future samples into an earlier bucket.
for(const hours of [1,24,168,720]){
  const store=history(':memory:')
  const start=now-hours*3600000
  const add=(time,load)=>store.add({time,cpu:{load},memory:{available:0},gpus:[],network:[],disks:[]})
  add(start-1,91)
  add(start,0)
  add(now-1,20)
  add(now,40)
  add(now+1,99)
  // Reinsert the oldest boundary after the clock moved back past the last sample.
  add(start,0)
  const result=store.list(hours,now)
  assert.equal(result.rows.reduce((n,r)=>n+r.n,0),3)
  assert.equal(Math.max(...result.rows.map(r=>r.cpuPeak)),40)
  assert.equal(result.rows[0].cpu,0)
  assert.equal(result.rows.at(-1).cpu,40)
  assert.equal(result.asOf,now)
  assert.equal(store.list(hours,now+1).rows.at(-1).cpuPeak,99)
}
const seen=[],p=powerQueue(a=>seen.push(a),10)
assert.throws(()=>p.request('shutdown','wrong'))
p.request('shutdown','TESTSERVER')
assert.throws(()=>p.request('restart','TESTSERVER'))
p.request('cancel')
await delay(30)
assert.deepEqual(seen,[])
p.request('restart','TESTSERVER')
await delay(30)
assert.deepEqual(seen,['restart'])
console.log('OK')
