import { install } from './install'
import { app } from 'electron'
import { join } from 'node:path'
import { Worker } from 'node:worker_threads'
import type { profile } from '../../profile.mjs'

/** Keep the profile lock until the worker has closed its listener and SQLite handles. */
export function startCore({ request, socket, env }: ReturnType<typeof profile>, bin: string): Promise<void> {
  const runtime = app.isPackaged ? join(process.resourcesPath, 'runtime') : join(app.getAppPath(), 'out/runtime')
  const worker = new Worker(join(runtime, 'core/worker.cjs'), {
    workerData: { request, socket, bin,
      applicationPath: app.isPackaged ? join(process.resourcesPath, process.platform === 'darwin' ? '../..' : '..') : undefined,
      executablePath: process.execPath, service: env.PLAYHOUSE_BRIDGE_SERVICE_NAME,
      fixtureBootstrap: process.argv.includes('--from-cli') && process.env.PLAYHOUSE_E2E_CLI_BOOTSTRAP === '1', bundleIdentifier: env.PLAYHOUSE_BRIDGE_SERVICE_NAME.replace(/\.bridge$/, ''), test: 'defaultsSuite' in request, version: app.getVersion() }
  })
  worker.on('message', message => {
    if (message === 'quit') app.quit()
    if (message === 'relaunch') {
      app.relaunch()
      app.quit()
    }
    if (message?.install && app.isPackaged) {
      void install(message.install).catch(error => worker.postMessage({ installError: String(error) }))
    }
  })
  let closing = false
  let exited = false
  const ready = new Promise<void>((resolve, reject) => {
    worker.once('message', message => { if (message === 'ready') resolve() })
    worker.on('error', error => { console.error(error); reject(error) })
    worker.once('exit', code => {
      exited = true
      if (closing) app.quit()
      else {
        reject(Error('Playhouse core exited with code ' + code))
        app.exit(1)
      }
    })
  })
  app.on('will-quit', event => {
    if (exited) return
    event.preventDefault()
    if (!closing) {
      closing = true
      worker.postMessage('close')
    }
  })
  return ready
}
