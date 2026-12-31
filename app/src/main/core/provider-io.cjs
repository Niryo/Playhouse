// Only the provider survives app shutdown. A named pipe keeps stdin open
// across restarts, and an append-only file holds replies until the app resumes.
const fs = require('node:fs')
const path = require('node:path')
const { spawn, execFileSync } = require('node:child_process')
const { randomUUID } = require('node:crypto')
const { Writable, PassThrough } = require('node:stream')
const { EventEmitter } = require('node:events')
const { setTimeout: delay } = require('node:timers/promises')

function record(file, manifest) {
  const temp = file + '.writing'
  fs.writeFileSync(temp, JSON.stringify(manifest), { mode: 0o600 })
  fs.renameSync(temp, file)
}

function startTime(pid) {
  try { return execFileSync('/bin/ps', ['-p', String(pid), '-o', 'lstart='], { encoding: 'utf8' }).trim() }
  catch { return null }
}

function createRun(config, options) {
  const { provider, profile, taskID, input, session, ids } = config.run
  const key = randomUUID()
  const base = path.join(profile.request.dataDirectory, provider === 'codex' ? 'codex-runs' : 'provider-runs')
  const root = path.join(base, key)
  fs.mkdirSync(root, { recursive: true, mode: 0o700 })
  const file = provider === 'codex' ? root + '.json' : path.join(root, 'run.json')
  const fifo = path.join(root, 'agent.in')
  execFileSync('/usr/bin/mkfifo', ['-m', '600', fifo])
  const descriptors = [fs.openSync(fifo, 'r+'), fs.openSync(path.join(root, 'agent.out'), 'wx', 0o600),
    fs.openSync(path.join(root, 'agent.err'), 'wx', 0o600)]
  try {
    const child = spawn(config.executable, options, {
      cwd: config.cwd, env: config.env, detached: true, stdio: descriptors
    })
    child.on('error', () => {})
    if (!child.pid) throw Error('Could not start ' + provider)
    const manifest = { serviceName: profile.service, process: { pid: child.pid, started: startTime(child.pid) },
      taskID, provider, input, session, ids, fixture:profile.test?config.executable:undefined, sent: 0, pendingRequestIDs: [] }
    record(file, manifest)
    child.unref()
    return { file, root, manifest, child }
  } finally { descriptors.forEach(fd => fs.closeSync(fd)) }
}

function connect(config, options) {
  if (!config.run) return spawn(config.executable, options, { cwd: config.cwd, env: config.env })
  const { file, root, manifest, child } = config.run.saved ?? createRun(config, options)
  const pipe = new EventEmitter()
  Object.defineProperty(pipe,'exitCode',{get:()=>child?.exitCode})
  pipe.stdout = new PassThrough()
  pipe.stderr = new PassThrough()
  const output = fs.openSync(path.join(root, 'agent.out'), 'r')
  const input = fs.openSync(path.join(root, 'agent.in'), fs.constants.O_RDWR | fs.constants.O_NONBLOCK)
  let sequence = 0, offset = 0, closed = false, ended = false
  const { pid, started } = manifest.process
  config.run.started?.(pid)
  const alive = () => {
    if (child) return child.exitCode === null && child.signalCode === null
    return !!started && startTime(pid) === started
  }
  let writing = false
  const closeInput = () => { if (!writing) fs.closeSync(input) }
  pipe.question = requestID => {
    if (closed) return
    manifest.pendingRequestIDs = requestID ? [requestID] : []
    record(file, manifest)
  }
  pipe.stdin = new Writable({
    write(chunk, _, done) {
      if (++sequence <= manifest.sent) return done()
      const write = offset => {
        if (closed) return done(Error('Provider disconnected.'))
        writing = true
        fs.write(input, chunk, offset, Math.min(4096, chunk.length - offset), (error, count) => {
          writing = false
          if (closed) closeInput()
          if (error?.code === 'EAGAIN' && !closed) return setTimeout(write, 5, offset)
          if (error || closed) return done(error ?? Error('Provider disconnected.'))
          if (offset + count < chunk.length) return write(offset + count)
          try {
            manifest.sent = sequence
            record(file, manifest)
          } catch (failure) { return done(failure) }
          done()
        })
      }
      write(0)
    }
  })
  pipe.detach = () => {
    closed = true
    closeInput()
    fs.closeSync(output)
  }
  config.run.turn.detach = pipe.detach
  pipe.kill = () => {
    if (alive()) {
      try { process.kill(-pid, 'SIGTERM') } catch {}
    }
  }
  const buffer = Buffer.alloc(65536)
  let check = 0
  async function read() {
    while (!closed) {
      const count = fs.readSync(output, buffer, 0, buffer.length, offset)
      if (count) {
        offset += count
        for (const line of buffer.subarray(0, count).toString("latin1").split(/(?<=\n)/)) {
          pipe.stdout.write(Buffer.from(line, "latin1"))
          await new Promise(resolve => setImmediate(resolve))
        }
        await new Promise(resolve => setImmediate(resolve))
      } else {
        if (Date.now() >= check) {
          check = Date.now() + 1000
          if (!alive()) { ended = true; pipe.stdout.end(); break }
        }
        await delay(30)
      }
    }
  }
  setImmediate(() => read().catch(error => pipe.emit('error', error)))
  pipe.finish = async () => {
    if (closed) return
    closed = true
    if (!ended) pipe.kill()
    closeInput()
    fs.closeSync(output)
    pipe.stdout.destroy()
    pipe.stderr.destroy()
    fs.rmSync(file, { force: true })
    fs.rmSync(root, { recursive: true, force: true })
  }
  return pipe
}

function recover(runtime) {
  const { profile } = runtime
  const data = profile.request.dataDirectory
  for (const provider of ['claude', 'codex']) {
    const base = path.join(data, provider === 'codex' ? 'codex-runs' : 'provider-runs')
    if (!fs.existsSync(base)) continue
    for (const name of fs.readdirSync(base)) {
      if (!/^[0-9a-f-]{36}$/.test(name)) continue
      const root = path.join(base, name)
      const file = provider === 'codex' ? root + '.json' : path.join(root, 'run.json')
      if (!fs.existsSync(file)) continue
      try {
        const manifest = JSON.parse(fs.readFileSync(file, 'utf8'))
        if (!Number.isSafeInteger(manifest.process?.pid) || manifest.process.pid <= 1) continue
        if (!manifest.ids || manifest.serviceName !== profile.service || provider !== manifest.provider) continue
        const { taskID, input } = manifest
        const saved = { file, root, manifest }
        const args = { taskID, message: input.message, images: input.images, mode: input.mode, model: input.model,
          queueID:input.queueID, asyncQuestionItemID:input.asyncQuestionItemID }
        if (profile.test && manifest.fixture) {
          // UI fixtures live beside the data directory. Only accept an external
          // fixture when this launch explicitly supplies the same executable.
          const configured = process.env['PLAYHOUSE_E2E_' + provider.toUpperCase() + '_EXECUTABLE']
          if (configured === manifest.fixture || fs.realpathSync(manifest.fixture).startsWith(fs.realpathSync(data) + path.sep))
            args['__' + provider + 'Executable'] = manifest.fixture
        }
        require('./turns.cjs').resume(runtime, args, saved).catch(error => runtime.log('resume.failed', { taskID, code: error.code }))
      } catch (error) { runtime.log('resume.failed', { file, error }) }
    }
  }
}
module.exports = { connect, recover, record, startTime }
