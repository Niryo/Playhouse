import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { renameSync, copyFileSync, existsSync, mkdirSync, rmSync, symlinkSync, writeFileSync, readFileSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'

// Swift only accepts temporary store overrides from a DEBUG test identity.
// Give each test profile its own executable identity and default bridge endpoint.
export function development(directory) {
  const digest = value => createHash('sha256').update(value).digest('hex').slice(0, 16)
  const root = directory || join(tmpdir(), 'playhouse-electron-' + digest(process.cwd()))
  mkdirSync(root, { recursive: true, mode: 0o700 })
  const source = process.env.PLAYHOUSE_BIN
  const mac = process.platform === 'darwin'
  const identity = mac ? null : JSON.parse(readFileSync(join(source, 'playhouse-identity.json')))
  const prefix = mac ? JSON.parse(execFileSync('bash', ['../scripts/app-profile.sh', '..'])).bundleID
    : identity.applicationIdentifier.split('.e2e.')[0]
  const id = prefix + '.e2e.electron-' + digest(realpathSync(root))
  const contents = join(root, 'Playhouse.app/Contents')
  const bin = mac ? join(contents, 'MacOS') : join(root, 'bin')
  mkdirSync(bin, { recursive: true })
  for (const tool of ['playhouse-cli', 'playhouse-daemon']) {
    copyFileSync(join(source, tool), join(bin, tool + '.new'))
    renameSync(join(bin, tool + '.new'), join(bin, tool))
  }
  // The daemon runs catalog pages and plugins from the plugin runtime it ships with: the bundle's
  // Resources/PluginRuntime on macOS, a PluginRuntime folder beside the executables on Linux.
  const runtime = mac ? join(source, '../Resources/PluginRuntime') : join(source, 'PluginRuntime')
  const runtimeLink = mac ? join(contents, 'Resources/PluginRuntime') : join(bin, 'PluginRuntime')
  if (existsSync(runtime)) {
    mkdirSync(join(runtimeLink, '..'), { recursive: true })
    rmSync(runtimeLink, { recursive: true, force: true })
    symlinkSync(realpathSync(runtime), runtimeLink)
  }
  if (mac) {
    writeFileSync(join(contents, 'Info.plist'),
      `<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${id}</string></dict></plist>`)
  } else {
    writeFileSync(join(bin, 'playhouse-identity.json'), JSON.stringify({
      ...identity, applicationIdentifier: id, bridgeIdentifier: id + '.bridge'
    }))
  }
  return { PLAYHOUSE_BIN: bin, PLAYHOUSE_ELECTRON_PROFILE: root, PLAYHOUSE_ELECTRON_ID: id }
}
