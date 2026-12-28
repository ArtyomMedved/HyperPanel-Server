import {request} from 'node:http'
import {createHash, timingSafeEqual} from 'node:crypto'
import {hostDesktopPath} from './host-desktop.mjs'
import {adapterKey} from './backend-auth.mjs'

export function panelProxy({address, password, authorize = () => true, proxyHost, serveLocal, desktop, hostDesktopKey}) {
  if (typeof password !== 'string' || password.length < 20) throw new Error('Missing HyperPanel password.')
  const origin = 'https://' + address
  const hash = value => createHash('sha256').update(value).digest()
  const credential = hash('Basic ' + Buffer.from('hyperpanel:' + password).toString('base64'))

  return async (req, res) => {
    res.setHeader('Cache-Control', 'no-store')
    res.setHeader('X-Content-Type-Options', 'nosniff')
    const validHost = req.headers.host === address || (proxyHost && req.headers.host === proxyHost)
    if (!validHost || !authorize(req) || (req.headers.origin && req.headers.origin !== origin)) {
      res.writeHead(403).end()
      return
    }
    if (!['GET', 'POST'].includes(req.method) || !req.url.startsWith('/') || req.url.startsWith('//')) {
      res.writeHead(405).end()
      return
    }
    if (req.method === 'POST' && req.headers.origin !== origin) {
      res.writeHead(403).end()
      return
    }
    if (desktop && req.url.startsWith('/desktop/')) {
      try { if (await desktop.handle(req,res)) return }
      catch { res.writeHead(400).end(); return }
    }
    const session = desktop?.sessionIdentity(req)
    if (!session && !timingSafeEqual(hash(req.headers.authorization || ''), credential)) {
      if (!desktop?.unauthorized(req,res)) res.writeHead(401, {'WWW-Authenticate': 'Basic realm="HyperPanel", charset="UTF-8"'}).end()
      return
    }
    if (req.method === 'GET' && serveLocal?.(req, res)) return

    const headers = {host: '127.0.0.1:5187','x-hyperpanel-backend':adapterKey(password)}
    for (const name of ['x-hyperpanel', 'content-type', 'content-length']) {
      if (req.headers[name]) headers[name] = req.headers[name]
    }
    if (req.headers.origin) headers.origin = 'http://127.0.0.1:5187'
    const hostDesktopRequest = hostDesktopKey && (req.url==='/api/rtc'||hostDesktopPath(req.url)||req.url==='/api/host/power')
    if (hostDesktopRequest) {
      headers['x-hyperpanel-host-desktop'] = hostDesktopKey
      headers['x-hyperpanel-control-session'] = session || 'owner-basic'
    }
    const upstream = request({
      hostname: '127.0.0.1', port: 5187, path: req.url,
      method: req.method, headers, timeout: 65_000
    }, response => {
      res.writeHead(response.statusCode, response.headers)
      response.pipe(res)
    })
    upstream.on('timeout', () => upstream.destroy())
    upstream.on('error', () => {
      if (!res.headersSent) res.writeHead(502)
      res.end('HyperPanel offline')
    })
    const streamRequest = req.url==='/api/rtc' || /^\/api\/(?:host-desktop|vms\/[0-9a-f-]+)\/stream(?:-low)?$/i.test(req.url)
    const guard = session && streamRequest ?
      setInterval(()=>{
        if (!desktop.authenticated(req)) { upstream.destroy(); res.destroy() }
      },750) : undefined
    guard?.unref()
    res.on('close', () => { clearInterval(guard); upstream.destroy() })
    req.pipe(upstream)
  }
}
