import { development } from './dev-bin.mjs'
import electron from 'electron'
import { spawn } from 'node:child_process'

const child = spawn(electron, ['.'], { stdio: 'inherit', env: { ...process.env, ...development(process.env.PLAYHOUSE_ELECTRON_PROFILE) } })
child.on('exit', code => { process.exitCode = code ?? 1 })
