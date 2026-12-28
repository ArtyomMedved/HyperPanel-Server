import {inputQueue} from './rtc.mjs'
import assert from 'node:assert/strict'
import {setTimeout as delay} from 'node:timers/promises'
const seen=[],acks=[]
const res={destroyed:false,destroy(){this.destroyed=true},write(line){acks.push(JSON.parse(line));return true}}
const push=inputQueue(res,async event=>{seen.push(event.kind);await delay(5)})
const send=(seq,kind,Channel=kind==='move'?'motion':'input')=>push(JSON.stringify({Channel,Payload:{seq,event:{kind}}}))
send(1,'key')
send(3,'move')
send(2,'move')
send(4,'move')
send(5,'click')
send(5,'click')
send(4,'move')
send(6,'key')
await delay(80)
assert.deepEqual(seen,['key','click','key'])
assert.deepEqual(acks.map(a=>a.seq),[1,5,6])
send(7,'scroll')
send(8,'key')
send(9,'key','motion')
assert(res.destroyed)
await delay(25)
assert.equal(seen.length,4)
console.log('OK')

const actions=[]
const channel={destroyed:false,destroy(){this.destroyed=true},write(){return true}}
const dragInput=inputQueue(channel,async e=>{actions.push(e.kind);await delay(5)})
for(const [seq,kind] of ['down','drag','drag','hold','drag','up'].entries()){
  dragInput(JSON.stringify({Channel:'input',Payload:{seq:seq+1,event:{kind}}}))
}
dragInput(JSON.stringify({Channel:'motion',Payload:{seq:4,event:{kind:'move'}}}))
await delay(80)
assert.deepEqual(actions,['down','drag','hold','drag','up'])
assert.equal(channel.destroyed,false)
console.log('ordered drag OK')
