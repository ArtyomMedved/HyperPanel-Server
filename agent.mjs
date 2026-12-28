import {serveAgent} from './session-agent.mjs'
import {workerLane} from './host-desktop.mjs'
const frame=workerLane(),input=workerLane()
serveAgent(message=>message.action!=='input'?frame(message):input(message))
const parent=process.ppid
setInterval(()=>{
  try{process.kill(parent,0)}catch(e){if(e.code==='ESRCH')process.exit(0)}
},1500).unref()
