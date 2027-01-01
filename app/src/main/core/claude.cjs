const { connect } = require('./provider-io.cjs')
const { randomUUID } = require('node:crypto')
const { createInterface } = require('node:readline')

async function claude(turn, config) {
  const { env, instructions, roots, session, args } = config
  function contentFor(input) {
    const content = [{ type: 'text', text: input.message }]
    for (const url of input.images ?? []) {
      const [, media_type, data] = /^data:([^;]+);base64,(.+)$/.exec(url)
      content.push({ type: 'image', source: { type: 'base64', media_type, data } })
    }
    return content
  }
  const sessionID = session ?? config.run?.ids.session ?? randomUUID()
  const options = config.metadata ? ['-p', '--verbose', '--input-format', 'stream-json', '--output-format', 'stream-json', '--no-session-persistence'] : ['-p', '--verbose', '--input-format', 'stream-json', '--output-format', 'stream-json',
    '--include-partial-messages', '--permission-prompt-tool', 'stdio', '--append-system-prompt', instructions,
    session ? '--resume' : '--session-id', sessionID, '--model', turn.model, '--effort', turn.effort]
  if (config.sideChat) {
    if (config.fork) options.push('--resume', config.fork, '--fork-session')
    const command = config.cli + " 'hook' 'side-chat-pre-tool-use'"
    const hooks = { PreToolUse: [{ hooks: [{ type: 'command', command }] }] }
    options.push('--permission-mode', 'default', '--disallowedTools', 'Edit,MultiEdit,Write,NotebookEdit',
      '--settings', JSON.stringify({ hooks }))
  }
  if(config.suggest) options.push('--prompt-suggestions')
  if(config.minimal) options.push('--exclude-dynamic-system-prompt-sections','--no-session-persistence')
  if (config.title) {
    options.splice(options.indexOf('--append-system-prompt'),2,'--system-prompt',instructions)
    options.push('--setting-sources','','--tools','','--strict-mcp-config','--disable-slash-commands','--permission-mode','default')
  }
  for (const root of roots.slice(1)) options.push('--add-dir', root)
  for (const dir of config.skills?.claudeAddDirectories??[]) options.push('--add-dir',dir)
  const disabled=config.skills?.claudeDisabledSkillNames
  if (config.mcp) options.push('--mcp-config',JSON.stringify({mcpServers:config.mcp}))
  const settings={...config.mcpSettings}
  if (disabled?.length) settings.skillOverrides=Object.fromEntries(disabled.map(name=>[name,'off']))
  if (config.rules?.claudeMdExcludes.length) settings.claudeMdExcludes=config.rules.claudeMdExcludes
  if (config.rules?.claudeReadsAgentsAlongsideClaude) settings.pluginConfigs={'cc-plugin-agents-md@builtin':{options:{instructionFiles:'claude-md-and-agents-md'}}}
  if (Object.keys(settings).length) options.push('--settings',JSON.stringify(settings))
  if (turn.mode === 'plan') options.push('--permission-mode', 'plan')
  else if (!config.sideChat && !config.title && !config.metadata) options.push('--dangerously-skip-permissions')
  if (turn.effort) env.CLAUDE_CODE_EFFORT_LEVEL = turn.effort
  const child = connect(config, options)
  const lines = createInterface({ input: child.stdout })
  let failure
  const stop = error => { failure = error; lines.close() }
  child.on('error', stop)
  child.stdin.on('error', stop)
  child.stderr.resume()
  turn.cancel = () => child.kill()
  const send = message => child.stdin.write(JSON.stringify(message) + '\n')
  const imageReads=new Map()
  let pending = []
  const textCalls = new Set()
  let currentCall, usage
  let streamed = ''
  let reporting = false
  let planPresented = false
  function flush(phase) {
    if (pending.length) turn.assistant(pending.join('\n\n'), phase)
    for (const id of textCalls) {
      const call = turn.calls?.get(id)
      if (call && !call.target) call.target = turn.items.at(-1)
    }
    textCalls.clear()
    pending = []
  }
  const init = config.run?.ids.init ?? randomUUID()
  turn.id = config.run?.ids.turn ?? randomUUID()
  let interrupt
  let controlSequence=config.run?.saved?1000:1
  const interruptSession = () => {
    interrupt = Promise.withResolvers()
    interrupt.id = 'playhouse-'+(++controlSequence)
    send({ type:'control_request',request_id:interrupt.id,request:{ subtype:'interrupt' } })
    return interrupt.promise
  }
  try {
    send({ type: 'control_request', request_id: init, request: { subtype: 'initialize' } })
    const packets=lines[Symbol.asyncIterator]()
    const background=require('./claude-background.cjs').monitor(turn,config,flush)
    while (true) {
      const {value:line,done,expired}=await background.next(packets)
      if (expired) { flush('final_answer'); return 'completed' }
      if (done) break
      const packet = JSON.parse(line)
      if(packet.type==='system'&&turn.items) {
        background.system(packet)
        const events=require('./compaction.cjs')
        if(packet.status==='compacting') {
          flush('commentary')
          events.begin(turn)
        } else if(packet.subtype==='compact_boundary') {
          flush('commentary')
          events.finish(turn,packet.compact_metadata)
        } else if(packet.compact_result==='failed') events.finish(turn,{},'failed')
      }
      if(packet.type==='rate_limit_event'||packet.type==='result') require('./limits.cjs').claude(turn,packet)
      if (interrupt && packet.type === 'control_response' && packet.response.request_id === interrupt.id) {
        if (packet.response.subtype === 'error') {
          interrupt.reject(Error(packet.response.error))
          interrupt = null
          continue
        }
        turn.interrupted = true
        interrupt.resolve()
        return 'interrupted'
      }
      if (packet.type === 'stream_event' && packet.event?.type === 'message_start') {
        if (!packet.parent_tool_use_id) background.request()
        currentCall = packet.event.message.id
        usage = packet.event.message.usage
      }
      if (packet.type === 'stream_event' && packet.event?.type === 'message_delta' && currentCall) {
        const call = turn.calls?.get(currentCall)
        if (call) call.usage = require('./tokens.cjs').buckets({ ...usage,...packet.event.usage },'claude')
      }
      if (packet.type === 'user' && Array.isArray(packet.message?.content)) {
        for (const result of packet.message.content) {
          if (packet.isSynthetic && !packet.parent_tool_use_id && result.type === 'text' && result.text) {
            const resize=/^\[Image: original (\d+x\d+), displayed at (\d+x\d+)\./.exec(result.text)
            const read=resize && imageReads.get(resize[1]+' '+resize[2])?.shift()
            if(read) {
              read.resultNote=result.text
              turn.activityChanged(read)
            } else {
              flush('final_answer')
              const message='Claude Code automatic notice:\n'+result.text
              turn.items.push({id:packet.uuid??randomUUID(),role:'user',text:message,provider:'claude',
                automaticSender:'Automatic message from Claude Code',createdAt:turn.timestamp()})
              turn.event('steered_message',{message})
            }
          }
          if (result.type !== 'tool_result') continue
          const item = turn.items?.find(it=>it.id === result.tool_use_id && !it.role)
          if (!item || (background.pending(item.id) && !result.is_error)) continue
          const dims=packet.tool_use_result?.file?.dimensions
          if(dims && item.kind==='Read') {
            const key=dims.originalWidth+'x'+dims.originalHeight+' '+dims.displayWidth+'x'+dims.displayHeight
            if(!imageReads.has(key)) imageReads.set(key,[])
            imageReads.get(key).push(item)
          }
          item.durationMs = Math.max(1,Date.now()-item.started)
          item.status = result.is_error ? 'failed' : 'completed'
          if (/^mcp/i.test(item.kind)) { turn.activityChanged?.(item); continue }
          if (turn.privateFailure) continue
          item.output = typeof result.content === 'string' ? result.content : JSON.stringify(result.content)
          item.detail = item.output
          turn.activityChanged?.(item)
        }
      }
      if (packet.type === 'assistant') require('./tokens.cjs').call(turn,packet.message.id,packet.parent_tool_use_id,packet.message.usage)
      if (packet.type === 'result' && packet.usage) turn.usage = require('./tokens.cjs').buckets(packet.usage,'claude')
      if (packet.type === 'rate_limit_event') config.rateEvent?.(packet.rate_limit_info)
      if (config.usage && packet.type === 'control_response' && packet.response.request_id === 'usage') return packet.response.response
      if (packet.type === 'control_response' && packet.response.request_id === init) {
        if (packet.response.subtype !== 'success') throw Error('Claude initialization failed.')
        if (config.usage) {
          send({ type: 'control_request', request_id: 'usage', request: { subtype: 'get_usage', skip_behaviors: true } })
          continue
        }
        if (config.mcpSession) {
          return await config.mcpSession(async(subtype,fields={})=>{
            const request_id=randomUUID()
            send({type:'control_request',request_id,request:{subtype,...fields}})
            while (true) {
              const response=await packets.next()
              if (response.done) break
              const message=JSON.parse(response.value)
              if (message.type!=='control_response'||message.response.request_id!==request_id) continue
              if (message.response.subtype!=='success') throw Error(message.response.error||'Claude control request failed.')
              return message.response.response
            }
            throw Error('Claude disconnected.')
          },packet.response.response?.capabilities)
        }
        if (config.metadata) return packet.response.response
        turn.interrupt=interruptSession
        turn.session(sessionID)
        const content = contentFor(args)
        turn.steer = input => { background.steer(); send({ type: 'user', uuid: randomUUID(), session_id: sessionID, parent_tool_use_id: null,
          message: { role: 'user', content: contentFor(input) } }) }
        turn.submitted=true
        send({ type: 'user', uuid: turn.id, session_id: sessionID, parent_tool_use_id: null, message: { role: 'user', content } })
      } else if (packet.type === 'stream_event' && !planPresented && packet.event?.delta?.type === 'text_delta' && !packet.parent_tool_use_id) {
        if (pending.length && !reporting) flush('commentary')
        streamed += packet.event.delta.text
        turn.delta(packet.event.delta.text)
      } else if (packet.type === 'assistant' && !packet.parent_tool_use_id && !planPresented) {
        for (const block of packet.message.content) {
          if (block.type === 'text') {
            if (!streamed || !block.text.startsWith(streamed)) turn.delta(block.text)
            else if (block.text.length > streamed.length) turn.delta(block.text.slice(streamed.length))
            streamed = ''
            textCalls.add(packet.message.id)
            if(pending.length && !reporting) flush('commentary')
            pending.push(block.text)
            reporting = false
          }
          if (block.type === 'tool_use') {
            // The control request presents these as questions or a plan.
            if (block.name === 'AskUserQuestion' || (block.name === 'ExitPlanMode' && turn.mode === 'plan')) continue
            const command = block.input?.command ?? ''
            reporting = block.name === 'Bash' && command.startsWith("'" + env.PLAYHOUSE_CLI_EXECUTABLE.replaceAll("'", "'\\''") + "' ") &&
              /( task (outcome|progress|todo)| chat page close-turn) /.test(command)
            if (!reporting) flush('commentary')
            background.launch(block)
            turn.activity({ ...block, type: block.name, status:'inProgress' })
            const call = turn.calls?.get(packet.message.id)
            if (call) call.target = turn.items.at(-1)
          }
        }
      } else if (packet.type === 'control_request') {
        const request = packet.request
        let response = { behavior: 'deny', message: 'User approval is required.' }
        if (config.sideChat) {
          const allowed = ['Read','Glob','Grep','Bash'].includes(request.tool_name) &&
            !require('../cli/side-chat.cjs').hook(JSON.stringify({tool_name: request.tool_name, tool_input: request.input}), env.PLAYHOUSE_CLI_EXECUTABLE)
          if (allowed) response = { behavior: 'allow', updatedInput: request.input }
        } else if (request.tool_name === 'ExitPlanMode' && turn.mode === 'plan') {
          // The user starts implementation in a separate turn. Keep this one read-only.
          const plan = typeof request.input?.plan === 'string' ? request.input.plan.trim() : ''
          if (plan && !planPresented) {
            flush('commentary')
            turn.assistant(plan, 'final_answer')
            planPresented = true
          }
          response.message = 'Playhouse will wait for the user to start implementation. End this turn without further output.'
        } else if (request.tool_name==='AskUserQuestion' && turn.items?.[0]?.internal) {
          turn.privateFailure=true
          response.message='This is a private Playhouse status nudge. Report completed, waiting-response or blocked, or keep working in this turn.'
        } else if (request.tool_name === 'AskUserQuestion') {
          const requestID = packet.request_id
          flush('commentary')
          child.question?.(requestID)
          turn.ask({ ...request.input, requestID }).then(values => {
            child.question?.(null)
            const answers = Object.fromEntries(request.input.questions.map((q,index) =>
              [q.question, values[q.id ?? 'question-' + (index + 1)].join(', ')]))
            const response = { behavior: 'allow', updatedInput: { ...request.input, answers } }
            send({ type: 'control_response', response: { subtype: 'success', request_id: requestID, response } })
          }).catch(stop)
          continue
        } else if (config.run?.taskID && turn.chat === false && !turn.items[0]?.internal &&
                   turn.mode === 'default' && request.subtype === 'can_use_tool' &&
                   request.tool_name && request.tool_name !== 'ExitPlanMode' && request.input) {
          // In ordinary task turns Claude Code applies its native tool rules before asking Playhouse.
          response = { behavior: 'allow', updatedInput: request.input }
        }
        send({ type: 'control_response', response: { subtype: 'success', request_id: packet.request_id, response } })
      } else if (packet.type === 'result') {
        if (turn.interrupted && packet.is_error) return 'interrupted'
        if (packet.is_error) throw Error(packet.result || 'Claude turn failed.')
        if (packet.result && !pending.length && !turn.items.some(item => item.role === 'assistant')) pending.push(packet.result)
        if (background.wait()) continue
        flush('final_answer')
        if(config.suggest&&!turn.items[0]?.internal) turn.prediction=await require('./suggestions.cjs').nativeClaude(packets,sessionID)
        return 'completed'
      }
    }
    if(child.exitCode) {
      config.log?.('claude.process.exited',{exitStatus:child.exitCode,activeThreadID:sessionID})
      turn.providerFailure='Claude Code exited with status '+child.exitCode+'.'
      throw Error(turn.providerFailure)
    }
    throw failure ?? Error('Claude disconnected.')
  } finally {
    interrupt?.reject(Error('Claude disconnected.'))
    await require('./process.cjs').finish(child)
  }
}
module.exports = { claude }
