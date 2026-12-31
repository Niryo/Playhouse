const { randomUUID } = require('node:crypto')
const { open, realpath, constants } = require('node:fs/promises')
const path = require('node:path')
const { taskRow } = require('./tasks.cjs')

async function importSession(runtime, file) {
  const resolved = await realpath(file)
  if (runtime.profile.test && !resolved.startsWith(await realpath(runtime.profile.request.dataDirectory) + path.sep)) {
    throw Error('Session outside test profile.')
  }
  const handle = await open(file, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK)
  let provider, identifier, cwd
  const items = []
  try {
    if (!(await handle.stat()).isFile()) throw Error('Expected a session file.')
    for await (const line of handle.readLines()) {
      if (!line.trim()) continue
      const record = JSON.parse(line)
      if (record.type === 'session_meta' || record.sessionId) {
        const meta = record.type === 'session_meta' ? record.payload : record
        const id = record.sessionId ?? meta.id
        if (identifier && identifier !== id) throw Error('Multiple sessions in file.')
        identifier = id
        provider = record.sessionId ? 'claude' : 'codex'
        cwd ??= meta.cwd
      }
      const message = record.type === 'response_item' ? record.payload : record.message
      if (!['user','assistant'].includes(message?.role)) continue
      const text = Array.isArray(message.content)
        ? message.content.map(block => block?.text).filter(Boolean).join('\n') : message.content
      if (typeof text === 'string' && text.trim()) items.push({ id: randomUUID(), role: message.role, text })
    }
  } finally {
    await handle.close()
  }
  if (typeof identifier !== 'string' || !/^[a-zA-Z0-9_-]+$/.test(identifier) || !path.isAbsolute(cwd ?? '')) {
    throw Error('Invalid session metadata.')
  }
  const title = 'Imported: ' + identifier
  const row = taskRow({ title, provider }, [], [cwd], runtime.settings.get())
  row.statusRawValue = 'Waiting Response'
  row[provider === 'claude' ? 'claudeSessionID' : 'codexThreadID'] = identifier
  try {
    if (items.length) runtime.transcript.append(row.id, { id: randomUUID(), provider, items })
    runtime.store.write(tx => tx.insert('board_tasks', row))
  } catch (error) {
    runtime.transcript.remove(row.id)
    throw error
  }
  return title
}

module.exports = { importSession }
