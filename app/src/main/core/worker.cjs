const { parentPort, workerData } = require('node:worker_threads')
const { Runtime } = require('./runtime.cjs')
const { listen } = require('./server.cjs')

function open(profile) {
  try { return new Runtime(profile) }
  catch (error) {
    const lifecycle = require('./application.cjs')
    const failed = {
      profile, turns:new Map(),identity:lifecycle.identity(profile),
      close() {},
      dispatch({ command,arguments:args }) {
        if (command === 'status') return {
          service: 'Playhouse', processID: process.pid, bridgeVersion: 1,
          fixtureBootstrap: profile.fixtureBootstrap || undefined
        }
        const local = lifecycle.lifecycle(this,command,args)
        if (local) return local
        throw error
      }
    }
    Runtime.prototype.log.call(failed,'persistence.store.open.failed',{ phase:'model-container-open',
      ...require('./persistence-error.cjs')(require('node:path').join(profile.request.dataDirectory,'Playhouse-v3.sqlite'),error,'open-failed') })
    return failed
  }
}
// A Finder replacement can leave the Swift service holding the store.
async function retireLegacy(profile) {
  if (process.platform !== 'darwin' || profile.test || !profile.applicationPath || profile.bundleIdentifier !== 'com.playhouse.app') return
  const fs = require('node:fs')
  const file = fs.lstatSync(profile.socket, { throwIfNoEntry: false })
  if (!file?.isSocket() || file.uid !== process.getuid()) return
  const { exchange } = require('../transport.cjs')
  let response
  try {
    response = await exchange(profile.socket, {
      id: require('node:crypto').randomUUID().toUpperCase(), version: 1, command: 'daemon.shutdown',
      arguments: {}, environment: {}, client: 'cli'
    }, { timeout: 5000, acceptPeer: socket => require('./peer.node')(socket._handle.fd, 'legacy-daemon') })
  } catch (error) {
    if (['ENOENT', 'ECONNREFUSED'].includes(error.code)) return
    throw error
  }
  const pid = response.result?.processID
  if (!response.ok || !Number.isSafeInteger(pid) || pid <= 1) throw Error('Legacy daemon refused shutdown.')
  for (let retry = 0; retry < 200; retry++) {
    try { process.kill(pid, 0) }
    catch (error) {
      if (error.code === 'ESRCH') return
      throw error
    }
    await require('node:timers/promises').setTimeout(50)
  }
  throw Error('Legacy daemon did not exit.')

}

let runtime
const listening = retireLegacy(workerData).then(() => {
  runtime = open(workerData)
  return listen(workerData, runtime)
})
parentPort.on('message', async message => {
  if (message.installError) runtime?.installFailed?.(message.installError)
  if (message !== 'close') return
  const close = await listening
  await close()
  // Once storage and the listener are closed, pending provider timers
  // and network handles must not keep Electron waiting for this worker.
  process.exit(0)
})
listening.then(() => parentPort.postMessage('ready'))
