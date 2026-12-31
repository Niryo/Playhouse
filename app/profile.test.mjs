import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { bridgeSocket, profile } from './profile.mjs'

const root = realpathSync(mkdtempSync(join(tmpdir(), 'ph-profile-')))
const appData = join(root, 'Application Support')

test('stable macOS reuses the board directory and bridge socket', { skip: process.platform !== 'darwin' }, t => {
  const packagePath = process.env.PLAYHOUSE_CANDIDATE_ASAR
  if (!packagePath) return t.skip("Requires a signed candidate")
  const { request, env, socket } = profile(root, true, appData, {
    PLAYHOUSE_BRIDGE_SERVICE_NAME: 'foreign.bridge', PLAYHOUSE_DATA_DIRECTORY: '/tmp/foreign'
  }, { packagePath })
  assert.deepEqual(request, { dataDirectory: join(appData, 'Playhouse') })
  assert.equal(env.PLAYHOUSE_BRIDGE_SERVICE_NAME, 'com.playhouse.app.bridge')
  assert.equal(socket, bridgeSocket('com.playhouse.app.bridge', 'darwin', {}, process.getuid()))
})

test('a packaged preview uses its own data folder and service, separate from development', () => {
  const { request, env } = profile(root, true, appData, {
    PLAYHOUSE_BRIDGE_SERVICE_NAME: 'com.playhouse.app.bridge', PLAYHOUSE_BRIDGE_SOCKET_PATH: '/tmp/native.sock'
  })
  if (process.platform === 'darwin') {
    assert.equal(request.dataDirectory, join(appData, 'Playhouse', 'Worktrees', 'we1ec700000000001'))
    assert.notEqual(request.dataDirectory, join(appData, 'Playhouse'), "Development and release data stay separate.")
  }
  assert.equal(env.PLAYHOUSE_BRIDGE_SERVICE_NAME, 'com.playhouse.app.worktree.we1ec700000000001.bridge', 'A release ignores an inherited bridge service.')
  assert.notEqual(env.PLAYHOUSE_BRIDGE_SOCKET_PATH, '/tmp/native.sock')
  assert.equal(request.defaultsSuite, undefined, 'A release reads its own preferences, not a test suite.')
  assert.equal(env.PLAYHOUSE_E2E_DEFAULTS_SUITE, undefined)
})

test('only a test build keeps the bridge service and socket it is given', () => {
  const given = { PLAYHOUSE_ELECTRON_ID: 'com.example.e2e.test', PLAYHOUSE_BRIDGE_SERVICE_NAME: 'given.bridge', PLAYHOUSE_BRIDGE_SOCKET_PATH: '/tmp/given.sock' }
  const development = profile(root, false, appData, given)
  assert.equal(development.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, 'com.example.e2e.test.bridge')
  const testBuild = profile(root, false, appData, given, { testBuild: true })
  assert.equal(testBuild.env.PLAYHOUSE_BRIDGE_SERVICE_NAME, 'given.bridge')
  assert.equal(testBuild.socket, '/tmp/given.sock')
  assert.equal(testBuild.request.dataDirectory, join(root, 'data'))
})

test("the window's socket is the one the Swift CLI derives for its service", () => {
  // sha256('com.playhouse.app.worktree.we1ec700000000001.bridge'), first 32 hex digits.
  const name = '24b97fb7aa44dabe4e2f52847a544326.sock'
  const service = 'com.playhouse.app.worktree.we1ec700000000001.bridge'
  assert.equal(bridgeSocket(service, 'linux', { XDG_RUNTIME_DIR: '/run/user/1000' }, 1000), `/run/user/1000/playhouse/${name}`)
  assert.equal(bridgeSocket(service, 'linux', {}, 1000), `/tmp/playhouse-bridge/1000/${name}`)
  assert.equal(bridgeSocket(service, 'linux', { XDG_RUNTIME_DIR: 'relative' }, 1000), `/tmp/playhouse-bridge/1000/${name}`)
  assert.equal(bridgeSocket(service, 'linux', { XDG_RUNTIME_DIR: '/' + 'r'.repeat(80) }, 1000), `/tmp/playhouse-bridge/1000/${name}`)
  assert.equal(bridgeSocket(service, 'darwin', { XDG_RUNTIME_DIR: '/run/user/1000' }, 501), `/tmp/playhouse-bridge/501/${name}`)
})

test('run.sh shares the CLI store and bridge without test overrides', () => {
  for (const id of ['com.playhouse.app', 'com.playhouse.app.worktree.w0123456789abcdef']) {
    const dataDirectory = join(appData, id)
    const options = {
      PLAYHOUSE_ELECTRON_ID: id, PLAYHOUSE_PROFILE_BUNDLE_ID: id,
      PLAYHOUSE_DATA_DIRECTORY: dataDirectory, PLAYHOUSE_PROFILE_DATA_DIRECTORY: dataDirectory,
      PLAYHOUSE_E2E_DEFAULTS_SUITE: 'foreign', PLAYHOUSE_E2E_WORKTREE_DIRECTORY: 'foreign'
    }
    const { request, env, socket } = profile(root, false, appData, options)
    assert.deepEqual(request, { dataDirectory })
    assert.equal(env.PLAYHOUSE_BRIDGE_SERVICE_NAME, id + '.bridge')
    assert.equal(socket, bridgeSocket(id + '.bridge', process.platform, process.env, process.getuid()))
    assert.equal(env.PLAYHOUSE_E2E_DEFAULTS_SUITE, undefined)
    assert.equal(env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY, undefined)
    assert.throws(() => profile(root, false, appData, { ...options, PLAYHOUSE_DATA_DIRECTORY: root }), /mismatch/)
  }
})
