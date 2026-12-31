import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { renameSync, mkdirSync, writeFileSync, realpathSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { tmpdir } from 'node:os'
import { fileURLToPath } from 'node:url'
import electron from 'electron'

const app = dirname(fileURLToPath(import.meta.url))
const quote = value => "'" + value.replaceAll("'", "'\\''") + "'"

export function launcher(bin, environment) {
  mkdirSync(bin, { recursive: true })
  const file = join(bin, 'playhouse-cli')
  const variables = { ...environment,
    PLAYHOUSE_DEV_ELECTRON: electron, PLAYHOUSE_DEV_APP: app }
  const lines = Object.entries(variables).map(([key, value]) => 'export ' + key + '=' + quote(value))
  const temp = file + '.' + process.pid
  writeFileSync(temp, ['#!/bin/sh', 'set -eu', ...lines,
    'export PLAYHOUSE_BIN="$(cd "$(dirname "$0")" && pwd -P)"',
    'export PLAYHOUSE_CLI_EXECUTABLE="$PLAYHOUSE_BIN/playhouse-cli"',
    'exec ' + quote(process.execPath) + ' ' + quote(join(app, 'out/runtime/cli/index.cjs')) + ' "$@"', ''].join('\n'), { mode: 0o755 })
  renameSync(temp, file)
}

export function development(directory) {
  const digest = value => createHash('sha256').update(value).digest('hex').slice(0, 16)
  const root = directory || join(tmpdir(), 'playhouse-electron-' + digest(process.cwd()))
  mkdirSync(root, { recursive: true, mode: 0o700 })
  const prefix = JSON.parse(execFileSync('bash', ['../scripts/app-profile.sh', '..'])).bundleID
  const id = prefix + '.e2e.electron-' + digest(realpathSync(root))
  const contents = join(root, 'Playhouse.app/Contents')
  const bin = process.platform === 'darwin' ? join(contents, 'MacOS') : join(root, 'bin')
  const env = { PLAYHOUSE_BIN: bin, PLAYHOUSE_ELECTRON_PROFILE: root, PLAYHOUSE_ELECTRON_ID: id }
  launcher(bin, env)
  if (process.platform === 'darwin') writeFileSync(join(contents, 'Info.plist'),
    '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>' + id + '</string></dict></plist>')
  return env
}
