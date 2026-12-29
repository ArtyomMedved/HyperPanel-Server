import {desktopAuth} from './desktop-auth.mjs'
import {createServer} from 'node:http'
import assert from 'node:assert/strict'
const auth=desktopAuth('Тест+a&=')
const server=createServer((req,res)=>auth.handle(req,res))
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve))
try {
 for(const suffix of ['', '?attempt=1','?attempt=42']){
   const image=await fetch('http://127.0.0.1:'+server.address().port+'/desktop/ready.png'+suffix)
   assert.equal(image.status,200)
   assert.equal(image.headers.get('cache-control'),'no-store')
   assert.equal(image.headers.get('content-type'),'image/png')
   assert.equal(new Uint8Array(await image.arrayBuffer())[0],137)
 }
 for(const suffix of ['?attempt=0','?attempt=-1','?attempt=1&x=2','?other=1','?attempt=1234567890']){
   assert.equal(await auth.handle({headers:{},method:'GET',url:'/desktop/ready.png'+suffix},{}),false)
 }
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
