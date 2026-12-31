const { randomUUID } = require('node:crypto')
const { readFile, readdir, writeFile, unlink, stat } = require('node:fs/promises')
const { join } = require('node:path')
const { locked, allocate } = require('./allocation.cjs')
const { decode } = require('./store.cjs')
const { cleanup } = require('./worktrees.cjs')

const folder = runtime => join(runtime.profile.request.dataDirectory, 'conversation-turn-locks')

async function resume(runtime, file) {
  const { taskID, trees } = JSON.parse(await readFile(file, 'utf8'))
  if (!/^[A-F0-9-]{36}$/.test(taskID)) throw Error('Invalid cleanup task.')
  await locked(runtime, 'conversation-turn', [taskID], () => allocate(runtime, trees, async () => {
    const attached = new Set()
    for (const row of runtime.store.db.prepare("SELECT repositoryWorktreesData FROM board_tasks WHERE statusRawValue!='Done'").all()) {
      for (const item of decode(row.repositoryWorktreesData)) attached.add(item.worktreePath)
    }
    for (const tree of trees) {
      if (attached.has(tree.worktreePath)) continue
      const info = await stat(tree.worktreePath).catch(error => {
        if (error.code !== 'ENOENT') throw error
      })
      if (!info) runtime.log('workspace.repository.deferred_removal_worktree_missing', { taskID })
      else try {
        await cleanup(runtime,[tree])
      } catch(error) {
        if(!error.message.includes('uncommitted changes')) throw error
        runtime.log('workspace.repository.deferred_removal_kept_dirty',{taskID,worktreePath:tree.worktreePath})
      }
    }
    await unlink(file)
  }))
}

function schedule(runtime, file) {
  resume(runtime, file).catch(error => runtime.log('workspace.repository.cleanup_failed', { reason: error.message }))
}

async function defer(runtime, taskID, trees) {
  const file = join(folder(runtime), taskID + '.' + randomUUID() + '.repository-removal.json')
  await writeFile(file, JSON.stringify({ taskID, trees }), { flag: 'wx', mode: 0o600 })
  runtime.log('workspace.repository.deferred_removal_scheduled', { taskID, processID: process.pid })
  schedule(runtime, file)
}

async function recover(runtime) {
  const directory = folder(runtime)
  for (const name of await readdir(directory).catch(() => [])) {
    if (name.endsWith('.repository-removal.json')) schedule(runtime, join(directory, name))
  }
}
module.exports = { defer, recover }
