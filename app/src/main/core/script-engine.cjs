const { parentPort, workerData } = require('node:worker_threads')
const { newQuickJSWASMModuleFromVariant } = require('quickjs-emscripten-core')
const variant = require('@jitl/quickjs-singlefile-cjs-release-sync').default
const fs = require('node:fs')
const { join } = require('node:path')

const atoms = 'Stack Text Markdown Icon Image Label Button Link Spinner Spacer PillPicker Card Disclosure Panel Meter Scroll Divider ChoiceBar Toggle TextField Segmented Menu PressArea Overlay Editor Popover StepSlider Modal Page SidePanel ResizeHandle DatePicker'.split(' ')
const { directory } = workerData
const modules = ['react', 'scheduler', 'react-reconciler'].map(name =>
  '__playhouseDefine(' + JSON.stringify(name) + ',function(module,exports,require){\n' +
  fs.readFileSync(join(directory, 'vendor', name + '.js'), 'utf8') + '\n})')
const prelude = fs.readFileSync(join(directory, 'prelude.js'), 'utf8')
const engine = newQuickJSWASMModuleFromVariant(variant)
const bootstrap = `
  var queue = []
  var __native = {}
  for (let method of ['commit','log','setTimer','clearTimer','hostCall','commandResult']) {
    __native[method] = (...args) => queue.push([method, JSON.stringify(args)])
  }
  function takeMessages() { return JSON.stringify(queue.splice(0)) }
`

const pendingActions = []
const queueAction = action => pendingActions.push(action)

async function execute({ source, props, events = [], advance = 0, mocks = {}, service, command }) {
  const vm = (await engine).newContext()
  let deadline = Date.now() + 4000
  vm.runtime.setMemoryLimit(64 * 1024 * 1024)
  vm.runtime.setInterruptHandler(() => Date.now() > deadline)
  const root = { id: 0, children: [] }
  const nodes = new Map([[0, root]])
  const containerAtoms = atoms.filter(atom=>'Stack Panel Card Scroll Disclosure Overlay Popover Modal Page SidePanel'.split(' ').includes(atom))
  const result = { atoms, containerAtoms, commits: [], errors: [], logs: [], hostCalls: [] }
  let step = 'render', clock = 0
  const timers = new Map()
  const live = workerData.live
  let timer, wallStart
  let count = 0
  function evaluate(code) {
    const value = vm.unwrapResult(vm.evalCode(code))
    try { return vm.dump(value) } finally { if (value.alive) value.dispose() }
  }
  function commit(batch) {
    const touched = new Set()
    for (const { op, id, type, text, events, props, parent, child, before } of batch) {
      const node = nodes.get(id)
      if (id !== undefined && !Number.isSafeInteger(id)) throw Error('Invalid commit: expected integer id.')
      if (op === 'clear') { root.children = []; continue }
      if (op === 'create' || op === 'createText') {
        nodes.set(id, { id, type: type ?? '#text', text, events, props, children: [], updates: 0 })
      } else if (op === 'update' || op === 'text') {
        if (op === 'update') Object.assign(node, { events, props })
        else node.text = text
        node.updates++
      } else {
        const container = nodes.get(parent)
        if (!container || !nodes.has(child)) throw Error('Invalid child node.')
        container.children = container.children.filter(item => item.id !== child)
        if (op === 'append') container.children.push(nodes.get(child))
        if (op === 'insert') container.children.splice(container.children.indexOf(nodes.get(before)), 0, nodes.get(child))
      }
      touched.add(id ?? child)
    }
    if (step === 'advance' && result.commits.at(-1)?.step === step) {
      const prior = result.commits.at(-1)
      prior.ops.push(...batch.map(item => item.op))
      prior.touchedNodes = [...new Set([...prior.touchedNodes, ...touched])]
      return
    }
    result.commits.push({ step, ops: batch.map(item => item.op), touchedNodes: [...touched] })
  }
  function flush() {
    for (;;) {
      if (Date.now() > deadline) throw Error('Plugin timed out.')
      vm.unwrapResult(vm.runtime.executePendingJobs())
      const messages = JSON.parse(evaluate('takeMessages()'))
      if (!messages.length) break
      for (const [method, json] of messages) {
        const [a, b, c, d] = JSON.parse(json)
        if (method === 'commit') commit(a)
        if (method === 'log') {
          if (a === 'error') result.errors.push(b)
          result.logs.push({ level: a, message: b })
        }
        if (method === 'setTimer') timers.set(a, clock + b)
        if (method === 'clearTimer') timers.delete(a)
        if (method === 'commandResult' && command) result.command = {ok:b,value:c}
        if (method === 'commandResult' && service) result.service = c
        if (method === 'hostCall') {
          const call = { kind: b, name: c, arguments: d }
          if (live && b === 'ui') {
            parentPort.postMessage({ type: 'plugin_surface_host_call', payload: { callID: a, ...call } })
            continue
          }
          let response = { ok: true, result: mocks[c] ?? null }
          if (workerData.port && !Object.hasOwn(mocks, c)) {
            const wake = new Int32Array(new SharedArrayBuffer(4))
            workerData.port.postMessage({ call, wake })
            const before = Date.now()
            if (Atomics.wait(wake, 0, 0, 605000) === 'timed-out') throw Error('Plugin host timed out.')
            deadline += Date.now() - before
            response = require('node:worker_threads').receiveMessageOnPort(workerData.port).message
          }
          if (b === 'ui' && response.ok && props.chat && ['showChat','hideChat','toggleChat'].includes(c)) {
            const visible = c === 'showChat' || (c === 'toggleChat' && !props.chat.visible)
            props.chat = visible ? {visible, taskID:d?.taskID} : {visible}
            evaluate('__playhouseSetProps(' + JSON.stringify(props) + ')')
          }
          result.hostCalls.push({ ...call, ...response })
          evaluate('__playhouseAnswerHostCall(...' + JSON.stringify([a, response.ok, response.ok ? response.result : response.error]) + ')')
        }
      }
    }
  }
  function tick(end) {
    for (;;) {
      const next = [...timers.entries()].sort((a, b) => a[1] - b[1])[0]
      if (!next || next[1] > end) break
      clock = next[1]
      timers.delete(next[0])
      evaluate('__playhouseFireTimer(' + JSON.stringify(next[0]) + ')')
      flush()
    }
    clock = end
  }
  function connected(node, key) {
    if (node.props?.testID === key) return node
    for (const child of node.children) {
      const match = connected(child, key)
      if (match) return match
    }
  }
  function publish() {
    for (const child of root.children) require('./atom-validation.cjs').validate(child)
    result.tree = root.children[0] ?? null
    if (!live) return
    const last = result.commits.at(-1)
    parentPort.postMessage({ type: 'plugin_surface_tree', payload: { tree: { ...root, type: 'Root' }, errors: result.errors,
      commit: last ? { ...last, number: ++count } : null } })
    const attached = new Set()
    function retain(node) {
      attached.add(node.id)
      for (const child of node.children) retain(child)
    }
    retain(root)
    for (const id of nodes.keys()) if (!attached.has(id)) nodes.delete(id)
    result.commits = []
    result.hostCalls = []
    result.logs = []
    clearTimeout(timer)
    if (timers.size) {
      const due = Math.min(...timers.values())
      wallStart ??= performance.now() - clock
      timer = setTimeout(() => action({ op: 'timer', due }), Math.max(1, wallStart + due - performance.now()))
    }
  }

  function action({ op, nodeID, event, value, overrides, callID, ok, error, result: answer, name, payload, due }) {
    deadline = Date.now() + 4000
    const call = (method, ...args) => evaluate(method + '(...' + JSON.stringify(args) + ')')
    try {
      if (wallStart != null) tick(Math.max(clock, Math.floor(performance.now() - wallStart), due ?? 0))
      if (op === 'dispatch') call('__playhouseDispatch', nodeID, event, ...(value === undefined ? [] : [value]))
      if (op === 'answer') call('__playhouseAnswerHostCall', callID, ok, ok ? answer : error)
      if (op === 'emit') call('__playhouseEmit', name, payload)
      if (op === 'update') call('__playhouseSetProps', Object.assign(props, overrides))
      flush()
      publish()
    } catch (error) { parentPort.postMessage({ type: 'plugin_surface_tree', payload: { tree: null, commit: null, errors: [error.message] } }) }
  }
  try {
    if (service || command || props.plugin?.presentation==='headless') evaluate('globalThis.__playhouseService = true')
    for (const code of [bootstrap, prelude, ...modules]) evaluate(code)
    evaluate('var __playhouseProps = JSON.parse(' + JSON.stringify(JSON.stringify(props ?? {})) + '); __playhouseBoot(' + JSON.stringify(atoms) + ')')
    evaluate(source + '\n;void 0')
    if (props.plugin?.presentation==='headless') result.names=evaluate('__playhouseCommandNames()')
    if (command) evaluate('__playhouseRunCommand(...'+JSON.stringify([1,command.name,command.phase,command.request])+')')
    if (service) evaluate('__playhouseRunService(...' + JSON.stringify([1, service.name, service.payload]) + ')')
    flush()
    tick(0)
    for (const event of events) {
      const [key, handler, ...rest] = event.split(':')
      step = key + ':' + handler
      if (/^\+\d+$/.test(event)) { tick(clock + Number(event)*1000); continue }
      if(key.startsWith('@')) {
        let payload
        try { payload=handler?JSON.parse(event.slice(key.length+1)):{} } catch {}
        if(!payload||typeof payload!=='object'||Array.isArray(payload)) return {invalid:'Event payload must be an object.'}
        step=key
        const listeners = evaluate('__playhouseEmit('+JSON.stringify(key.slice(1))+','+JSON.stringify(payload)+')')
        ;(result.emitted ??= []).push({name:key.slice(1),listeners})
        flush()
        continue
      }
      const item = connected(root, key)
      if (!item) return { invalid: 'No node with testID ' + key }
      let value = rest.join(':')
      try { value = JSON.parse(value) } catch {}
      const passed = [item.id, handler, ...(rest.length ? [value] : [])]
      if (!evaluate('__playhouseDispatch(...' + JSON.stringify(passed) + ')')) return { invalid: 'No handler for ' + event }
      flush()
      tick(clock)
    }
    step = 'advance'
    tick(advance * 1000)
    publish()
    if (live) {
      parentPort.off('message',queueAction)
      parentPort.on('message',action)
      for (const queued of pendingActions.splice(0)) action(queued)
    }
  } catch (error) {
    result.errors.push(String(error.message || error).replace(/circular reference|cyclic reference/i, 'circular reference'))
  } finally { if (!live) vm.dispose() }
  return result
}

parentPort.once('message', async input => {
  // Initialization awaits the WASM module. A launch event or props refresh
  // can arrive before the reconciler has installed the surface handler.
  if (workerData.live) parentPort.on('message',queueAction)
  try {
    const result = await execute(input)
    if (!workerData.live || result.errors.length) {
      parentPort.off('message',queueAction)
      parentPort.postMessage(result)
    }
  }
  catch (error) { parentPort.postMessage({ errors: [error.message] }) }
})
