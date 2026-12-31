const { createConnection } = require('node:net')

const maxFrame = 64 * 1024 * 1024

/**
 * One connection per command. Return the complete response so CLI callers
 * preserve error codes, IDs and structured results.
 * @param {string} socket
 * @param {{id:string, version:number, command:string, [key:string]:unknown}} request
 * @param {{timeout:number, acceptPeer?:(socket:any)=>boolean, connected?:()=>void, event?:(value:any)=>void|Promise<void>}} options
 * @returns {Promise<any>}
 */
function exchange(socket, request, options) {
  return new Promise((resolve, reject) => {
    const payload = Buffer.from(JSON.stringify(request))
    if (payload.length > maxFrame) throw Error('Oversized bridge frame')
    const header = Buffer.alloc(4)
    header.writeUInt32BE(payload.length)
    const client = createConnection(socket)
    client.on('error', reject)
    client.on('close', () => reject(Error('Bridge closed')))
    client.setTimeout(options.timeout, () => client.destroy(Error('Bridge timeout')))
    client.on('connect', () => {
      if (options.acceptPeer) {
        try {
          if (!options.acceptPeer(client)) return client.destroy(Error('Another Playhouse app is using this socket.'))
        } catch (error) { client.destroy(); reject(error); return }
      }
      client.write(Buffer.concat([header, payload]))
      if (options.connected) {
        client.setTimeout(0)
        options.connected()
      }
    })
    let buffer = Buffer.alloc(0)
    client.on('data', chunk => {
      try {
        buffer = Buffer.concat([buffer, chunk])
        while (buffer.length >= 4) {
          const size = buffer.readUInt32BE()
          if (size > maxFrame) throw Error('Oversized bridge frame')
          if (buffer.length < size + 4) return
          const { kind, value } = JSON.parse(buffer.toString('utf8', 4, size + 4))
          buffer = buffer.subarray(size + 4)
          if (value.version !== request.version) throw Error('Unsupported bridge version')
          if (kind === 'event' && value.requestID === request.id && typeof value.type === 'string') {
            Promise.resolve(options.event?.(value)).catch(error => client.destroy(error))
            continue
          }
          if (kind !== 'response' || value.id !== request.id) throw Error('Invalid bridge response')
          resolve(value)
          client.destroy()
          return
        }
      } catch (error) {
        reject(error)
        client.destroy()
      }
    })
  })
}

module.exports = { exchange }
