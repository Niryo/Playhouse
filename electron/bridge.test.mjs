import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:net'
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { bridge, executableVersion } from './out/wire/src/main/bridge.js'

function frame(kind, value) {
  const body = Buffer.from(JSON.stringify({ kind, value }))
  const prefix = Buffer.alloc(4)
  prefix.writeUInt32BE(body.length)
  return Buffer.concat([prefix, body])
}

async function fixture(t, reply) {
  const root = mkdtempSync('/tmp/ph-wire-')
  const socket = join(root, 'test.sock')
  const server = createServer(client => {
    let pending = Buffer.alloc(0)
    client.on('data', chunk => {
      pending = Buffer.concat([pending, chunk])
      if (pending.length < 4 || pending.length < pending.readUInt32BE() + 4) return
      const request = JSON.parse(pending.subarray(4))
      assert.equal(request.version, 1)
      assert.equal(request.command, 'task.list')
      assert.equal(request.dataDirectory, root)
      const bytes = reply({ version: 1, id: request.id, ok: true, result: { tasks: [] } })
      client.write(bytes.subarray(0, 2))
      setTimeout(() => client.end(bytes.subarray(2)), 5)
    })
  })
  await new Promise(resolve => server.listen(socket, resolve))
  t.after(() => {
    server.close()
    rmSync(root, { recursive: true, force: true })
  })
  return bridge(root, { socket, request: { dataDirectory: root }, env: {} })
}

test('read fragmented header and coalesced event and response', async t => {
  const client = await fixture(t, value => Buffer.concat([
    frame('event', { version: 1, requestID: value.id, type: 'changed' }),
    frame('response', value)
  ]))
  assert.deepEqual(await client.tasks(), [])
})

for (const [name, reply, error] of [
  ['version', value => frame('response', { ...value, version: 2 }), /version/],
  ['correlation', value => frame('response', { ...value, id: 'other' }), /Invalid bridge/],
  ['size', () => Buffer.from([255, 255, 255, 255]), /Oversized/],
  ['malformed snapshot', value => frame('response', { ...value, result: { tasks: [{}] } }), /Invalid task/],
  ['daemon error', value => frame('response', { ...value, ok: false, error: { message: 'denied' } }), /denied/]
]) {
  test('reject ' + name, async t => {
    const client = await fixture(t, reply)
    await assert.rejects(client.tasks(), error)
  })
}

const taskID = '9E7C5B2A-1D3F-4A6B-8C9D-0E1F2A3B4C5D'

test('composer operations map to the daemon commands the native window runs', async () => {
  const { conversationRequest, turnRequest } = await import('./out/wire/src/main/bridge.js')
  const [steer, steerArgs] = conversationRequest({ op: 'steer', taskID, message: 'Go', images: [] })
  assert.equal(steer, 'conversation.steer')
  assert.equal(steerArgs.queueIfMissed, false)
  assert.equal(typeof steerArgs.sentAt, 'number')
  assert.deepEqual(conversationRequest({ op: 'queue.missed-steer', taskID, message: 'Go', images: [] }).slice(0, 2),
    ['conversation.queue.missed_steer', { taskID, message: 'Go', images: [] }])
  assert.deepEqual(conversationRequest({ op: 'draft.save', taskID, prompt: '', images: [], revision: 12.5 }).slice(0, 2),
    ['task.draft.save', { taskID, prompt: '', images: [], draftRevision: '12.5' }])
  assert.deepEqual(conversationRequest({ op: 'draft.title', taskID }).slice(0, 2), ['task.draft.title', { taskID }])
  assert.deepEqual(conversationRequest({ op: 'context-mode.set', taskID, mode: 'optimized' }).slice(0, 2),
    ['conversation.context-mode.set', { taskID, mode: 'optimized' }])
  assert.deepEqual(conversationRequest({ op: 'provider.set', taskID, provider: 'codex' }).slice(0, 2),
    ['conversation.provider.set', { taskID, provider: 'codex', remembersDefault: true }])
  // A goal that runs a turn waits for it with no timeout.
  assert.equal(conversationRequest({ op: 'goal', taskID, action: 'set', objective: 'Ship' })[2], 0)
  const [send, sendArgs] = turnRequest({ op: 'send', taskID, message: 'Hi', images: [], mode: 'plan', submission: { text: 'Hi', draftRevision: 3 } })
  assert.equal(send, 'conversation.send')
  assert.equal(sendArgs.mode, 'plan')
  assert.equal(sendArgs.reportTurnStarting, true)
  assert.deepEqual(sendArgs.composerSubmission, { text: 'Hi', draftRevision: 3 })
  const [answer, answerArgs] = turnRequest({ op: 'answer-user-input', taskID, requestID: 'req-1', answers: { color: ['blue'] } })
  assert.equal(answer, 'conversation.answer_user_input')
  assert.deepEqual(answerArgs.answers, { color: ['blue'] })
})

for (const [name, operation] of [
  ['an unknown effort', { op: 'effort.set', taskID, effort: 'max' }],
  ['an unknown provider', { op: 'provider.set', taskID, provider: 'gemini' }],
  ['an unknown context mode', { op: 'context-mode.set', taskID, mode: 'half' }],
  ['a model ID with spaces', { op: 'model.set', taskID, modelID: 'a b' }],
  ['more than eight images', { op: 'queue', taskID, message: 'x', images: Array(9).fill('data:image/png;base64,AA==') }],
  ['a non-image data URL', { op: 'steer', taskID, message: 'x', images: ['data:text/plain;base64,AA=='] }],
  ['a bad task ID', { op: 'queue.list', taskID: 'nope' }]
]) {
  test('composer operations reject ' + name, async () => {
    const { conversationRequest } = await import('./out/wire/src/main/bridge.js')
    assert.throws(() => conversationRequest(operation))
  })
}

test('composer results are narrowed for the renderer', async () => {
  const { conversationResult } = await import('./out/wire/src/main/bridge.js')
  assert.deepEqual(conversationResult('stop', { interrupted: false, confirmationID: 'c-1' }), { interrupted: false, confirmationID: 'c-1' })
  assert.deepEqual(conversationResult('steer', { accepted: true }), { accepted: true, queued: false })
  assert.equal(conversationResult('context-mode.get', { mode: 'optimized' }), 'optimized')
  assert.deepEqual(conversationResult('providers.list', [{ provider: 'claude', productName: 'Claude Code', isInstalled: true }, { provider: 'x' }]),
    [{ provider: 'claude', productName: 'Claude Code', isInstalled: true }])
  assert.deepEqual(conversationResult('provider.capabilities', [{ provider: 'claude', isAvailable: true, skills: ['a', 'b'], mcpServers: [{}], supportsGoals: true }]),
    [{ provider: 'claude', isAvailable: true, supportsGoals: true, skills: 2, mcpServers: 1 }])
  assert.equal(conversationResult('suggestion', null), null)
  assert.equal(conversationResult('goal', null), null)
})

test('a provider executable is identified by its path, modification time and size (checkModelCatalog)', () => {
  const root = mkdtempSync('/tmp/ph-wire-')
  try {
    const claude = join(root, 'claude')
    writeFileSync(claude, '#!/bin/sh\nexit 0\n')
    chmodSync(claude, 0o755)
    const first = executableVersion('claude', { __claudeExecutable: claude }, '')
    assert.ok(first?.endsWith(':17'), `The version names the executable's size: ${first}`)
    writeFileSync(claude, '#!/bin/sh\necho upgraded\nexit 0\n')
    assert.notEqual(executableVersion('claude', { __claudeExecutable: claude }, ''), first, 'A replaced executable reads as a new version.')
    assert.equal(executableVersion('codex', { __codexExecutable: 'none' }, root), undefined, 'The not-installed override finds nothing.')
    assert.ok(executableVersion('claude', {}, root)?.includes('/claude:'), 'Without an override the executable is found on PATH.')
    chmodSync(claude, 0o644)
    assert.equal(executableVersion('claude', { __claudeExecutable: claude }, ''), undefined, 'A file that is not executable is not installed.')
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

const monitorID = '4F1C2D3E-5A6B-4C7D-8E9F-0A1B2C3D4E5F'

test('monitor operations map to the daemon monitor commands the native sidebar runs', async () => {
  const { monitorRequest } = await import('./out/wire/src/main/monitors.js')
  assert.deepEqual(monitorRequest({ op: 'list' }), ['monitor.list', {}])
  assert.deepEqual(monitorRequest({ op: 'run-now', monitorID }), ['monitor.run-now', { monitorID }])
  assert.deepEqual(monitorRequest({ op: 'mark-read', monitorID, through: 7 }), ['monitor.mark-read', { monitorID, through: 7 }])
  assert.deepEqual(monitorRequest({ op: 'edit', monitorID, configuration: { name: 'A' } }),
    ['monitor.edit', { monitorID, configuration: { name: 'A' } }])
  assert.deepEqual(monitorRequest({ op: 'models', provider: 'claude', workingDirectory: '/tmp' }),
    ['monitor.models', { provider: 'claude', workingDirectory: '/tmp' }])
})

for (const [name, operation] of [
  ['an unknown operation', { op: 'notify', monitorID }],
  ['a bad monitor ID', { op: 'remove', monitorID: '../x' }],
  ['a configuration that is not an object', { op: 'create', configuration: [] }],
  ['an oversized configuration', { op: 'create', configuration: { name: 'x'.repeat(200_001) } }],
  ['a fractional notification ID', { op: 'mark-read', monitorID, through: 1.5 }],
  ['an unknown provider', { op: 'models', provider: 'gemini', workingDirectory: '/tmp' }]
]) {
  test('monitor operations reject ' + name, async () => {
    const { monitorRequest } = await import('./out/wire/src/main/monitors.js')
    assert.throws(() => monitorRequest(operation))
  })
}

test('monitor results are narrowed for the renderer', async () => {
  const { monitorResult } = await import('./out/wire/src/main/monitors.js')
  const [record] = monitorResult('list', [{ id: monitorID.toLowerCase(), configuration: { name: 'A' }, lastRun: 0, unreadCount: 2, running: true, error: '' }])
  assert.equal(record.id, monitorID)
  assert.equal(record.lastRun, '2001-01-01T00:00:00.000Z')
  assert.equal(record.unreadCount, 2)
  assert.equal(record.error, undefined)
  assert.deepEqual(monitorResult('history', [{ id: 3, message: 'Hi', createdAt: '2026-12-26T10:00:00Z' }]),
    [{ id: 3, message: 'Hi', createdAt: '2026-12-26T10:00:00.000Z' }])
  assert.deepEqual(monitorResult('models', [{ id: 'm', name: 'M', supportedEfforts: ['high', 3] }, { id: 1 }]),
    [{ id: 'm', name: 'M', supportedEfforts: ['high'] }])
  assert.throws(() => monitorResult('list', {}))
  assert.equal(monitorResult('remove', {}), null)
})

test('the monitor editor offers every app event the daemon names (PlayhouseEventName.names)', async () => {
  const { readFileSync } = await import('node:fs')
  const swift = readFileSync(new URL('../Playhouse/Core/Events/PlayhouseEventName.swift', import.meta.url), 'utf8')
  const constants = Object.fromEntries([...swift.matchAll(/static let (\w+) = "([^"]+)"/g)].map(match => [match[1], match[2]]))
  const order = swift.match(/static let names = \[([^\]]+)\]/)[1].split(',').map(name => constants[name.trim()])
  const renderer = readFileSync(new URL('./src/renderer/shell/monitors/model.ts', import.meta.url), 'utf8')
  const offered = [...renderer.match(/export const appEvents = \[([^\]]+)\]/)[1].matchAll(/'([^']+)'/g)].map(match => match[1])
  assert.deepEqual(offered, order)
})
