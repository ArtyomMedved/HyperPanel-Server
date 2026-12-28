import {desktopAuth} from './desktop-auth.mjs'
import {createServer} from 'node:http'
import assert from 'node:assert/strict'
const auth=desktopAuth('Тест+a&=')
const server=createServer((req,res)=>auth.handle(req,res))
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve))
try {
 const login=password=>fetch('http://127.0.0.1:'+server.address().port+'/desktop/login',{method:'POST',redirect:'manual',body:new URLSearchParams({username:'hyperpanel',password})})
 assert.equal((await login('wrong')).status,401)
 const result=await login('Тест+a&=')
 assert.equal(result.status,303)
 const headers={cookie:result.headers.getSetCookie().map(c=>c.split(';')[0]).join('; ')}
 assert(auth.authenticated({headers}))
 await auth.handle({headers,method:'POST',url:'/desktop/logout'},{writeHead(){return this},end(){}})
 assert(!auth.authenticated({headers}))
 console.log('login/logout OK')
} finally {server.close()}
