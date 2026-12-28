import {createHash,createHmac,timingSafeEqual} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'

const digest = value => createHash('sha256').update(value).digest()
export const adapterKey = password => createHmac('sha256',password).update('HyperPanel private backend').digest('hex')

export function backendAuth() {
  try {
    const {password} = JSON.parse(readFileSync(join(process.env.LOCALAPPDATA,'HyperPanel','lan','config.json'),'utf8'))
    if (typeof password !== 'string' || password.length < 20) throw Error()
    const local = digest('Basic '+Buffer.from('hyperpanel:'+password).toString('base64'))
    const adapter = digest(adapterKey(password))
    return req => timingSafeEqual(digest(req.headers['x-hyperpanel-backend'] || ''),adapter) ||
      timingSafeEqual(digest(req.headers.authorization || ''),local)
  } catch {
    console.error('Учетные данные HTTP HyperPanel недоступны.')
    return () => false
  }
}
