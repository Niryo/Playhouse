const fs = require('node:fs')
const { join } = require('node:path')
const { parentPort } = require('node:worker_threads')
const { fail } = require('./errors.cjs')

function log(profile, message) {
  fs.appendFileSync(profile.socket + '.log', new Date().toISOString() + ' ' + message + '\n', { mode: 0o600 })
}

function identity(profile) {
  if (profile.applicationPath) {
    const file = join(profile.applicationPath, process.platform==='darwin'?'Contents/Resources':'resources', 'runtime/cli/identity.json')
    return JSON.parse(fs.readFileSync(file))
  }
  return { version: profile.version, bundleIdentifier: profile.bundleIdentifier }
}

function quit(runtime, relaunch = false) {
  if (runtime.exiting) return
  // The GUI owns this restart and retains the window's launch environment.
  // A polling CLI must not start a competing process after the socket closes.
  if (relaunch) fs.writeFileSync(runtime.profile.socket + '.relaunch', String(Date.now()), { mode: 0o600 })
  runtime.exiting = true
  log(runtime.profile, 'Playhouse[' + process.pid + ']: shutdown requested')
  setTimeout(() => parentPort.postMessage(relaunch ? 'relaunch' : 'quit'), runtime.turns.size ? 2000 : 150)
}

function lifecycle(runtime, command, args) {
  const { profile } = runtime
  if (!runtime.exiting && command === 'daemon.shutdown') {
    quit(runtime, !!profile.applicationPath && !profile.fixtureBootstrap && runtime.turns.size > 0)
    return { processID: process.pid, stopping: true }
  }
  const disk = profile.applicationPath && identity(profile)
  const replacedOnDisk = !!disk && (disk.version !== runtime.identity.version || disk.build !== runtime.identity.build)
  if (!runtime.exiting && command === 'daemon.info') {
    return { running: true, processID: process.pid, appVersion: runtime.identity.version,
      executablePath: profile.executablePath, serviceName: profile.service, replacedOnDisk }
  }
  if (replacedOnDisk) quit(runtime)
  if (runtime.exiting) {
    if (command === 'update.check' && args.kind === 'manual' && args.windowRequest) {
      fs.writeFileSync(profile.socket + '.check', 'manual', { mode: 0o600 })
    }
    log(profile, 'refused ' + command + ': exiting')
    fail('daemon_exiting', 'Playhouse is exiting.')
  }
}

module.exports = { identity, lifecycle, quit, log }
