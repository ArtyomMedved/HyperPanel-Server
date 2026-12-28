import {lookup} from 'node:dns/promises'
import {request} from 'node:https'
import {BlockList, isIPv4} from 'node:net'
import {networkInterfaces} from 'node:os'
import {addAbortListener} from 'node:events'

const internal = new BlockList()
for (const [ip, bits] of [
  ['0.0.0.0',8], ['10.0.0.0',8], ['100.64.0.0',10], ['127.0.0.0',8],
  ['169.254.0.0',16], ['172.16.0.0',12], ['192.0.0.0',24], ['192.0.2.0',24],
  ['192.88.99.0',24], ['192.168.0.0',16], ['198.18.0.0',15], ['198.51.100.0',24],
  ['203.0.113.0',24], ['224.0.0.0',4], ['240.0.0.0',4], ['168.63.129.16',32]
]) internal.addSubnet(ip, bits)

export function directUrl(input) {
  if (typeof input !== 'string' || input.length > 3000) throw Error('Укажи прямую HTTPS-ссылку.')
  let url
  try { url = new URL(input) }
  catch { throw Error('Укажи прямую HTTPS-ссылку.') }
  if (url.protocol !== 'https:' || url.port || url.username || url.password ||
      url.hostname.includes(':') || !url.hostname.includes('.')) {
    throw Error('Поддерживаются публичные HTTPS-ссылки на порту 443, без логина и пароля.')
  }
  return url
}

async function publicAddress(hostname, signal) {
  signal.throwIfAborted()
  let subscription
  const stop = new Promise((_, reject) => {
    subscription = addAbortListener(signal, () => reject(signal.reason))
  })
  let addresses
  try {
    addresses = await Promise.race([lookup(hostname, {family:4, all:true}), stop])
  } finally { subscription[Symbol.dispose]() }
  const local = new Set(Object.values(networkInterfaces()).flat().map(item => item.address))
  if (!addresses.length || addresses.some(({address}) => !isIPv4(address) || internal.check(address) || local.has(address))) {
    throw Error('Загрузка с локального или служебного адреса запрещена.')
  }
  return addresses[0].address
}

async function getResponse(url, signal) {
  const address = await publicAddress(url.hostname, AbortSignal.any([signal, AbortSignal.timeout(10_000)]))
  return new Promise((resolve, reject) => {
    const req = request(url, {
      method:'GET', agent:false, family:4, autoSelectFamily:false,
      lookup:(_hostname, _options, callback) => callback(null, address, 4),
      proxyEnv:{}, signal, headers:{'Accept-Encoding':'identity','User-Agent':'HyperPanel ISO downloader'}
    }, resolve)
    req.setTimeout(30_000, () => req.destroy(Error('Сервер загрузки перестал отвечать.')))
    req.on('error', reject)
    req.end()
  })
}

export async function downloadResponse(input, signal) {
  let url = directUrl(input)
  for (let redirects = 0; redirects < 6; redirects++) {
    const response = await getResponse(url, signal)
    if (response.statusCode === 200) return response
    response.destroy()
    if (![301,302,303,307,308].includes(response.statusCode) || !response.headers.location) {
      throw Error('Сервер загрузки вернул HTTP ' + response.statusCode + '.')
    }
    url = directUrl(new URL(response.headers.location, url).href)
  }
  throw Error('Слишком много перенаправлений.')
}
