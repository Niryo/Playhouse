const fs = require('node:fs')
const path = require('node:path')
const { execFileSync } = require('node:child_process')
const { randomUUID, createHash } = require('node:crypto')
const { parentPort } = require('node:worker_threads')
const { fail } = require('./errors.cjs')
const { verify } = require('./release.cjs')
const debian = require('./debian.cjs')
const day = 86400000
const now = () => new Date().toISOString()
const compare = (a, b) => a.localeCompare(b, 'en', { numeric: true })

function read(file) {
  try { return JSON.parse(fs.readFileSync(file)) }
  catch (error) { if (error.code !== 'ENOENT') throw error; return {} }
}

function write(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 })
  const temp = file + '.' + randomUUID()
  fs.writeFileSync(temp, JSON.stringify(value), { flag: 'wx', mode: 0o600 })
  fs.renameSync(temp, file)
}

function info(app) {
  return JSON.parse(execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', path.join(app, 'Contents/Info.plist')]))
}

function configuration(profile, args) {
  if(process.platform==='linux') return debian.configuration(profile)
  const fixture = profile.test && profile.bundleIdentifier.includes('.e2e.') && args.__updatePublicKey && (args.__updateTargetApp || profile.applicationPath)
  const app = fixture || profile.applicationPath
  if (!app || process.platform !== 'darwin') return {}
  if (fixture && !fs.realpathSync(app).startsWith('/private/tmp/') &&
      !fs.realpathSync(app).startsWith(fs.realpathSync(require('node:os').tmpdir()) + '/')) {
    fail('update_location', 'Expected an isolated update fixture.')
  }
  const meta = info(app)
  if (meta.PlayhouseReleaseChannel !== 'stable') return {}
  const name = meta.PlayhouseReleaseFeedAsset || 'playhouse-release.json'
  return { app, name, fixture: !!fixture, version: meta.CFBundleShortVersionString,
    feed: fixture ? args.__updateFeedURL : 'https://github.com/Niryo/Playhouse/releases/latest/download/' + name,
    api: fixture ? args.__updateReleaseAPIURL : 'https://api.github.com/repos/Niryo/Playhouse/releases/latest',
    key: fixture ? args.__updatePublicKey : undefined }
}

async function request(url, config, signal, redirects = 5) {
  const { protocol, hostname } = new URL(url)
  if (config.fixture ? protocol !== 'http:' || hostname !== '127.0.0.1' : protocol !== 'https:') {
    fail('update_rejected', 'Invalid update URL.')
  }
  const client = protocol === 'http:' ? require('node:http') : require('node:https')
  const body = await new Promise((resolve, reject) => {
    client.get(url, { signal, headers: { 'User-Agent': 'Playhouse' } }, resolve).on('error', reject)
  })
  if (body.statusCode !== 200) {
    body.resume()
    if (!config.fixture && redirects > 0 && [301, 302, 303, 307, 308].includes(body.statusCode) && body.headers.location) {
      return request(new URL(body.headers.location, url), config, signal, redirects - 1)
    }
    throw Error('HTTP ' + body.statusCode)
  }
  return { body, async json() {
    const chunks = []
    let size = 0
    for await (const chunk of body) {
      size += chunk.length
      if (size > 4194304) throw Error('Oversized release manifest.')
      chunks.push(chunk)
    }
    return JSON.parse(Buffer.concat(chunks))
  } }
}

async function check(config) {
  const signal = AbortSignal.timeout(30000)
  let manifest
  try {
    let response
    try { response = await request(config.feed, config, signal) }
    catch {
      const listing = await (await request(config.api, config, signal)).json()
      const asset = listing.assets.find(a => a.name === config.name)
      response = await request(asset.browser_download_url, config, signal)
    }
    manifest = await response.json()
  } catch { fail('update_unreachable', 'Unable to reach the update feed.') }
  let release
  try { release = JSON.parse(verify(manifest, config.key)) }
  catch { fail('update_rejected', 'Invalid release signature.') }
  if (!/^\d+\.\d+\.\d+$/.test(release.version) || !Number.isSafeInteger(release.asset?.size) ||
      release.asset.size <= 0 || !/^[a-f0-9]{64}$/.test(release.asset.sha256)) fail('update_rejected', 'Invalid release metadata.')
  if(config.deb) return compare(release.version,config.version)>0 && debian.compatible(release) ? {available:release,manifest} : {}
  const system = execFileSync('/usr/bin/sw_vers', ['-productVersion'], { encoding: 'utf8' }).trim()
  if (compare(release.version, config.version) > 0 && release.architecture === (process.arch === 'x64' ? 'x86_64' : process.arch)
      && compare(system, release.minimumSystemVersion) >= 0) return { available: release, manifest }
  return {}
}

function certificate(app) {
  const directory = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'playhouse-cert-'))
  try {
    const prefix = path.join(directory, 'signer')
    execFileSync('/usr/bin/codesign', ['-d', '--extract-certificates=' + prefix, app])
    return createHash('sha256').update(fs.readFileSync(prefix + '0')).digest('hex')
  } finally { fs.rmSync(directory, { recursive: true, force: true }) }
}

function verifyBundle(app, version, replacing, fixture = false) {
  try {
    if (!fs.lstatSync(app).isDirectory()) throw Error('Expected an app directory.')
    execFileSync('/usr/bin/codesign', ['--verify', '--deep', '--strict', app])
    const meta = info(app)
    if (version && meta.CFBundleShortVersionString !== version) throw Error('Incorrect bundle version.')
    const id = meta.CFBundleIdentifier
    if (!id || (replacing && id !== info(replacing).CFBundleIdentifier)) throw Error('Incorrect bundle identifier.')
    const certificateSHA256 = fixture ? undefined : certificate(app)
    if (!fixture && replacing && certificateSHA256 !== certificate(replacing)) throw Error('Incorrect signing certificate.')
    return { version: meta.CFBundleShortVersionString, build: meta.CFBundleVersion, bundleIdentifier: id, certificateSHA256 }
  } catch (error) { fail('update_rejected', error.message) }
}

async function download(config, state, folder, signal, progress) {
  let release
  try { release = JSON.parse(verify(state.manifest, config.key)) }
  catch { fail('update_rejected', 'Invalid release signature.') }
  const { size, sha256, url } = release.asset
  const parent = config.deb ? folder : path.dirname(config.app)
  const temp = fs.mkdtempSync(path.join(parent, '.Playhouse-download-'))
  const file = path.join(temp, 'release.zip')
  try {
    const response = await request(url, config, AbortSignal.any([signal, AbortSignal.timeout(900000)]))
    const hash = createHash('sha256')
    let bytes = 0, last = 0
    const out = await fs.promises.open(file, 'wx', 0o600)
    try {
      for await (const chunk of response.body) {
        bytes += chunk.length
        if (bytes > size) fail('update_rejected', 'Too many archive bytes.')
        hash.update(chunk)
        await out.writeFile(chunk)
        if (bytes < size && (!last || bytes - last >= size / 200)) {
          progress(bytes / size)
          last = bytes
        }
      }
    } finally { await out.close() }
    if (bytes !== size) fail('update_rejected', 'Incorrect archive length in bytes.')
    if (hash.digest('hex') !== sha256) fail('update_rejected', 'Invalid archive checksum.')
    if(config.deb) {
      if(!/^\d+\.\d+\.\d+$/.test(release.version)||!debian.compatible(release)) fail('update_rejected','Unexpected package.')
      const [manifest,archive]=debian.archives(folder,release.version)
      fs.mkdirSync(path.dirname(archive),{recursive:true,mode:0o700})
      fs.renameSync(file,archive)
      write(manifest,state.manifest)
      progress(1)
      return
    }
    const extracted = path.join(temp, 'extracted')
    await require('node:util').promisify(require('node:child_process').execFile)(
      '/usr/bin/ditto', ['-x', '-k', file, extracted], { signal })
    const candidate = path.join(extracted, 'Playhouse.app')
    verifyBundle(candidate, release.version, config.app, config.fixture)
    signal.throwIfAborted()
    const stage = path.join(parent, '.Playhouse.app.update')
    if (fs.existsSync(stage)) {
      verifyBundle(stage, undefined, config.app, config.fixture)
      fs.rmSync(stage, { recursive: true })
    }
    fs.renameSync(candidate, stage)
    if (!config.fixture) fs.renameSync(file, path.join(folder, 'release.zip'))
    progress(1)
  } finally { fs.rmSync(temp, { recursive: true, force: true }) }
}

async function dispatch(runtime, command, args, event) {
  const { profile } = runtime
  const config = configuration(profile, args)
  const inspecting = ['update.status', 'update.launched'].includes(command)
  if (!config.app) {
    if (inspecting) return { channel: 'development', currentVersion: profile.version, phase: 'development' }
    fail('development_build', 'Updates are unavailable in development builds.')
  }
  const base = { channel: 'stable', currentVersion: config.version }
  try { if(!config.deb) fs.accessSync(path.dirname(config.app), fs.constants.W_OK) }
  catch {
    const error = 'Move Playhouse to Applications to receive updates.'
    if (inspecting) return { ...base, phase: 'misplaced', error }
    fail('update_location', error)
  }
  const folder = path.join(profile.request.dataDirectory, 'Updates')
  // Swift's installer rolls back unless the mounted board confirms its build.
  if (process.platform === 'darwin' && command === 'update.launched' &&
      config.app === profile.applicationPath && /^\d+$/.test(runtime.identity.build)) {
    write(path.join(folder, 'launched-' + runtime.identity.build), config.version)
  }
  const file = path.join(folder, 'state.json')
  const record = path.join(folder, 'last-install.json')
  const state = read(file)
  if(config.deb && command==='update.launched' && args.healthMarker &&
      args.healthMarker===process.env.PLAYHOUSE_UPDATE_HEALTH_MARKER &&
      path.dirname(args.healthMarker)===folder && /^health-[a-f0-9-]{36}$/.test(path.basename(args.healthMarker))) {
    fs.writeFileSync(args.healthMarker,config.version,{flag:'wx',mode:0o600})
  }
  if(config.deb && state.phase==='installing' && state.installing) {
    const receipt=read(record)
    if(receipt.toVersion===state.installing.version && receipt.finishedAt>=state.startedAt) {
      delete state.phase
      if(receipt.status==='installed') {delete state.available; delete state.manifest}
      write(file,state)
    }
  }
  if (command === 'update.launched' && state.available?.version === config.version && !state.installing) {
    state.installing = state.available
    state.awaitingRecordUntil = Date.now() + 120000
    write(file, state)
  }
  const blockers = () => ({
    activeTurns: runtime.turns.size,
    unsentDrafts: runtime.store.db.prepare('SELECT count(*) AS n FROM board_tasks WHERE hasUnsentDraft AND draftEditedAt>?').get(require('./store.cjs').seconds(Date.now()-600000)).n
  })
  function waitForIdle() {
    if(runtime.idleTimer) return
    runtime.idleTimer=setInterval(()=>{
      const current=blockers()
      if(current.activeTurns || current.unsentDrafts || runtime.resuming?.size) return
      clearInterval(runtime.idleTimer)
      runtime.idleTimer=undefined
      if (read(file).phase!=='waiting') return
      runtime.log('update.install_when_idle', {})
      dispatch(runtime,'update.install',{...args,whenIdle:true},()=>{}).catch(error=>{
        const pending=read(file)
        if(pending.phase==='waiting') write(file,{...pending,phase:'failed',error:error.message})
        runtime.log('update.install.failed',{code:error.code})
      })
    },500)
  }
  if(state.phase==='waiting' && inspecting) waitForIdle()
  const status = () => {
    const install = read(record)
    if (install.toVersion && state.installing?.version === install.toVersion) install.notes ??= state.installing.notes
    const lastInstall = install.status && (command !== 'update.launched' ||
      (!install.acknowledged && Date.now() - Date.parse(install.finishedAt) < day)) ? install : undefined
    const pendingRecord = !install.status && state.awaitingRecordUntil > Date.now()
    const phase = runtime.download ? 'downloading' : state.phase || (pendingRecord ? 'installing' : state.available ? 'available' : 'upToDate')
    return { ...base, phase, available: state.available, lastCheckedAt: state.lastCheckedAt, error: state.error,
      progress: runtime.download?.progress, ...(phase === 'waiting' ? blockers() : {}), lastInstall }
  }
  if (!config.deb && config.app === profile.applicationPath && state.phase === 'installing' && state.installing?.version === runtime.identity.version) {
    complete(folder, state, 'installed')
  }
  if (state.phase==='installing' && state.installing && !runtime.installFailed &&
      config.version===state.fromVersion && command==='update.launched' && !config.deb) {
    complete(folder,state,'failed','The previous installation did not replace Playhouse. Check for updates to retry.')
  }
  if (inspecting) return status()
  if (command === 'update.dismiss-notice') {
    write(record, { ...read(record), acknowledged: true })
    return status()
  }
  if (command === 'update.cancel') {
    if (!runtime.download) fail('no_download', 'No update is downloading.')
    runtime.download.abort()
    await runtime.download.finished
    return { ...status(), phase: 'available', error: undefined }
  }
  if (runtime.download || runtime.checking) fail('update_busy', 'An update operation is already running.')
  if (command === 'update.check') {
    if (['ready', 'waiting', 'installing'].includes(state.phase) ||
        args.kind === 'automatic' && Date.now() - Date.parse(state.lastCheckedAt) < day) return status()
    const pendingCheck = profile.socket + '.check'
    const retry = args.kind === 'launch' && fs.existsSync(pendingCheck)
    if (retry) args = { ...args, kind: 'manual' }
    state.lastCheckedAt = now()
    runtime.checking = true
    try {
      const { available, manifest } = await check(config)
      if (retry) {
        fs.unlinkSync(pendingCheck)
        require('./application.cjs').log(profile, 'completed pending manual update.check')
      }
      Object.assign(state, { available, manifest, phase: undefined, error: undefined })
    } catch (error) {
      const quiet = ['automatic', 'launch'].includes(args.kind)
      state.error = quiet ? undefined : error.message
      state.phase = quiet ? undefined : 'failed'
      throw error
    } finally {
      runtime.checking = false
      write(file, state)
    }
    return status()
  }
  if (command === 'update.download') {
    if (!state.available) fail('no_update', 'No update available.')
    const controller = runtime.download = new AbortController()
    let done
    controller.finished = new Promise(resolve => { done = resolve })
    state.error = undefined
    fs.mkdirSync(folder, { recursive: true, mode: 0o700 })
    try {
      if(config.deb) {
        const prior=await (await request(config.rollback,config,controller.signal)).json()
        if(JSON.parse(verify(prior)).version!==config.version) fail('update_rejected','Incorrect rollback version.')
        await download(config,{manifest:prior},folder,controller.signal,()=>{})
      }
      await download(config, state, folder, controller.signal, progress => {
        controller.progress = progress
        event('update_progress', { progress })
      })
      state.phase = 'ready'
    } catch (error) {
      if (controller.signal.aborted) {
        state.phase = 'available'
        fail('update_cancelled', 'Update cancelled.')
      }
      state.phase = 'failed'
      state.error = error.message
      throw error
    } finally {
      runtime.download = undefined
      done()
      write(file, state)
    }
    return status()
  }
  if (command === 'update.install') {
    if (state.phase === 'installing') fail('update_busy', 'Installation in progress.')
    if (!['ready', 'waiting'].includes(state.phase)) fail('no_update', 'No update is ready.')
    const { activeTurns, unsentDrafts } = blockers()
    if (args.whenIdle && (activeTurns || unsentDrafts)) {
      waitForIdle()
      state.phase = 'waiting'
      write(file, state)
      return { started: false, activeTurns, unsentDrafts, status: status() }
    }
    clearInterval(runtime.idleTimer)
    runtime.idleTimer=undefined
    const release = JSON.parse(verify(state.manifest, config.key))
    const stage = path.join(path.dirname(config.app), '.Playhouse.app.update')
    if(config.deb) {
      if(!/^\d+\.\d+\.\d+$/.test(release.version)||!debian.compatible(release)||compare(release.version,config.version)<=0)
        fail('update_rejected','Incompatible package.')
      state.startedAt=now()
    } else verifyBundle(stage, release.version, config.app, config.fixture)
    state.phase = 'installing'
    state.installing = release
    state.fromVersion = config.version
    write(file, state)
    runtime.installFailed = message => complete(folder, state, 'failed', message)
    if(config.deb) debian.start(runtime,folder,state,args.whenIdle,blockers)
    else setTimeout(() => beginInstall(runtime, config, stage, folder, state).catch(error => runtime.installFailed(error.message)), 150)
    return { started: true, status: status() }
  }
  fail('invalid_argument', 'Unknown update operation.')
}

module.exports = { dispatch, verifyBundle }

function complete(folder, state, status, message) {
  const { version: toVersion, notes } = state.installing
  const record = { status, fromVersion: state.fromVersion, toVersion, notes, message, finishedAt: now(), acknowledged: false }
  delete state.phase
  if (status === 'installed') {
    delete state.available
    delete state.manifest
    fs.rmSync(path.join(folder, 'release.zip'), { force: true })
  }
  write(path.join(folder, 'state.json'), state)
  fs.appendFileSync(path.join(folder, 'Updater.log'), now() + ' ' + status + ' ' + (message || '') + '\n')
  write(path.join(folder, 'last-install.json'), record)
}

async function beginInstall(runtime, config, stage, folder, state) {
  if (config.fixture) return installTestBundle(runtime, config, stage, folder, state)
  const file = path.join(folder, 'release.zip')
  const digest = createHash('sha256'), checksum = createHash('sha512')
  for await (const chunk of fs.createReadStream(file)) {
    digest.update(chunk)
    checksum.update(chunk)
  }
  const { version, asset } = state.installing
  if (digest.digest('hex') !== asset.sha256) fail('update_rejected', 'Archive changed after verification.')
  fs.rmSync(stage, { recursive: true })
  parentPort.postMessage({ install: { version, file, size: asset.size, sha512: checksum.digest('base64') } })
}

// Ad-hoc signed local builds have no Squirrel signing identity. Exercise the
// installed worker, including SQLite and its socket, before removing the backup.
async function healthCheck(app) {
  const { Worker } = require('node:worker_threads')
  const root = fs.mkdtempSync('/private/tmp/playhouse-health-')
  const worker = new Worker(path.join(app, 'Contents/Resources/runtime/core/worker.cjs'), {
    workerData: { request: { dataDirectory: root, defaultsSuite: path.join(root, 'prefs') },
      bin: path.join(app, 'Contents/MacOS'), socket: path.join(root, 'health.sock'),
      bundleIdentifier: info(app).CFBundleIdentifier, test: true }
  })
  try {
    const [message] = await require('node:events').once(worker, 'message', { signal: AbortSignal.timeout(15000) })
    if (message !== 'ready') throw Error('Worker unavailable.')
    const exit = require('node:events').once(worker, 'exit', { signal: AbortSignal.timeout(10000) })
    worker.postMessage('close')
    await exit
  } finally {
    await worker.terminate()
    fs.rmSync(root, { recursive: true, force: true })
  }
}

async function installTestBundle(runtime, config, stage, folder, state) {
  const target = config.app
  const previous = path.join(path.dirname(target), '.Playhouse.app.previous')
  if (fs.existsSync(previous)) throw Error('A previous install needs recovery.')
  try {
    const cli = path.join(stage, 'Contents/MacOS/playhouse-cli')
    const result = JSON.parse(execFileSync(cli, ['version'], { timeout: 10000 }))
    if (result.result.version !== state.installing.version) throw Error('Version mismatch.')
  } catch { throw Error('The update installer could not start. ' + state.fromVersion + ' is unchanged.') }
  const self = target === runtime.profile.applicationPath
  if (self) await healthCheck(stage)
  fs.renameSync(target, previous)
  try {
    fs.renameSync(stage, target)
    if (!self) await healthCheck(target)
  } catch (error) {
    if (fs.existsSync(target)) fs.renameSync(target, stage)
    fs.renameSync(previous, target)
    fs.rmSync(stage, { recursive: true, force: true })
    fs.appendFileSync(path.join(folder, 'Updater.log'), now() + ' rolling back: ' + error.message + '\n')
    complete(folder, state, 'rolledBack', 'The updated app worker failed its health check, so ' + state.fromVersion + ' was put back.')
    return
  }
  fs.rmSync(previous, { recursive: true })
  if (self) {
    const { fixtureBootstrap, service } = runtime.profile
    const log = line => fs.appendFileSync(path.join(folder, 'Updater.log'), now() + ' ' + line + '\n')
    if (!fixtureBootstrap) log('asking the running app to quit')
    log('stopping the app worker (' + process.pid + ')')
    if (!fixtureBootstrap) log('opening ' + target.replace(/^\/private\//, '/') + ' on bridge service ' + service)
    require('./application.cjs').quit(runtime, !fixtureBootstrap)
    return
  }
  complete(folder, state, 'installed')
}
