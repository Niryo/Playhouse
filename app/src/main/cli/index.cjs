#!/usr/bin/env node
const { spawn } = require('node:child_process')
const { randomUUID } = require('node:crypto')
const { readFileSync } = require('node:fs')
const { join, resolve } = require('node:path')
const { setTimeout: delay } = require('node:timers/promises')
const { exchange } = require('../transport.cjs')
const { helpText } = require('./catalog.cjs')
const { parse } = require('./parse.cjs')
const { configure } = require('./request.cjs')
const { hook } = require('./side-chat.cjs')

const print = value => process.stdout.write(JSON.stringify(value) + '\n')

function identity() {
  // The packaged launcher and its modules live in Contents/Resources/runtime/cli.
  const packaged = process.versions.electron && process.env.ELECTRON_RUN_AS_NODE === '1'
  if (packaged) {
    const metadata = JSON.parse(readFileSync(join(__dirname, 'identity.json'), 'utf8'))
    return { ...metadata, bundlePath: resolve(__dirname, process.platform === 'darwin' ? '../../../..' : '../../..'), executable: process.execPath }
  }
  const env = process.env
  return {
    executable: env.PLAYHOUSE_DEV_ELECTRON,
    app: env.PLAYHOUSE_DEV_APP,
    bundleIdentifier: env.PLAYHOUSE_ELECTRON_ID || env.PLAYHOUSE_PROFILE_BUNDLE_ID,
    bundlePath: env.PLAYHOUSE_PROFILE_APP_PATH ?? '',
    version: env.PLAYHOUSE_VERSION ?? '', build: env.PLAYHOUSE_BUILD_NUMBER ?? '',
    commit: env.PLAYHOUSE_GIT_COMMIT ?? '', channel: 'development'
  }
}

async function send(info, request) {
  const env = process.env
  const service = env.PLAYHOUSE_BRIDGE_SERVICE_NAME || (info.bundleIdentifier && info.bundleIdentifier + '.bridge')
  if (!service && !env.PLAYHOUSE_BRIDGE_SOCKET_PATH) throw Error('Missing Playhouse profile.')
  const socket = env.PLAYHOUSE_BRIDGE_SOCKET_PATH ||
    (await import(require('node:fs').existsSync(join(__dirname, 'profile.mjs')) ? './profile.mjs' : '../../../profile.mjs')).bridgeSocket(service, process.platform, env, process.getuid())
  const options = { timeout: 86400000, event: value => { print(value) } }
  const deadline = Date.now() + 30000
  let launched = false
  let launchError
  while (true) {
    try {
      const response = await exchange(socket, request, options)
      // The app explicitly refused the operation before dispatch. Never replay
      // an interrupted or otherwise ambiguous mutation.
      if (response.error?.code !== 'daemon_exiting' || Date.now() >= deadline) return response
      await delay(100)
    } catch (error) {
      // Status probes can lose a read when the old app releases its socket.
      if (['status', 'daemon.info', 'update.status'].includes(request.command) && Date.now() < deadline &&
          (error.message === 'Bridge closed' || ['ECONNRESET', 'EPIPE'].includes(error.code))) {
        await delay(100)
        continue
      }
      // An interrupted response might follow a committed mutation. Only retry
      // a failed connect, before a single request byte has been written.
      if (error.syscall !== 'connect' || !['ENOENT', 'ECONNREFUSED'].includes(error.code) ||
        Date.now() >= deadline || !info.executable) throw error
      if (!launched) {
        let restarting
        try { restarting = Number(readFileSync(socket + '.relaunch', 'utf8')) } catch {}
        if (restarting && Math.abs(Date.now() - restarting) < 15000) {
          await delay(100)
          continue
        }
        const launchEnv = { ...env }
        delete launchEnv.ELECTRON_RUN_AS_NODE
        const app = spawn(info.executable, [...(info.app ? [info.app] : []), '--from-cli'], { env: launchEnv, detached: true, stdio: 'ignore' })
        app.on('error', error => { launchError = error })
        app.unref()
        launched = true
      }
      await delay(80)
      if (launchError) throw launchError
    }
  }
}

async function main(argv) {
  const id = randomUUID().toUpperCase()
  const cli = process.env.PLAYHOUSE_CLI_EXECUTABLE || process.argv[1]
  let request
  try {
    const help = helpText(argv, cli)
    if (help !== undefined) {
      console.log(help)
      return 0
    }
    if (argv.length === 2 && argv[0] === 'hook' && argv[1] === 'side-chat-pre-tool-use') {
      const denial = hook(readFileSync(0, 'utf8'), cli)
      if (denial) print(denial)
      return 0
    }
    request = parse(argv)
    const { executable, app, ...metadata } = identity()
    if (request.command === 'version') {
      print({ version: 1, id, ok: true, result: metadata })
      return 0
    }
    const test = metadata.bundleIdentifier?.includes('.e2e.') === true
    if (request.command === 'update.verify-bundle') {
      const { bundle, version, replacing } = request.arguments
      try {
        const result = require('../core/updates.cjs').verifyBundle(resolve(bundle), version, replacing && resolve(replacing), test)
        print({ version: 1, id, ok: true, result })
        return 0
      } catch (error) {
        print({ version: 1, id, ok: false, error: { code: 'update_rejected', message: error.message } })
        return 1
      }
    }
    const response = await send({ executable, app, ...metadata }, configure(request, id, process.env, test))
    print(response)
    if (!response.ok) {
      switch (response.error?.code) {
        case 'invalid_argument': case 'unsupported_version': case 'unknown_command': return 2
        case 'not_found': return 3
        case 'service_unavailable': return 69
        default: return 1
      }
    }
    return ['plugin.render', 'plugin.service'].includes(request.command) && response.result?.errors?.length ? 1 : 0
  } catch (error) {
    print({ version: 1, id, ok: false, error: {
      code: request ? 'service_unavailable' : 'invalid_argument', message: error.message
    } })
    return request ? 69 : 2
  }
}

main(process.argv.slice(2)).then(status => { process.exitCode = status })
