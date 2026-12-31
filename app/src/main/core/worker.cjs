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
const runtime = open(workerData)
const listening = listen(workerData, runtime)
parentPort.on('message', async message => {
  if (message.installError) runtime.installFailed?.(message.installError)
  if (message !== 'close') return
  const close = await listening
  await close()
  // Once storage and the listener are closed, pending provider timers
  // and network handles must not keep Electron waiting for this worker.
  process.exit(0)
})
listening.then(() => parentPort.postMessage('ready'))
