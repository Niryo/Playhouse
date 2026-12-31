const { configuration } = require('./turns.cjs')
const { codex } = require('./codex.cjs')
const { claude } = require('./claude.cjs')
const { promisify } = require('node:util')
const { execFile } = require('node:child_process')
const fs = require('node:fs')
const { homedir } = require('node:os')
const { join } = require('node:path')
const providers = ['claude','codex','opencode']
const {label,claudeEvent,codexWindows}=require('./usage-windows.cjs')
const title = text => text && text[0].toUpperCase() + text.slice(1)
const file = runtime => join(runtime.profile.request.dataDirectory, 'agent-usage.json')
function load(runtime) {
  if (!runtime.usage) {
    try { runtime.usage = JSON.parse(fs.readFileSync(file(runtime), 'utf8')) }
    catch { runtime.usage = {} }
    for (const entry of Object.values(runtime.usage)) entry.loginInProgress = false
  }
  return runtime.usage
}
function report(runtime) {
  const state = load(runtime)
  return { providers: providers.map(provider => {
    const entry = state[provider] ?? { provider, installed: false }
    if (!entry.snapshot) return entry
    const snapshot = structuredClone(entry.snapshot)
    for (const window of snapshot.windows) {
      window.isReset = false
      if (window.resetsAt && window.resetsAt <= Date.now() / 1000) {
        Object.assign(window, { isReset: true, usedPercent: 0, resetsAt: undefined })
        if (snapshot.limiting === window.id) snapshot.status = 'allowed'
      }
    }
    return { ...entry, snapshot }
  }) }
}
function publish(runtime, value) {
  const state = load(runtime)
  state[value.provider] = value
  const path = file(runtime)
  const temp = path + '.' + process.pid
  fs.writeFileSync(temp, JSON.stringify(state), { mode: 0o600 })
  fs.renameSync(temp, path)
  runtime.events.emit('usage', report(runtime))
}
function snapshot(previous, changes, extra = {}) {
  const windows = new Map((previous?.windows ?? []).map(window => [window.id, window]))
  for (const [id, value] of Object.entries(changes)) {
    if (!value) continue
    const window = { ...windows.get(id), id, label: value.label ?? label(id) }
    if (Number.isFinite(value.usedPercent)) window.usedPercent = value.usedPercent
    if (Number.isFinite(value.resetsAt)) window.resetsAt = value.resetsAt
    windows.set(id, window)
  }
  return { ...previous, updatedAt: Date.now() / 1000, windows: [...windows.values()], ...extra }
}
function rateEvent(runtime, info) {
  const entry = load(runtime).claude ?? { provider: 'claude', installed: true }
  const parsed = claudeEvent(info)
  if (!parsed) return
  const {changes,...extra} = parsed
  publish(runtime, { ...entry, snapshot: snapshot(entry.snapshot, changes, extra) })
}
async function refresh(runtime, provider, args, environment) {
  const prior = load(runtime)[provider]
  if (prior?.loginInProgress) return
  let config
  try {
    config = configuration(runtime.profile, { conversationProvider: provider, contextFolders: [], repositoryWorktrees: [] }, args, environment)
  } catch { return publish(runtime, { provider, installed: false }) }
  const turn = {}
  const timeout = runtime.profile.test && provider === 'codex' ? Number(environment.PLAYHOUSE_E2E_CODEX_ACCOUNT_READ_TIMEOUT_SECONDS) || 10 : 10
  const timer = setTimeout(() => turn.cancel?.(), timeout * 1000)
  try {
    let entry = { ...prior, provider, installed: true }
    if (provider==='opencode') {
      const {stdout}=await promisify(execFile)(config.executable,['auth','list','--standalone','--format','json'],{env:config.env,timeout:8000})
      const accounts=JSON.parse(stdout).map(a=>a.integrationID).filter(Boolean)
      entry={provider,installed:true,loggedIn:!!accounts.length,account:accounts.join(', ')||undefined}
    } else if (provider === 'codex') {
      const { rateLimits, rateLimitsByLimitId, account, plan, loggedIn } = await codex(turn, { ...config, account: true })
      if (account) Object.assign(entry, { authError:undefined, account, loggedIn, plan: title(plan) })
      else if (loggedIn === false) entry = { provider, installed: true, loggedIn: false, authError:prior?.authError }
      if (rateLimits) entry.snapshot = snapshot(entry.snapshot, codexWindows(rateLimits,rateLimitsByLimitId),
        { credits: rateLimits.credits, status: rateLimits.rateLimitReachedType || rateLimits.primary?.usedPercent >= 100 || rateLimits.secondary?.usedPercent >= 100 ? 'rejected' : 'allowed' })
    } else {
      const [account, usage] = await Promise.allSettled([
        promisify(execFile)(config.executable, ['auth','status','--json'], { cwd: homedir(), env: config.env, timeout: 8000 })
          .catch(error => { if (error.stdout) return error; throw error }).then(value => JSON.parse(value.stdout)),
        claude(turn, { ...config, metadata: true, usage: true })
      ])
      if (account.value?.loggedIn) Object.assign(entry, { authError:undefined, loggedIn: true, account: account.value.email, plan: title(account.value.subscriptionType) })
      if (account.value?.loggedIn === false) entry = { provider, installed: true, loggedIn: false, authError:prior?.authError }
      const limits = usage.value?.rate_limits
      if (limits && usage.value.rate_limits_available !== false && entry.loggedIn !== false) {
        const changes = {}
        for (const [key, row] of Object.entries(limits)) {
          if (!row || row.is_enabled === false || !Number.isFinite(row.utilization)) continue
          const id = key === 'extra_usage' ? 'overage' : key
          changes[id] = { usedPercent: row.utilization, resetsAt: Date.parse(row.resets_at) / 1000 }
        }
        if (changes.overage && !Number.isFinite(changes.overage.resetsAt)) {
          changes.overage.resetsAt = entry.snapshot?.windows.find(row => row.id === 'overage')?.resetsAt
        }
        const rejected = limits.extra_usage?.spend_limit_reached || Object.values(changes).some(row => row.usedPercent >= 100)
        entry.snapshot = snapshot(null, changes, { status: rejected ? 'rejected' : 'allowed' })
      }
    }
    if (prior === load(runtime)[provider]) publish(runtime, entry)
  } catch { runtime.log('usage.refresh.failed', { provider }) }
  finally { clearTimeout(timer) }
}

async function usage(runtime, args, environment) {
  if (args.refresh) await Promise.all(providers.map(provider => refresh(runtime, provider, args, environment)))
  return report(runtime)
}
async function watch(runtime, args, environment, event, signal) {
  const emit = value => event('usage_state', value)
  emit(report(runtime))
  const seconds = runtime.profile.test && Number(environment.PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS) || 30
  const timer = setInterval(() => usage(runtime, { ...args, refresh: true }, environment).catch(() => {}), Math.max(1, seconds) * 1000)
  try { return await runtime.subscribe('usage', emit, signal) }
  finally { clearInterval(timer) }
}
module.exports = { login, usage, watch, rateEvent, refresh, report }

function claudeAuth(config, action) {
  return new Promise(resolve => {
    const child = require('node:child_process').spawn(config.executable, ['auth', action], {
      cwd: homedir(), env: config.env, stdio: ['ignore', 'ignore', 'pipe'], timeout: 300000
    })
    let reason = 'Claude could not complete sign-in.'
    child.stderr.on('data', chunk => {
      if (/network/i.test(chunk)) reason = 'Check your network connection and try again.'
      if (/open browser/i.test(chunk)) reason = 'The browser could not be opened.'
    })
    child.once('error', () => resolve(reason))
    child.once('exit', code => {
      child.stderr.destroy()
      resolve(code === 0 ? null : reason)
    })
  })
}
async function login(runtime, args, environment, switching) {
  const { invalid, fail } = require('./errors.cjs')
  const { provider } = args
  if (!providers.includes(provider)) invalid('Unknown provider.')
  const prior = load(runtime)[provider] ?? { provider, installed: true }
  if (prior.loginInProgress) fail('operation_failed', 'Sign-in is already in progress.')
  const config = configuration(runtime.profile, { conversationProvider: provider, contextFolders: [], repositoryWorktrees: [] }, args, environment)
  const logout = switching && prior.loggedIn !== false
  const reset = { provider, installed: true, loggedIn: false, loginInProgress: false }
  publish(runtime, { ...prior, loginInProgress: true, authError: undefined })
  async function done(authError) {
    publish(runtime, { ...reset, authError })
    if (authError) runtime.log(provider + '.auth.failed', { reason: authError })
    else await refresh(runtime, provider, args, environment)
  }
  if (provider === 'codex') {
    let fallback = prior
    try {
      return await codex({}, { ...config, logout, loggedOut() {
        fallback = reset
        publish(runtime, { ...reset, loginInProgress: true })
      }, login: ok => done(ok ? undefined : 'Codex could not complete browser sign-in.') })
    } catch {
      publish(runtime, fallback)
      fail('operation_failed', 'Codex could not start browser sign-in.')
    }
  }
  const reason = logout && await claudeAuth(config, 'logout')
  if (reason) {
    publish(runtime, prior)
    fail('operation_failed', reason)
  }
  publish(runtime, { ...reset, loginInProgress: true })
  claudeAuth(config, 'login').then(done).catch(() => runtime.log('claude.auth.failed', {}))
  return { loginURL: null }
}
