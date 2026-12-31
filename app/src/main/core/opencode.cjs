const { spawn } = require('node:child_process')
const { randomUUID } = require('node:crypto')
const { createInterface } = require('node:readline')
const { Readable } = require('node:stream')
const { once } = require('node:events')

function client(url,password,signal) {
    async function api(path, body, method = body ? 'POST' : 'GET') {
      const response = await fetch(url + '/api/' + path, {
        method, redirect:'error', signal: path === 'event' ? signal : AbortSignal.any([signal,AbortSignal.timeout(30000)]),
        headers: { authorization:'Basic ' + Buffer.from('opencode:' + password).toString('base64'), 'content-type':'application/json' },
        body: JSON.stringify(body)
      })
      if (!response.ok) throw Error('OpenCode request failed (' + response.status + ').')
      if (path === 'event') {
        const input = Readable.fromWeb(response.body)
        // readline removes its error listener on close, before fetch finishes aborting.
        input.on('error', () => input.destroy())
        const lines = createInterface({ input })
        lines.once('close', () => input.destroy())
        return lines
      }
      if (response.status !== 204) {
        const body=await response.json()
        return body.data??body
      }
    }
    return api
}

async function connect(config, operation) {
  if (config.profile && !config.env.PLAYHOUSE_MONITOR_ID) {
    return require('./open-server.cjs').use(config,async(server,persist)=>{
      const controller=new AbortController()
      const api=client('http://127.0.0.1:'+server.port,server.password,controller.signal)
      try {
        const {version}=await api('info')
        const [major,minor]=version.split('.').map(Number)
        if (major<2 || major===2 && minor<4) require('./errors.cjs').fail('operation_failed','OpenCode is too old for Playhouse. Install 2.4.0 or later.')
        return await operation(api,server,persist)
      } finally {controller.abort()}
    })
  }
  const password = randomUUID()
  const env = { ...config.env, OPENCODE_PASSWORD: password, OPENCODE_DISABLE_AUTOUPDATE: '1' }
  const child = spawn(config.executable, ['serve','--hostname','127.0.0.1','--port','0'], {
    cwd: config.cwd, env, stdio: ['ignore','pipe','ignore'], detached: true
  })
  const controller = new AbortController()
  const { signal } = controller
  const abort = () => controller.abort()
  child.on('error',abort)
  child.once('exit',abort)
  const timeout = setTimeout(abort,15000)
  config.signal?.addEventListener('abort',abort,{ once:true })
  try {
    config.signal?.throwIfAborted()
    if (!child.pid) throw Error('Cannot start OpenCode.')
    config.started?.(child.pid)
    const lines = createInterface({ input: child.stdout })
    const ready = Promise.withResolvers()
    lines.on('line', line => {
      const url = line.match(/Server listening on (http:\/\/127\.0\.0\.1:\d+)\s*$/)
      if (url) ready.resolve(url[1])
    })
    signal.addEventListener('abort', () => ready.reject(Error('OpenCode did not start.')), { once:true })
    const url = await ready.promise
    clearTimeout(timeout)
    return await operation(client(url,password,signal))

  } finally {
    clearTimeout(timeout)
    config.signal?.removeEventListener('abort',abort)
    abort()
    if (child.pid && child.exitCode === null && !child.signalCode) {
      const exit = once(child,'exit').catch(() => {})
      try { process.kill(-child.pid,'SIGKILL') } catch {}
      await exit
    }
  }
}
async function models(config) {
  return connect(config, async api => {
    let [data, selected] = await Promise.all([api('model'), api('model/default')])
    if (data.every(m=>m.providerID==='builtin')) {
      await require('node:timers/promises').setTimeout(250)
      data=await api('model')
    }
    return data.map(item => ({ id:item.providerID+'/'+item.id, name:item.name,
      isDefault: item.providerID === selected.providerID && item.id === selected.id,
      supportedEfforts: item.variants?.map(v => v.id) }))
  })
}

async function session(api, config) {
  const info = await api('session', { location:{ directory:config.cwd },
    permissions: config.permissions ?? [{ action:'*',resource:'*',effect:'allow' }] })
  const path = 'session/' + encodeURIComponent(info.id)
  if (config.model) {
    const [providerID,...parts] = config.model.split('/')
    await api(path+'/model',{ model:{ providerID,id:parts.join('/'),variant:config.effort } },'PUT')
  }
  return path
}
async function monitor(config, text, stop) {
  return connect(config, async api => {
    const path = await session(api,config)
    const lines = await api('event')
    lines.on('error', () => lines.close())
    const events = lines[Symbol.asyncIterator]()
    let answer = ''
    try {
      if (stop) text += '\nReturn a JSON object with just the boolean key stop.'
      await api(path+'/prompt',{ text })
      for await (const line of events) {
        if (!line.startsWith('data:')) continue
        const { type,data } = JSON.parse(line.slice(5))
        if (type === 'form.created') throw Error('Monitor requested user input.')
        if (type === 'session.text.delta') answer += data.delta
        if (type === 'session.execution.failed') throw Error('OpenCode action failed.')
        if (type === 'session.execution.succeeded') {
          if (!stop) return
          const result = JSON.parse(answer)
          if (typeof result.stop !== 'boolean') throw Error('Invalid stop decision.')
          return result.stop
        }
      }
      throw Error('OpenCode disconnected.')
    } finally { lines.close() }
  })
}
module.exports = { models, monitor, connect, session }
