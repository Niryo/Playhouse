import { development } from './dev-bin.mjs'
import electron from 'electron'
import { execFileSync, spawn } from 'node:child_process'

const profile = development(process.env.PLAYHOUSE_ELECTRON_PROFILE)
const runtime = process.platform === 'darwin'
  ? execFileSync('bash', ['../scripts/dev-runtime-mac.sh', profile.PLAYHOUSE_ELECTRON_ID], { encoding: 'utf8' }).trim()
  : electron
const child = spawn(runtime, ['.'], { stdio: 'inherit', env: { ...process.env, ...profile } })
child.on('exit', code => { process.exitCode = code ?? 1 })
