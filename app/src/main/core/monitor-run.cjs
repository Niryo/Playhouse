const { spawn } = require('node:child_process')
const fs = require('node:fs')
const { join } = require('node:path')
const { blob } = require('./store.cjs')
const { startTime } = require('./provider-io.cjs')

function invoke(manager, run, executable, args, options) {
  run.signal.throwIfAborted()
  return new Promise((resolve, reject) => {
    const child = spawn(executable, args, { ...options, detached: true, stdio: ['ignore','pipe','ignore'] })
    const kill = () => {
      if (child.pid) try { process.kill(-child.pid, 'SIGKILL') } catch {}
    }
    child.once('error', () => reject(Error('Could not launch monitor step.')))
    if (!child.pid) return
    const processData = blob({ pid: child.pid, started: startTime(child.pid) })
    manager.db.prepare('UPDATE monitors SET process=? WHERE claim=?').run(processData,run.token)
    run.signal.addEventListener('abort',kill,{ once: true })
    let output = ''
    child.stdout.setEncoding('utf8').on('data', text => {
      if (output.length < 1024*1024) output += text
    })
    child.once('exit', code => {
      run.signal.removeEventListener('abort',kill)
      child.stdout.destroy()
      if (run.signal.aborted) reject(run.signal.reason)
      else resolve({ code, output })
    })
  })
}

async function execute(manager, run, id, config, event, request) {
  const { profile } = manager.runtime
  const root = profile.request.dataDirectory
  const directory = fs.mkdtempSync(join(root,'monitor-run-'))
  const cli = join(profile.bin, fs.existsSync(join(profile.bin,'playhouse-cli')) ? 'playhouse-cli' : 'index.cjs')
  const env = { ...process.env, ...request.environment, PLAYHOUSE_CLI: cli, PLAYHOUSE_CLI_EXECUTABLE: cli,
    PLAYHOUSE_DATA_DIRECTORY: root, PLAYHOUSE_ELECTRON_ID: profile.bundleIdentifier,
    PLAYHOUSE_BRIDGE_SERVICE_NAME: profile.service, PLAYHOUSE_BRIDGE_SOCKET_PATH: profile.socket,
    PLAYHOUSE_MONITOR_ID: id, PLAYHOUSE_MONITOR_RUN_TOKEN: run.token }
  delete env.ELECTRON_RUN_AS_NODE
  const call = (file, args) => invoke(manager, run, file, args, { cwd: config.workingDirectory, env })
  async function step(value, stop) {
    if (value.kind === 'prompt' && config.provider === 'opencode') {
      const executable = profile.test ? request.arguments?.__opencodeExecutable : 'opencode'
      if (!executable) throw Error('Provider unavailable.')
      return require('./opencode.cjs').monitor({ ...config, env, executable, cwd:config.workingDirectory,
        signal: run.signal, started(pid) {
          manager.db.prepare('UPDATE monitors SET process=? WHERE claim=?').run(blob({ pid,started:startTime(pid) }),run.token)
        } }, value.text, stop)
    }
    if (value.kind === 'prompt') return prompt(call,config,value.text,stop,directory,profile,request)
    const { code } = await call('/bin/bash',['-c',value.text])
    if (stop && code === 1) return false
    if (code !== 0) throw Error((stop ? 'Stop check' : 'Action') + ' failed (exit ' + code + ')')
    return true
  }
  try {
    if (event) {
      env.PLAYHOUSE_MONITOR_EVENT_FILE = join(directory,'event.json')
      fs.writeFileSync(env.PLAYHOUSE_MONITOR_EVENT_FILE,JSON.stringify(event))
    }
    if (config.stopCondition && await step(config.stopCondition,true)) run.disposition ??= 'stop'
    if (!run.disposition) await step(config.action,false)
  } finally { fs.rmSync(directory,{ recursive: true, force: true }) }
}
module.exports = { execute }

async function prompt(call,config,text,stop,directory,profile,request) {
  const provider = config.provider ?? 'codex'
  const executable = profile.test ? request.arguments?.['__'+provider+'Executable'] : provider
  if (!executable) throw Error('Provider unavailable.')
  const codex = provider === 'codex'
  const required = [...(codex ? ['needsInput'] : []), ...(stop ? ['stop'] : [])]
  const properties = Object.fromEntries(required.map(name => [name,{ type:'boolean' }]))
  const schema = JSON.stringify({ type:'object', properties, required, additionalProperties:false })
  const file = join(directory,'schema.json')
  const answer = join(directory,'answer.json')
  if (codex) fs.writeFileSync(file,schema)
  const args = codex ? ['exec','--ephemeral','--json','--sandbox','danger-full-access','-c','approval_policy="never"',
    '--output-schema',file,'--output-last-message',answer] :
    ['--print','--dangerously-skip-permissions','--no-session-persistence','--output-format','json']
  if (!codex && stop) args.push('--json-schema',schema)
  if (config.model) args.push('--model',config.model)
  if (config.effort) args.push(...(codex ? ['-c','model_reasoning_effort="'+config.effort+'"'] : ['--effort',config.effort]))
  text += '\nRun unattended. Use "$PLAYHOUSE_CLI" monitor notify "$PLAYHOUSE_MONITOR_ID" --message to send a notification.'
  if (stop) text += '\nSet stop to true only when the stop condition is met.'
  if (codex) text += '\nSet needsInput if you require user input.'
  const { code, output } = await call(executable,[...args,text])
  if (code !== 0) throw Error('Unattended prompt failed.')
  let result
  try { result = JSON.parse(codex ? fs.readFileSync(answer,'utf8') : output) }
  catch { throw Error('Invalid monitor response.') }
  if (result.needsInput || result.permission_denials?.some(row => row.tool_name === 'AskUserQuestion')) throw Error('Monitor requested user input.')
  if (result.is_error) throw Error('Monitor prompt failed.')
  const decision = codex ? result : result.structured_output
  if (stop && typeof decision?.stop !== 'boolean') throw Error('Invalid stop decision.')
  return decision?.stop
}
