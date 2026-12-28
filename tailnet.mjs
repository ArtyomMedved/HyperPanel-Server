import {createServer} from 'node:http'
import {createConnection, isIPv4} from 'node:net'
import {createHash, timingSafeEqual} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {panelProxy} from './panel-proxy.mjs'
import {desktopAuth} from './desktop-auth.mjs'
import {hostDesktopToken} from './host-desktop.mjs'
import {adapterKey} from './backend-auth.mjs'

const address = process.env.HYPERPANEL_TAILNET_HOST
const owner = process.env.HYPERPANEL_TAILNET_OWNER
const port = 5188
if (!address || !/^[a-z0-9][a-z0-9.-]*\.ts\.net$/.test(address) || !owner) {
  throw new Error('Missing verified Tailscale node name or owner.')
}
const config = join(process.env.LOCALAPPDATA, 'HyperPanel', 'lan', 'config.json')
const {password} = JSON.parse(readFileSync(config, 'utf8'))
const relayHelper = new URL('./mac-client/hyperpanel-ssh.rb', import.meta.url)
const sshProtocol = 'hyperpanel-ssh'
const sshPath = /^\/ssh\/([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})$/i
const hash = value => createHash('sha256').update(value).digest()
const panelCredential = hash('Basic ' + Buffer.from('hyperpanel:' + password).toString('base64'))
const ownerRequest = req => req.headers['tailscale-user-login'] === owner
let tunnels = 0
const zipName = 'HyperPanel-desktop-source.zip'
const zipPath = new URL('./mac-client/' + zipName, import.meta.url)

function serveDownload(req, res) {
  if (req.url === '/downloads/hyperpanel-ssh-v2.rb') {
    const body = readFileSync(relayHelper)
    res.writeHead(200, {
      'Content-Type': 'application/octet-stream',
      'Content-Disposition': 'attachment; filename="hyperpanel-ssh-v2.rb"',
      'Content-Length': body.length
    }).end(body)
    return true
  }
  if (req.url !== '/downloads/' + zipName && req.url !== '/downloads/HyperPanel-macOS-source.zip') return false
  let zip
  try { zip = readFileSync(zipPath) }
  catch (error) {
    res.writeHead(error.code === 'ENOENT' ? 404 : 503).end()
    return true
  }
  res.writeHead(200, {
    'Content-Type': 'application/zip',
    'Content-Disposition': 'attachment; filename="' + zipName + '"',
    'Content-Length': zip.length
  }).end(zip)
  return true
}

// Serve sets this identity header, strips any client-supplied value, and leaves it unset for Funnel.
const proxy = panelProxy({
  address,
  password,
  proxyHost: '127.0.0.1:' + port,
  authorize: ownerRequest,
  desktop: desktopAuth(password),
  hostDesktopKey: hostDesktopToken(password),
  serveLocal: serveDownload
})
const server = createServer({requestTimeout: 15_000}, proxy)
server.on('upgrade', async (req, socket, head) => {
  socket.on('error', () => socket.destroy())
  const deny = status => socket.end('HTTP/1.1 ' + status + '\r\nConnection: close\r\nContent-Length: 0\r\n\r\n')
  const vm = sshPath.exec(req.url)
  if (req.method !== 'GET' || !vm || req.headers.upgrade !== sshProtocol || head.length) {
    return deny('400 Bad Request')
  }
  if (![address, '127.0.0.1:' + port].includes(req.headers.host) || !ownerRequest(req) || req.headers.origin) {
    return deny('403 Forbidden')
  }
  if (!timingSafeEqual(hash(req.headers.authorization || ''), panelCredential)) return deny('401 Unauthorized')
  if (tunnels >= 4) return deny('503 Service Unavailable')
  tunnels++
  const abort = new AbortController()
  socket.once('close', () => { tunnels--; abort.abort() })
  let guest
  try {
    const response = await fetch('http://127.0.0.1:5187/api/vms/' + vm[1] + '/connection', {
      headers:{'X-HyperPanel':'1','x-hyperpanel-backend':adapterKey(password)},
      signal:AbortSignal.any([abort.signal, AbortSignal.timeout(6000)])
    })
    if (!response.ok) return deny('404 Not Found')
    const info = await response.json()
    if (!info.sshRelayAllowed) return deny('403 Forbidden')
    if (!info.sshRelay) return deny('503 Service Unavailable')
    guest = info.addresses.find(item => item.ssh && item.verified && isIPv4(item.address))?.address
  } catch { if (!socket.destroyed) deny('503 Service Unavailable'); return }
  if (socket.destroyed) return
  if (!guest) return deny('503 Service Unavailable')
  const upstream = createConnection({host:guest, port:22, family:4})
  let upgraded = false
  socket.once('close', () => upstream.destroy())
  upstream.on('error', () => {})
  upstream.once('close', () => {
    if (upgraded) socket.destroy()
    else if (!socket.destroyed) deny('502 Bad Gateway')
  })
  upstream.setTimeout(3500, () => upstream.destroy())
  upstream.once('data', banner => {
    if (socket.destroyed) return upstream.destroy()
    upstream.setTimeout(0)
    upgraded = true
    socket.write('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: ' + sshProtocol + '\r\n\r\n')
    socket.write(banner)
    socket.pipe(upstream).pipe(socket)
  })
})
server.listen(port, '127.0.0.1', () => {
  console.log('HyperPanel adapter for https://' + address)
})
