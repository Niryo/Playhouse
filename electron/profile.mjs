import { createHash } from 'node:crypto'
import { mkdirSync, realpathSync } from 'node:fs'
import { join } from 'node:path'

/**
 * The socket a bridge service is served on, by the same rule as Swift's
 * `BridgeContract.socketURL(forServiceName:)`, so a Swift client given the window's service name
 * (PLAYHOUSE_BRIDGE_SERVICE_NAME) but no socket path reaches the window's daemon rather than
 * starting a second one: on Linux under `$XDG_RUNTIME_DIR/playhouse` when the session has one and
 * the path fits a Unix socket address, otherwise under `/tmp/playhouse-bridge/<uid>`. Keep the two
 * in step; profile.test.mjs pins the result.
 */
export function bridgeSocket(service, platform, env, uid) {
  const name = createHash('sha256').update(service).digest('hex').slice(0, 32) + '.sock'
  const runtime = env.XDG_RUNTIME_DIR
  if (platform === 'linux' && runtime?.startsWith('/')) {
    const socket = join(runtime, 'playhouse', name)
    if (Buffer.byteLength(socket) < 108) return socket
  }
  return `/tmp/playhouse-bridge/${uid}/${name}`
}

/**
 * The profile a window runs in: its Swift data directory, preferences, managed worktrees and the
 * bridge service and socket its daemon serves. A packaged release uses its fixed worktree identity
 * and its own data folder. Development and a packaged test build (`testBuild`, which
 * electron-builder.cjs makes with PLAYHOUSE_ELECTRON_TEST_ID) use the DEBUG test identity in
 * PLAYHOUSE_ELECTRON_ID and a temporary profile. A test build also keeps the bridge service and
 * socket it is given, since the update installer reopens it on the service it ran on.
 */
export function profile(directory, packaged, appData, overrides = process.env, { testBuild = false } = {}) {
  const root = realpathSync(directory)
  const id = packaged ? 'com.playhouse.app.worktree.we1ec700000000001' : overrides.PLAYHOUSE_ELECTRON_ID
  if (!id) throw Error('Launch development through pnpm start')
  // run.sh uses the native bundle directly. Isolated development always has an .e2e. ID.
  const shared = !packaged && !testBuild && process.platform === 'darwin' &&
    /^com\.playhouse\.app(?:\.worktree\.w[0-9a-f]{16})?$/.test(id)
  if (shared && (id !== overrides.PLAYHOUSE_PROFILE_BUNDLE_ID || !overrides.PLAYHOUSE_DATA_DIRECTORY ||
    overrides.PLAYHOUSE_DATA_DIRECTORY !== overrides.PLAYHOUSE_PROFILE_DATA_DIRECTORY)) {
    throw Error('Native profile mismatch. Launch through scripts/run.sh')
  }
  const service = (testBuild && overrides.PLAYHOUSE_BRIDGE_SERVICE_NAME) || id + '.bridge'
  const socket = ((testBuild || shared) && overrides.PLAYHOUSE_BRIDGE_SOCKET_PATH) ||
    bridgeSocket(service, process.platform, { ...process.env, ...overrides }, process.getuid())
  const dataDirectory = shared ? /** @type {string} */ (overrides.PLAYHOUSE_DATA_DIRECTORY) : !packaged ? join(root, 'data') : process.platform === 'darwin'
    ? join(appData, 'Playhouse', 'Worktrees', 'we1ec700000000001')
    : join(root, 'playhouse')
  const request = packaged || shared ? { dataDirectory } : {
    dataDirectory, defaultsSuite: join(root, 'preferences'), worktreeDirectory: join(dataDirectory, 'task-worktrees')
  }
  const env = {
    ...process.env, ...overrides,
    PLAYHOUSE_DATA_DIRECTORY: dataDirectory,
    PLAYHOUSE_BRIDGE_SERVICE_NAME: service,
    PLAYHOUSE_BRIDGE_SOCKET_PATH: socket
  }
  if (process.platform === 'linux') env.XDG_DATA_HOME = root
  delete env.PLAYHOUSE_E2E_DEFAULTS_SUITE
  delete env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY
  if (!packaged && !shared) {
    // Swift accepts a development identity's data directory only under the temporary directory,
    // and on macOS it tells /private/var from /var only once the folder exists, so create it
    // before the daemon or the CLI first opens the store.
    mkdirSync(dataDirectory, { recursive: true, mode: 0o700 })
    env.PLAYHOUSE_E2E_DEFAULTS_SUITE = request.defaultsSuite
    env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY = request.worktreeDirectory
  }
  return { request, env, socket }
}
