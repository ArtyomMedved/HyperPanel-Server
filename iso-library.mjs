import {createReadStream, createWriteStream} from 'node:fs'
import {link, lstat, mkdir, open, readFile, realpath, rename, stat, statfs, unlink, writeFile} from 'node:fs/promises'
import {createHash, randomUUID} from 'node:crypto'
import {join, resolve} from 'node:path'
import {Transform} from 'node:stream'
import {pipeline} from 'node:stream/promises'
import {directUrl, downloadResponse} from './iso-download.mjs'

const root = join(process.env.HYPERPANEL_DATA, 'ISO')
const staging = join(root, '.hyperpanel-incoming')
const maxSize = 64 * 2**30
const reserve = 2 * 2**30
const chunkSize = 2 * 2**20
const uuid = '[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}'
const uploadRoute = new RegExp('^/api/iso/uploads/(' + uuid + ')(?:/(finish|discard|[0-9]{1,11}))?$')
const downloadRoute = new RegExp('^/api/iso/downloads/(' + uuid + ')$')
const jobs = new Map()
const locks = new Set()

class IsoError extends Error {
  constructor(message, status = 400) {
    super(message)
    this.status = status
  }
}

function nameFor(value) {
  if (typeof value !== 'string' || value.length > 180 ||
      !/^[^ .\\/:*?"<>|\p{Cc}][^\\/:*?"<>|\p{Cc}]*\.iso$/iu.test(value) ||
      /^(?:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\s*\.)/iu.test(value)) {
    throw new IsoError('Укажи обычное имя файла с расширением .iso.')
  }
  return value
}

async function ensureLibrary() {
  try {
    if ((await realpath(root)).toLowerCase() !== resolve(root).toLowerCase()) throw Error()
    await mkdir(staging, {recursive:true})
    if ((await realpath(staging)).toLowerCase() !== resolve(staging).toLowerCase()) throw Error()
  } catch {
    throw new IsoError('Папка ISO недоступна или перенаправлена.', 503)
  }
}

async function freeSpace(bytes) {
  const {bavail, bsize} = await statfs(root)
  if (bavail * bsize - reserve < bytes) throw new IsoError('В хранилище недостаточно свободного места.', 507)
}

function part(id) { return join(staging, id + '.part') }
function metadata(id) { return join(staging, id + '.json') }

async function availableName(name) {
  try {
    await lstat(join(root, name))
  } catch (error) {
    if (error.code === 'ENOENT') return
    throw error
  }
  throw new IsoError('Файл с таким именем уже есть в библиотеке.', 409)
}

async function readUpload(id) {
  try { return JSON.parse(await readFile(metadata(id), 'utf8')) }
  catch (error) {
    if (error.code === 'ENOENT') throw new IsoError('Загрузка не найдена.', 404)
    throw error
  }
}

async function uploadProgress(id, item) {
  if (item.sha256) return {...item, id, offset:item.size, status:'done'}
  const {size} = await stat(part(id))
  const job = jobs.get(id)
  return {...item, id, offset:size, chunkSize, status:job?.status || 'uploading', error:job?.error}
}

async function createUpload({name, size}) {
  name = nameFor(name)
  if (!Number.isSafeInteger(size) || size < 32768 || size > maxSize) {
    throw new IsoError('Размер образа должен быть от 32 КиБ до 64 ГиБ.')
  }
  await availableName(name)
  await freeSpace(size)
  const id = randomUUID()
  const item = {name,size}
  await writeFile(part(id), '', {flag:'wx'})
  try { await writeFile(metadata(id), JSON.stringify(item), {flag:'wx'}) }
  catch (error) { await unlink(part(id)); throw error }
  return uploadProgress(id, item)
}

async function chunkBody(req, remaining) {
  const size = Number(req.headers['content-length'])
  if (req.headers['content-type'] !== 'application/octet-stream' ||
      !Number.isSafeInteger(size) || size < 1 || size > Math.min(chunkSize, remaining)) {
    throw new IsoError('Некорректный размер части ISO.')
  }
  const chunks = []
  let received = 0
  for await (const chunk of req) {
    received += chunk.length
    if (received > size) throw new IsoError('Размер части ISO превышен.')
    chunks.push(chunk)
  }
  if (received !== size) throw new IsoError('Часть ISO получена не полностью.')
  return Buffer.concat(chunks, size)
}

async function appendChunk(req, id, item, offset) {
  if (item.sha256 || locks.has(id)) throw new IsoError('Загрузка уже завершается или занята.', 409)
  locks.add(id)
  try {
    const current = (await stat(part(id))).size
    if (offset !== current) throw new IsoError('Позиция загрузки изменилась. Возобнови её с сервера.', 409)
    const bytes = await chunkBody(req, item.size - offset)
    await freeSpace(bytes.length)
    const file = await open(part(id), 'a')
    try { await file.writeFile(bytes) } finally { await file.close() }
    return await uploadProgress(id, item)
  } finally { locks.delete(id) }
}

async function inspectIso(path) {
  const file = await open(path, 'r')
  try {
    const headers = Buffer.alloc(32 * 2048)
    const {bytesRead} = await file.read(headers, 0, headers.length, 16 * 2048)
    for (let offset = 0; offset + 6 <= bytesRead; offset += 2048) {
      if (['CD001', 'NSR02', 'NSR03'].includes(headers.toString('ascii', offset + 1, offset + 6))) return
    }
    throw new IsoError('Файл не похож на образ ISO 9660 или UDF.')
  } finally { await file.close() }
}

async function publish(path, name) {
  await inspectIso(path)
  const digest = createHash('sha256')
  for await (const chunk of createReadStream(path)) digest.update(chunk)
  try { await link(path, join(root, name)) }
  catch (error) {
    if (error.code === 'EEXIST') throw new IsoError('Файл с таким именем уже есть в библиотеке.', 409)
    throw error
  }
  return digest.digest('hex')
}

function startJob(id, job, work) {
  for (const [key, entry] of jobs) {
    if (entry.completedAt && Date.now() - entry.completedAt > 3600_000) jobs.delete(key)
  }
  jobs.set(id, job)
  void work().catch(error => {
    job.status = 'error'
    job.error = isoMessage(error)
  }).finally(() => { job.completedAt = Date.now() })
}

function finishUpload(id, item, onChange) {
  if (item.sha256 || locks.has(id)) return
  locks.add(id)
  startJob(id, {status:'verifying'}, async () => {
    try {
      if ((await stat(part(id))).size !== item.size) throw new IsoError('Файл ещё не догружен.')
      const sha256 = await publish(part(id), item.name)
      await writeFile(metadata(id) + '.new', JSON.stringify({...item,sha256}), {flag:'w'})
      await rename(metadata(id) + '.new', metadata(id))
      await unlink(part(id))
      jobs.get(id).status = 'done'
      onChange()
    } finally { locks.delete(id) }
  })
}

async function startDownload(data, onChange) {
  if ([...jobs.values()].some(job => job.kind === 'download' && !job.completedAt)) {
    throw new IsoError('Одна загрузка по ссылке уже выполняется.', 409)
  }
  let url
  try { url = directUrl(data.url) }
  catch (error) { throw new IsoError(error.message) }
  let filename
  try { filename = decodeURIComponent(url.pathname.split('/').pop()) }
  catch { throw new IsoError('Укажи имя файла отдельно от ссылки.') }
  const name = nameFor(data.name || filename)
  const id = randomUUID()
  const job = {id,kind:'download',name,status:'downloading',offset:0,size:null}
  const signal = AbortSignal.timeout(6 * 3600_000)
  startJob(id, job, async () => {
    let source
    try {
      await availableName(name)
      await freeSpace(chunkSize)
      source = await downloadResponse(url.href, signal)
      const length = source.headers['content-length']
      if (length !== undefined) {
        const size = Number(length)
        if (!Number.isSafeInteger(size) || size < 32768 || size > maxSize) {
          throw new IsoError('Размер образа должен быть от 32 КиБ до 64 ГиБ.')
        }
        await freeSpace(size)
        job.size = size
      }
      let nextCheck = 0
      const meter = new Transform({
        transform(chunk, _encoding, callback) {
          job.offset += chunk.length
          if (job.offset > maxSize) { callback(new IsoError('Образ превышает лимит 64 ГиБ.')); return }
          if (job.offset < nextCheck) { callback(null, chunk); return }
          nextCheck = job.offset + 16 * 2**20
          freeSpace(16 * 2**20).then(() => callback(null, chunk), callback)
        }
      })
      await pipeline(source, meter, createWriteStream(part(id), {flags:'wx'}), {signal})
      if (job.size !== null && job.offset !== job.size) throw new IsoError('Источник оборвал передачу файла.')
      job.status = 'verifying'
      job.sha256 = await publish(part(id), name)
      job.status = 'done'
      onChange()
    } finally {
      source?.destroy()
      await unlink(part(id)).catch(() => {})
    }
  })
  return job
}

function isoMessage(error) {
  if (error.code === 'ENOSPC') return 'В хранилище закончилось место.'
  if (error.code === 'ENOENT') return 'Временный файл ISO больше не существует.'
  return error.message
}

export async function isoApi(req, json, readJson, onChange) {
  try {
    await ensureLibrary()
    if (req.url === '/api/iso/uploads' && req.method === 'POST') {
      return json(201, await createUpload(await readJson(req)))
    }
    if (req.url === '/api/iso/downloads' && req.method === 'POST') {
      return json(202, await startDownload(await readJson(req, 4096), onChange))
    }
    const upload = uploadRoute.exec(req.url)
    if (upload) {
      const [,id,operation] = upload
      const item = await readUpload(id)
      if (!operation && req.method === 'GET') return json(200, await uploadProgress(id, item))
      if (operation === 'finish' && req.method === 'POST') {
        finishUpload(id, item, onChange)
        return json(202, await uploadProgress(id, item))
      }
      if (operation === 'discard' && req.method === 'POST') {
        if (item.sha256 || locks.has(id)) throw new IsoError('Нельзя удалить готовую или занятую загрузку.', 409)
        locks.add(id)
        try {
          await unlink(part(id))
          await unlink(metadata(id))
          jobs.delete(id)
          return json(200, {discarded:true})
        } finally { locks.delete(id) }
      }
      if (operation && /^[0-9]+$/.test(operation) && req.method === 'POST') {
        return json(200, await appendChunk(req, id, item, Number(operation)))
      }
      return json(405, {error:'Метод не поддерживается.'})
    }
    const download = downloadRoute.exec(req.url)
    if (download && req.method === 'GET') {
      const job = jobs.get(download[1])
      if (job?.kind === 'download') return json(200, job)
    }
    return json(404, {error:'Загрузка не найдена.'})
  } catch (error) {
    return json(error.status || 400, {error:isoMessage(error)})
  }
}

