const { join, resolve, dirname } = require('node:path')
const { createHash, randomUUID } = require('node:crypto')
const { spawn, execFileSync } = require('node:child_process')
const { setTimeout: delay } = require('node:timers/promises')
const { EventEmitter, once } = require('node:events')
const { Writable, PassThrough } = require('node:stream')
const fs = require('node:fs')
const { locked } = require('./allocation.cjs')
const { record, startTime } = require('./provider-io.cjs')
const WebSocket = require('./websocket.cjs')

function key(parts, service) {
  return createHash('sha256').update([...parts, service].join('\x01')).digest('hex').slice(0, 24)
}
function canonical(path) {
  try { return fs.realpathSync(path) } catch { return resolve(path) }
}
function alive(server) {
  const { pid, started } = server.process
  return Number.isSafeInteger(pid) && pid > 1 && !!started && startTime(pid) === started
}
function retire(server, base) {
  if (alive(server)) {
    const { pid } = server.process
    const command = execFileSync('/bin/ps', ['-p', String(pid), '-o', 'command='], { encoding: 'utf8' })
    if (!command.includes('unix://' + server.socketPath) || !command.includes('app-server')) return
    try { process.kill(-pid, 'SIGKILL') } catch {}
  }
  fs.rmSync(join(base, server.keyHash + '.json'), { force: true })
  if (/^\/tmp\/ph-cx-[0-9a-f-]{36}\/agent$/.test(server.socketPath)) {
    fs.rmSync(server.socketPath, { force: true })
    try { fs.rmdirSync(join(server.socketPath, '..')) } catch {}
  }
}
function launch(config, base, keyParts, keyHash) {
  const dir = '/tmp/ph-cx-' + randomUUID()
  fs.mkdirSync(dir, { mode: 0o700 })
  const socketPath = join(dir, 'agent')
  const fd = fs.openSync(join(base, keyHash + '.log'), 'a', 0o600)
  try {
    const child = spawn(config.executable, ['app-server', '--listen', 'unix://' + socketPath, '-c', 'features.goals=true'],
      { cwd: config.cwd, env: config.env, stdio: ['ignore', fd, fd], detached: true })
    child.on('error', () => {})
    if (!child.pid) throw Error('Could not launch Codex.')
    child.unref()
    const server = { keyHash, keyParts, serviceName: config.profile.service, socketPath, runs: {},
      idleSeconds: config.profile.test ? Number(config.env.PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS) || 300 : 300,
      process: { pid: child.pid, started: startTime(child.pid) } }
    record(join(base, keyHash + '.json'), server)
    return server
  } finally { fs.closeSync(fd) }
}

async function open(server, timeout) {
  const end = Date.now() + timeout
  while (Date.now() < end) {
    if (fs.existsSync(server.socketPath)) {
      const ws = new WebSocket('ws+unix://' + server.socketPath + ':/', { handshakeTimeout: 2000, perMessageDeflate: false })
      ws.on('error', () => {})
      try { await once(ws, 'open'); return ws } catch { ws.terminate() }
    }
    if (!alive(server)) break
    await delay(100)
  }
}

// Each reader needs its own connection, but concurrent callers should share a
// single startup failure instead of launching another pair of servers.
const connecting=new Map()
async function connect(config) {
  const { profile, env } = config
  const base = join(profile.request.dataDirectory, 'codex-runs')
  fs.mkdirSync(base, { recursive: true, mode: 0o700 })
  const previous = config.run?.saved?.manifest.server
  const keyParts = previous?.keyParts ?? [config.executable, canonical(env.CODEX_HOME || join(env.HOME, '.codex')), profile.request.dataDirectory]
  const hash = key(keyParts, profile.service)
  const file = join(base, hash + '.json')
  const pending=connecting.get(file)
  if (pending && !previous) await pending
  const opening=locked({ profile }, 'codex-server', [hash], async () => {
    let server = fs.existsSync(file) && JSON.parse(fs.readFileSync(file, 'utf8'))
    if (server && !alive(server)) { retire(server, base); server = null }
    if (!server && previous) throw Error('The Codex server exited before Playhouse could reconnect.')
    if (config.session && config.run && !previous) {
      const key = cacheKey(file,config.session)
      const entry = idle.get(key)
      if (entry) {
        idle.delete(key)
        clearTimeout(entry.timer)
        if (server?.process.pid === entry.pid && entry.ws.readyState === WebSocket.OPEN &&
            !config.resumeAfterWait && entry.signature === sessionConfig(config)) {
          return client(entry.ws,file,server,config,true)
        }
        entry.ws.terminate()
      }
    }
    for (let attempt = 0; attempt < 2; attempt++) {
      server ||= launch(config, base, keyParts, hash)
      const ws = await open(server, profile.test ? 5000 : 20000)
      if (ws) return client(ws, file, server, config)
      config.log?.('codex.app_server.connect_failed', { serverPID: server.process.pid, alive: alive(server) })
      retire(server, base)
      server = null
      if (previous) break
    }
    throw Error('Codex app-server never started listening.')
  })
  if (!previous) connecting.set(file,opening)
  try { return await opening }
  finally { if (connecting.get(file)===opening) connecting.delete(file) }
}

const idle = new Map()
const connections = new Map()
const retiring = new Map()

function retireIfIdle(config,file,server,closing) {
  locked({profile:config.profile},'codex-server',[server.keyHash],async()=>{
    if (!fs.existsSync(file) || [...(connections.get(file) ?? [])].some(socket=>socket!==closing)) return
    const current=JSON.parse(fs.readFileSync(file,'utf8'))
    if (current.process.pid===server.process.pid && !Object.keys(current.runs ?? {}).length)
      retire(current,dirname(file))
  }).catch(()=>config.log?.('codex.idle.failed',{}))
}
// A live connection retains the permissions and tools of its original thread.
function sessionConfig(config) {
  return JSON.stringify([config.cwd, config.roots, config.instructions, config.run.turn.model,
    config.mcp, config.skills?.disabledPaths, config.skills?.codexExtraRoots, !!config.sideChat])
}
function cacheKey(file,id) { return JSON.stringify([file,id]) }

function client(ws, file, server, config, resumed = false) {
  const pipe = new EventEmitter()
  pipe.stdout = new PassThrough()
  pipe.stderr = new PassThrough()
  pipe.stdin = new Writable({ write(bytes, encoding, done) {
    if (ws.readyState !== WebSocket.OPEN) return done(Error('Codex disconnected.'))
    ws.send(bytes.toString(), done)
  } })
  if (resumed) ws.releaseCache()
  else {
    const clients = connections.get(file) ?? new Set()
    connections.set(file,clients)
    clearTimeout(retiring.get(file))
    retiring.delete(file)
    clients.add(ws)
    ws.once('close', () => {
      clients.delete(ws)
      if (!clients.size) {
        connections.delete(file)
        // A suggestion or a metadata connection can outlive the cached turn.
        // Recheck ownership when the final connection has been idle too.
        const timer=setTimeout(() => {
          retiring.delete(file)
          retireIfIdle(config,file,server)
        },(server.idleSeconds || 300)*1000)
        retiring.set(file,timer.unref())
      }
    })
  }
  pipe.resumed = resumed
  const cached = config.session && idle.get(cacheKey(file, config.session))
  pipe.loaded = resumed || (cached?.pid === server.process.pid && cached.ws.readyState === WebSocket.OPEN)
  const onMessage = data => pipe.stdout.write(data.toString() + '\n')
  const onClose = () => {
    // A recovered server can predate this Electron process. A socket closing alone
    // does not establish that the provider exited.
    if (!released && !detached && run && config.log) {
      setTimeout(() => {
        if (!alive(server)) config.log('codex.app_server.exited',{codexPID:server.process.pid,taskID:run.taskID})
      },100).unref()
    }
    pipe.stdout.end()
  }
  ws.on('message',onMessage)
  ws.once('close',onClose)
  pipe.kill = () => ws.terminate()
  const run = config.run
  let detached = false, released = false
  function update(value) {
    if (!run || detached || released || !fs.existsSync(file)) return
    const current = JSON.parse(fs.readFileSync(file, 'utf8'))
    if (current.process.pid !== server.process.pid) return
    current.runs ??= {}
    if (value) current.runs[run.taskID] = value
    else delete current.runs[run.taskID]
    record(file, current)
  }
  if (run) {
    run.started?.(server.process.pid)
    run.turn.detach = () => { detached = true; ws.terminate() }
    pipe.track = (session, turnID) => {
      run.turn.checkpoint = () => update({ session, turnID, input: run.input,
        backgroundJobs:run.turn.backgroundJobs, privatePrompt:run.turn.items[0]?.internal?run.turn.items[0].text:undefined, ids: run.ids,
        replies: run.turn.items.filter(item => item.role === 'assistant' && !item.imageDataURLs) })
      run.turn.checkpoint()
    }
    if (run.saved) pipe.track(run.saved.manifest.session, run.saved.manifest.turnID)
  }
  // A pending prediction can keep this socket open after a new turn has
  // started. Only the owner may clear the task's recovery record.
  pipe.releaseTurn = () => {
    update()
    released = true
  }
  pipe.finish = () => {
    pipe.releaseTurn()
    const id = run?.turn.threadID
    if (detached || !id || run.turn.question || !pipe.reusable || ws.readyState !== WebSocket.OPEN) return ws.close()
    ws.off('message',onMessage)
    ws.off('close',onClose)
    pipe.stdout.end()
    const key = cacheKey(file,id)
    idle.get(key)?.ws.terminate()
    const timer = setTimeout(() => {
      ws.close()
      retireIfIdle(config,file,server,ws)
    }, (server.idleSeconds || 300)*1000)
    timer.unref()
    idle.set(key,{ ws,timer,signature:sessionConfig(config),pid:server.process.pid })
    const forget = () => {
      clearTimeout(timer)
      if (idle.get(key)?.ws === ws) idle.delete(key)
    }
    ws.once('close',forget)
    ws.once('message',() => { if (idle.get(key)?.ws === ws) ws.close() })
    ws.releaseCache = () => { ws.off('close',forget); ws.removeAllListeners('message') }
  }
  return pipe
}

function recover(runtime) {
  const { profile } = runtime
  const base = join(profile.request.dataDirectory, 'codex-runs')
  if (!fs.existsSync(base)) return
  for (const name of fs.readdirSync(base)) {
    if (!/^[0-9a-f]{24}\.json$/.test(name)) continue
    const file = join(base, name)
    try {
      const server = JSON.parse(fs.readFileSync(file, 'utf8'))
      if (server.serviceName !== profile.service || server.keyHash + '.json' !== name ||
          key(server.keyParts, profile.service) !== server.keyHash) continue
      const dead = !alive(server)
      if (!Object.keys(server.runs ?? {}).length && (dead || server.keyParts.length !== 3)) {
        retire(server, base)
        continue
      }
      const resumed = []
      for (const [taskID, run] of Object.entries(server.runs ?? {})) {
        const manifest = { ...run, provider:'codex', server, taskID }
        const args = { ...run.input, taskID, __codexHome:server.keyParts[1] }
        if (profile.test) {
          const fixture = server.keyParts[0]
          if (fixture === process.env.PLAYHOUSE_E2E_CODEX_EXECUTABLE ||
              canonical(fixture).startsWith(canonical(profile.request.dataDirectory) + '/'))
            args.__codexExecutable = fixture
        }
        resumed.push(require('./turns.cjs').resume(runtime, args, { file, manifest, dead }).catch(() => runtime.log('resume.failed', { taskID })))
      }
      if (dead) Promise.all(resumed).then(() => {
        if (fs.existsSync(file) && JSON.parse(fs.readFileSync(file, 'utf8')).process.pid === server.process.pid) retire(server, base)
      }).catch(() => runtime.log('codex.server.recovery_failed', { file }))
    } catch { runtime.log('codex.server.recovery_failed', { file }) }
  }
}
function closeIdle(profile) {
  const base = join(profile.request.dataDirectory, 'codex-runs')
  if (!fs.existsSync(base)) return
  for (const name of fs.readdirSync(base)) {
    if (!/^[0-9a-f]{24}\.json$/.test(name)) continue
    try {
      const server = JSON.parse(fs.readFileSync(join(base, name), 'utf8'))
      if (server.serviceName === profile.service && server.keyHash + '.json' === name &&
          key(server.keyParts, profile.service) === server.keyHash && !Object.keys(server.runs ?? {}).length) retire(server, base)
    } catch {}
  }
}
module.exports = { recover, connect, closeIdle }
