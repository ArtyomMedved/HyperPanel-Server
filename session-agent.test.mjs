import assert from 'node:assert/strict'
import {createHmac} from 'node:crypto'
import {cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {fileURLToPath, pathToFileURL} from 'node:url'

const root=mkdtempSync(join(tmpdir(),'hyperpanel-agent-'))
try {
  const key='1'.repeat(64)
  mkdirSync(join(root,'State','HyperPanel'),{recursive:true})
  writeFileSync(join(root,'State','HyperPanel','agent.json'),JSON.stringify({key}))
  // A user-writable legacy copy must not influence authentication.
  mkdirSync(join(root,'Local','HyperPanel'),{recursive:true})
  writeFileSync(join(root,'Local','HyperPanel','agent.json'),JSON.stringify({key:'2'.repeat(64)}))
  process.env.LOCALAPPDATA=join(root,'Local')
  for(const name of ['session-agent.mjs','nvenc.mjs'])
    cpSync(fileURLToPath(new URL('./'+name,import.meta.url)),join(root,name))
  const {signAgent}=await import(pathToFileURL(join(root,'session-agent.mjs')).href)
  const nonce='a'.repeat(64),body='{"action":"frame"}'
  const expected=createHmac('sha256',key).update('Desktop Agent v1 '+nonce+' '+body).digest('hex')
  const decoy=createHmac('sha256','2'.repeat(64)).update('Desktop Agent v1 '+nonce+' '+body).digest('hex')
  assert.equal(signAgent(nonce,body),expected)
  assert.notEqual(signAgent(nonce,body),decoy)
  console.log('Session agent key OK')
} finally {
  rmSync(root,{recursive:true,force:true})
}
