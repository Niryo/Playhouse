import { createHash } from 'node:crypto'
import { realpathSync } from 'node:fs'
import { join } from 'node:path'

export function profile(directory, packaged, appData, overrides = process.env) {
  const root = realpathSync(directory)
  const id = packaged ? 'com.playhouse.app.worktree.we1ec700000000001' : overrides.PLAYHOUSE_ELECTRON_ID
  if (!id) throw Error('Launch development through pnpm start')
  const service = id + '.bridge'
  const key = createHash('sha256').update(service).digest('hex').slice(0, 32)
  const socket = `/tmp/playhouse-bridge/${process.getuid()}/${key}.sock`
  const dataDirectory = !packaged ? join(root, 'data') : process.platform === 'darwin'
    ? join(appData, 'Playhouse', 'Worktrees', 'we1ec700000000001')
    : join(root, 'playhouse')
  const request = packaged ? { dataDirectory } : {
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
  if (!packaged) {
    env.PLAYHOUSE_E2E_DEFAULTS_SUITE = request.defaultsSuite
    env.PLAYHOUSE_E2E_WORKTREE_DIRECTORY = request.worktreeDirectory
  }
  return { request, env, socket }
}
