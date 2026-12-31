const net = require('node:net')
const fs = require('node:fs')
const { dirname,join } = require('node:path')
const { once } = require('node:events')
const { allowsRestrictedRequest } = require('../cli/side-chat.cjs')
const { fail, invalid } = require('./errors.cjs')

const max = 64 * 1024 * 1024

function packet(kind, value) {
  const body = Buffer.from(JSON.stringify({ kind, value }))
  if (body.length > max) fail('operation_failed', 'Oversized bridge response')
  const header = Buffer.alloc(4)
  header.writeUInt32BE(body.length)
  return Buffer.concat([header, body])
}

function receive(client, accept) {
  let used = 0, buffer = Buffer.alloc(4), header = true
  client.setTimeout(15000, () => client.destroy())
  function read(chunk) {
    while (chunk.length) {
      const n = chunk.copy(buffer, used)
      used += n
      chunk = chunk.subarray(n)
      if (used !== buffer.length) return
      if (header) {
        const length = buffer.readUInt32BE()
        if (!length || length > max) return client.destroy()
        header = false
        buffer = Buffer.allocUnsafe(length)
        used = 0
      } else {
        client.off('data', read)
        client.setTimeout(0)
        let request
        try { request = JSON.parse(buffer.toString()) } catch { return client.destroy() }
        if (!request || typeof request.id !== 'string') return client.destroy()
        accept(request)
        return
      }
    }
  }
  client.on('data', read)
}

async function listen(profile, core) {
  const path = profile.socket
  const directory = dirname(path)
  fs.mkdirSync(directory, { recursive: true, mode: 0o700 })
  const folder = fs.lstatSync(directory)
  if (!folder.isDirectory() || folder.uid !== process.getuid() || (folder.mode & 0o022)) {
    throw Error('Playhouse needs a private socket directory.')
  }
  const restricted = require('./peer.node')
  const clients = new Set()
  const grace = Number(process.env.PLAYHOUSE_BRIDGE_IDLE_GRACE_SECONDS)*1000
  let lastBusy=Date.now()
  const idle=profile.test && grace>0 && setInterval(()=>{
    if (clients.size || core.plugins.delivery.busy || core.turns.size || core.commands?.size || core.jobs?.size || core.prPolls?.size || core.following?.size || core.probes?.size ||
        [...core.mcpLogins?.values()??[]].some(login=>login.active)) lastBusy=Date.now()
    else if (Date.now()-lastBusy>=grace) require('./application.cjs').quit(core)
  },250)
  const server = net.createServer(client => {
    client.on('error', () => client.destroy())
    let readOnly
    try {
      const peer = restricted(client._handle.fd, fs.realpathSync(directory))
      readOnly = process.platform === 'linux' ? !sameDesktop(peer) : peer
    } catch { return client.destroy() }
    clients.add(client)
    const controller = new AbortController()
    client.on('close', () => {
      lastBusy=Date.now()
      clients.delete(client)
      controller.abort()
    })
    receive(client, async request => {
      const { id, command } = request
      const respond = payload => client.end(packet('response', { version: 1, id, ...payload }))
      const event = (type, payload) => {
        if (client.destroyed) return
        if (client.writableLength > max) return client.destroy()
        client.write(packet('event', { version: 1, requestID: id, type, payload }))
      }
      try {
        if (request.version !== 1) fail('unsupported_version', 'Unsupported bridge version.')
        if (typeof command !== 'string' || typeof request.arguments !== 'object' || !request.arguments) invalid('Invalid bridge request.')
        if (readOnly && !allowsRestrictedRequest(request)) fail('forbidden', 'A read-only sandbox can only make board requests.')
        for (const key of ['dataDirectory', 'defaultsSuite', 'worktreeDirectory']) {
          if (request[key] != null && request[key] !== profile.request[key]) {
            if (profile.test && key === 'dataDirectory') {
              if (fs.lstatSync(join(request[key],'Playhouse-v3.sqlite'),{ throwIfNoEntry:false })?.isSymbolicLink()) {
                fail('operation_failed','A Playhouse test bundle cannot open a linked task store.')
              }
              fail('operation_failed','A Playhouse test bundle requires an isolated temporary data directory.')
            }
            invalid('This Playhouse worktree app cannot open another app’s task store.')
          }
        }
        const result = await core.dispatch(request, event, controller.signal)
        if (!client.destroyed) respond({ ok: true, result })
      } catch (error) {
        if (client.destroyed) return
        const code = /^[a-z_]+$/.test(error.code ?? '') ? error.code : 'operation_failed'
        respond({ ok: false, error: { code, message: error.message, reason: error.reason } })
      }
    })
  })
  // The app holds its profile lock. A second profile must never unlink a
  // live socket, even when a caller supplies the same explicit path.
  if (fs.existsSync(path)) {
    const file = fs.lstatSync(path)
    if (!file.isSocket() || file.uid !== process.getuid()) throw Error('Invalid socket path.')
    const probe = net.createConnection(path)
    try {
      await once(probe, 'connect')
      throw Error('Another Playhouse app is using this socket.')
    } catch (error) {
      if (error.code !== 'ECONNREFUSED') throw error
      if (fs.lstatSync(path).ino !== file.ino) throw Error('Playhouse socket changed during startup.')
      fs.unlinkSync(path)
    } finally { probe.destroy() }
  }
  server.listen(path)
  await once(server, 'listening')
  fs.chmodSync(path, 0o600)
  fs.rmSync(path + '.relaunch', { force: true })
  require('./application.cjs').log(profile, 'Playhouse[' + process.pid + '] listening at ' + path)
  return async () => {
    clearInterval(idle)
    for (const client of clients) client.destroy()
    await new Promise(resolve => server.close(resolve))
    require('./application.cjs').log(profile, 'released the socket, exiting')
    await core.close()
  }
}

module.exports = { listen }

// A confined peer can read board data, but cannot issue desktop operations.
function sameDesktop(pid) {
  const root='/proc/'+pid
  try {
    for (const ns of ['/ns/mnt','/ns/user'])
      if (fs.readlinkSync(root+ns)!==fs.readlinkSync('/proc/self'+ns)) return false
    if (!fs.readFileSync(root+'/attr/current').equals(fs.readFileSync('/proc/self/attr/current'))) return false
    function restrictions(base) {
      const status=fs.readFileSync(base+'/status','utf8')
      return Object.fromEntries([...status.matchAll(/^(NoNewPrivs|Seccomp|Seccomp_filters):[ \t]*(\d+)$/gm)].map(([,key,value])=>[key,value]))
    }
    const local=restrictions('/proc/self'), other=restrictions(root)
    return other.NoNewPrivs==='0' && Object.keys(other).length===3 &&
      Object.keys(other).every(key=>other[key]===local[key])
  } catch { return false }
}
