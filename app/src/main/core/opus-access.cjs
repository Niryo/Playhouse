const { Worker, parentPort, workerData } = require('node:worker_threads')
const path = require('node:path')
const fs = require('node:fs')
const opus = 'claude-opus-5-6'

// Claude Code 2.1.352 can serve 5.6 while initialize still resolves Opus to
// 5.5. Only local API successes identify both the account and organization.
// Never read conversation content or send the event data back to the app.
function hasAccess({ directory, config }) {
  const identity = () => JSON.parse(fs.readFileSync(config, 'utf8')).oauthAccount
  const account = identity()
  if (!account?.accountUuid || !account.organizationUuid) return false
  const matches = auth => auth?.account_uuid === account.accountUuid &&
    auth.organization_uuid === account.organizationUuid
  const files = []
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    if (!entry.isFile() || !/^1p_failed_events\..+\.json$/.test(entry.name)) continue
    const file = path.join(directory, entry.name)
    const stat = fs.statSync(file, { throwIfNoEntry: false })
    if (stat && stat.size <= 1024 * 1024) files.push({ file, time: stat.mtimeMs })
  }
  for (const { file } of files.sort((a,b) => b.time - a.time).slice(0, 64)) {
    let data
    try { data = fs.readFileSync(file, 'utf8') } catch { continue }
    for (const line of data.split('\n')) {
      if (!line.includes(opus)) continue
      let event
      try { event = JSON.parse(line).event_data } catch { continue }
      const age = Date.now() - Date.parse(event?.client_timestamp)
      if (event?.event_name !== 'tengu_api_success' || event.model !== opus ||
          !matches(event.auth) || !(age >= 0 && age < 7 * 86400000)) continue
      const current = identity()
      return current?.accountUuid === account.accountUuid && current.organizationUuid === account.organizationUuid
    }
  }
  return false
}

if (workerData?.opusAccess) {
  try { parentPort.postMessage(hasAccess(workerData)) } catch { parentPort.postMessage(false) }
}

let recent
async function check(config, directory) {
  // Rewrites and atomic replacements both invalidate a short burst of
  // picker requests. Never share evidence between config directories.
  const stat = await fs.promises.stat(config, { bigint: true })
  const events = await fs.promises.stat(directory, { bigint: true })
  const key = JSON.stringify([config, String(stat.ino), String(stat.ctimeNs), String(events.ctimeNs)])
  if (recent?.key === key && recent.until > Date.now()) return recent.pending
  const pending = new Promise(resolve => {
    const worker = new Worker(__filename, { workerData: { opusAccess: true, directory, config } })
    worker.once('message', resolve)
    worker.once('error', () => resolve(false))
    worker.once('exit', () => resolve(false))
  })
  recent = { key, pending, until: Date.now() + 2000 }
  return pending
}

async function compatible(models, profile, args, environment) {
  if (!models.some(model => model.id === 'claude-opus-5-5')) return models
  const env = { ...process.env, ...environment }
  const custom = args.__claudeConfigDirectory || env.CLAUDE_CONFIG_DIR
  if ((profile.test && !custom) || env.ANTHROPIC_API_KEY || env.ANTHROPIC_AUTH_TOKEN ||
      env.ANTHROPIC_BASE_URL || env.CLAUDE_CODE_OAUTH_TOKEN || env.CLAUDE_CODE_USE_BEDROCK ||
      env.CLAUDE_CODE_USE_VERTEX || env.CLAUDE_CODE_USE_FOUNDRY) return models
  const root = custom || path.join(env.HOME, '.claude')
  const config = path.join(custom || env.HOME, '.claude.json')
  const allowed = await check(config, path.join(root, 'telemetry')).catch(() => false)
  return allowed ? models.map(model => model.id === 'claude-opus-5-5'
    ? { ...model, id: opus, name: 'Opus 5.6' } : model) : models
}
module.exports = { compatible }
