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
