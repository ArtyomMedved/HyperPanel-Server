import {createHash, randomBytes, timingSafeEqual} from 'node:crypto'
import {readFileSync} from 'node:fs'

const page = readFileSync(new URL('./desktop-login.html',import.meta.url),'utf8')
const style = readFileSync(new URL('./mac-client/ui/screen.css',import.meta.url))
const icon = readFileSync(new URL('./app-icon-192.png',import.meta.url))
const modeKey = '__Host-hyperpanel-desktop'
const sessionKey = '__Host-hyperpanel-session'
const loginPath = '/desktop/login'
const cookieFlags = 'Path=/; Secure; HttpOnly; SameSite=Strict'
const modeCookie = modeKey + '=1; ' + cookieFlags
const clearSession = sessionKey + '=; Max-Age=0; ' + cookieFlags
const lifetime = 8 * 60 * 60 * 1000
const maxAttempts = 8
const retryInterval = 60 * 1000
const digest = value => createHash('sha256').update(value).digest()

function cookie(req, name) {
  for (const part of (req.headers.cookie || '').split(';')) {
    const item = part.trim()
    if (item.startsWith(name + '=')) return item.slice(name.length + 1)
  }
}

async function credentials(req) {
  if ((req.headers['content-type'] || '').split(';')[0] !== 'application/x-www-form-urlencoded') return null
  let text = ''
  for await (const chunk of req.iterator({destroyOnReturn:false})) {
    text += chunk.toString('latin1')
    if (text.length > 4096) { req.resume(); return null }
  }
  const body = new URLSearchParams(Buffer.from(text,'latin1').toString('utf8'))
  const username = body.get('username')
  const password = body.get('password')
  return username !== null && password !== null ? {username,password} : null
}

export function desktopAuth(password) {
  const expected = digest(password)
  const sessions = new Map()
  let attempts = 0, resetAt = 0

  function token(req) {
    const value = cookie(req,sessionKey)
    if (typeof value !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(value)) return
    return digest(value).toString('hex')
  }

  function authenticated(req) {
    const key = token(req)
    const expiry = sessions.get(key)
    if (expiry > Date.now()) return true
    if (expiry) sessions.delete(key)
    return false
  }

  function render(res,status,message = '',cookies = [modeCookie]) {
    res.writeHead(status,{
      'Content-Type':'text/html; charset=utf-8',
      'Content-Security-Policy':"default-src 'none'; style-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
      'Set-Cookie':cookies
    })
    res.end(page.replace('{{message}}',message ? '<p class="error" role="alert">' + message + '</p>' : ''))
  }

  function redirect(res,location,cookies) {
    res.writeHead(303,{'Location':location,...(cookies ? {'Set-Cookie':cookies} : {})}).end()
  }

  return {
    authenticated,
    sessionIdentity(req) { return authenticated(req) ? token(req) : null },
    unauthorized(req,res) {
      if (cookie(req,modeKey) !== '1') return false
      if (req.method === 'GET' && /\btext\/html\b/.test(req.headers.accept || '')) redirect(res,loginPath)
      else res.writeHead(401,{'Content-Type':'application/json; charset=utf-8'}).end('{"error":"Войди в HyperPanel заново."}')
      return true
    },
    async handle(req,res) {
      if (req.method === 'GET' && /^\/desktop\/ready\.png(?:\?attempt=[1-9][0-9]{0,8})?$/.test(req.url)) {
        res.writeHead(200,{'Content-Type':'image/png','Cache-Control':'no-store'}).end(icon)
        return true
      }
      if (req.method === 'GET' && req.url === '/desktop/screen.css') {
        res.writeHead(200,{'Content-Type':'text/css; charset=utf-8'}).end(style)
        return true
      }
      if (req.method === 'POST' && req.url === '/desktop/logout') {
        sessions.delete(token(req))
        res.writeHead(204,{'Set-Cookie':[modeCookie,clearSession]}).end()
        return true
      }
      if (req.url !== loginPath) return false
      if (req.method === 'GET') {
        if (authenticated(req)) redirect(res,'/')
        else render(res,200)
        return true
      }
      const current = Date.now()
      if (current >= resetAt) { attempts = 0; resetAt = current + retryInterval }
      if (attempts >= maxAttempts) {
        req.resume()
        render(res,429,'Слишком много попыток. Подожди минуту и попробуй снова.')
        return true
      }
      attempts++
      const input = await credentials(req)
      if (!input || input.username !== 'hyperpanel' || !timingSafeEqual(digest(input.password),expected)) {
        render(res,401,'Неверный логин или пароль.')
        return true
      }
      attempts = 0
      const value = randomBytes(32).toString('base64url')
      sessions.delete(token(req))
      for (const [key,expiry] of sessions) if (expiry <= current) sessions.delete(key)
      if (sessions.size >= 24) sessions.delete(sessions.keys().next().value)
      sessions.set(digest(value).toString('hex'),current + lifetime)
      redirect(res,'/',[modeCookie,sessionKey + '=' + value + '; ' + cookieFlags])
      return true
    }
  }
}
