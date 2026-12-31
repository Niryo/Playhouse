const { spawn, execFileSync } = require('node:child_process')
const { constants, homedir } = require('node:os')
const { statSync } = require('node:fs')
const { isAbsolute } = require('node:path')
const { invalid, fail } = require('./errors.cjs')
const limit = 10 * 1024 * 1024

async function request({ url, method, headers, body, timeout = 30 }, signal) {
  if (!['http:', 'https:'].includes(URL.parse(url)?.protocol)) invalid('Expected an HTTP or HTTPS URL.')
  if (!Number.isFinite(timeout) || timeout <= 0 || timeout > 600) invalid('Invalid HTTP timeout.')
  try {
    const response = await fetch(url, { method, headers, body, signal: AbortSignal.any([signal, AbortSignal.timeout(Math.ceil(timeout * 1000))]) })
    const parts = []
    let size = 0
    for await (const bytes of response.body ?? []) {
      if ((size += bytes.length) > limit) throw Error('Response too large.')
      parts.push(bytes)
    }
    return { url: response.url, redirected: response.redirected, status: response.status, statusText: response.statusText,
      headers: Object.fromEntries(response.headers), body: Buffer.concat(parts).toString() }
  } catch (error) { fail(error.name === 'TimeoutError' ? 'timeout' : 'network_error', error.message) }
}

function terminate(child) {
  if (!child.pid || child.exitCode != null || child.signalCode != null) return
  const targets = new Set([child.pid])
  try {
    const rows = execFileSync('/bin/ps', ['-axo', 'pid=,ppid='], { encoding: 'utf8', timeout: 1000 })
      .trim().split('\n').map(row => row.trim().split(/\s+/).map(Number))
    let count
    do {
      count = targets.size
      for (const [pid, parent] of rows) if (targets.has(parent)) targets.add(pid)
    } while (count !== targets.size)
  } catch {}
  for (const pid of [...targets].reverse()) {
    try { process.kill(pid, 'SIGKILL') } catch {}
  }
  try { process.kill(-child.pid, 'SIGKILL') } catch {}
}

function shell(runtime, { command, args = [], cwd = homedir(), env = {}, stdin = '', timeout = 60, pluginID }, cancellation) {
  const string = value => typeof value === 'string' && !value.includes('\0')
  if (!string(command) || !command.trim() || !Array.isArray(args) || !args.every(string) ||
      !env || typeof env !== 'object' || Array.isArray(env) || !Object.entries(env).every(([k,v]) => k && string(k) && !k.includes('=') && string(v)) ||
      !string(cwd) || !isAbsolute(cwd) || !statSync(cwd, { throwIfNoEntry: false })?.isDirectory() ||
      typeof stdin !== 'string' || !Number.isFinite(timeout) || timeout <= 0 || timeout > 600) invalid('Invalid Bash options.')
  return new Promise((resolve, reject) => {
    const child = spawn('/bin/bash', ['-c', command, 'bash', ...args], { detached: true, cwd, env: { ...process.env, ...env } })
    const stop = () => terminate(child)
    runtime.commands.add(stop)
    cancellation?.addEventListener('abort', stop, { once: true })
    let expired = false
    const timer = setTimeout(() => { expired = true; stop() }, timeout * 1000)
    let truncated = false
    function collect(stream) {
      const parts = []
      let remaining = limit
      stream.on('data', bytes => {
        if (bytes.length > remaining) truncated = true
        if (remaining) parts.push(bytes.subarray(0, remaining))
        remaining = Math.max(0, remaining - bytes.length)
      })
      return () => Buffer.concat(parts).toString()
    }
    const stdout = collect(child.stdout), stderr = collect(child.stderr)
    child.stdin.on('error', () => {})
    child.stdin.end(stdin)
    child.once('error', reject)
    child.once('exit', () => {
      const drain = setTimeout(() => { child.stdout.destroy(); child.stderr.destroy() }, 200)
      drain.unref()
    })
    child.once('close', (code, signal) => {
      clearTimeout(timer)
      runtime.commands.delete(stop)
      cancellation?.removeEventListener('abort', stop)
      const exitCode = code ?? 128 + constants.signals[signal]
      runtime.log('shell.run.finished', { pluginID, outcome: expired ? 'timeout' : 'completed', exitCode })
      if (expired) reject(Object.assign(Error('Command timed out.'), { code: 'timeout' }))
      else resolve({ stdout: stdout(), stderr: stderr(), exitCode, truncated })
    })
  })
}
module.exports = { shell, request }
