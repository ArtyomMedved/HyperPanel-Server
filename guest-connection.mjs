import {createConnection, isIPv4} from 'node:net'

const rdpHello = Buffer.from('030000130ee000000000000100080003000000','hex')

function probe(address, port, protocol) {
  return new Promise(resolve => {
    const socket = createConnection({host:address,port,family:4})
    let response = Buffer.alloc(0)
    function finish(ok) {
      socket.destroy()
      resolve(ok)
    }
    socket.setTimeout(850, () => finish(false))
    socket.on('error', () => finish(false))
    socket.on('close', () => resolve(false))
    if(protocol==='rdp')socket.on('connect',()=>socket.write(rdpHello))
    socket.on('data', chunk => {
      response = Buffer.concat([response,chunk.subarray(0,1024)])
      if(protocol==='ssh'){
        if(/^SSH-(?:2\.0|1\.99)-[^\r\n]+/m.test(response.toString('ascii')))return finish(true)
      } else if(response.length>=7) {
        if(response[0]!==3 || response[1]!==0 || response[5]!==0xd0)return finish(false)
        const size=response.readUInt16BE(2)
        if(size<19 || size>1024)return finish(false)
        if(response.length>=size)return finish(response[11]===2 && [1,2].includes(response.readUInt32LE(15)))
      }
      if(response.length>1024)finish(false)
    })
  })
}

export async function guestConnections(details) {
  if (details.state !== 'Running') return {...details,addresses:[]}
  const checked = await Promise.all(details.addresses.filter(item => isIPv4(item.address)).map(async item => {
    if (!item.verified) return {...item,ssh:null,rdp:null}
    const [ssh,rdp] = await Promise.all([probe(item.address,22,'ssh'),probe(item.address,3389,'rdp')])
    return {...item,ssh,rdp}
  }))
  return {...details,addresses:checked}
}
