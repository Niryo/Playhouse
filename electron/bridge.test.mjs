import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:net'
import { mkdtempSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { bridge } from './out/wire/src/main/bridge.js'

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
