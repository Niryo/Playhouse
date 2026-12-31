const { test } = require('node:test')
const assert = require('node:assert/strict')
const { mkdtempSync, realpathSync, rmSync, existsSync } = require('node:fs')
const { join } = require('node:path')
const { Worker } = require('node:worker_threads')
const { once } = require('node:events')
const { execFileSync } = require('node:child_process')
const { DatabaseSync } = require('node:sqlite')

test('a reset after relaunch immediately reads the default system prompt', t => {
  const root = realpathSync(mkdtempSync('/tmp/playhouse-settings-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const launch = operation => JSON.parse(execFileSync(process.execPath, ['-e', `
    const { Settings } = require('./out/runtime/core/settings.cjs')
    const settings = new Settings({ request: { dataDirectory: process.argv[1], defaultsSuite: process.argv[1] + '/prefs' } }, () => {})
    const prompt = settings.dispatch(process.argv[2], {prompt:'green',text:'Custom instructions'})
    console.log(JSON.stringify(prompt))
  `, root, operation], {cwd: __dirname, encoding:'utf8'}))
  const saved = launch('settings.set-prompt')
  assert.equal(saved.text, 'Custom instructions')
  const reset = launch('settings.reset-prompt')
  assert.equal(reset.text, saved.defaultText)
  assert.equal(reset.custom, false)
})

test('CLI and worker share an isolated SQLite profile across app restarts', async t => {
  const root = realpathSync(mkdtempSync('/tmp/playhouse-worker-'))
  const socket = join(root, 'core.sock')
  const request = { dataDirectory: join(root, 'data'), defaultsSuite: join(root, 'preferences') }
  const env = { ...process.env, PLAYHOUSE_BRIDGE_SOCKET_PATH: socket, PLAYHOUSE_DATA_DIRECTORY: request.dataDirectory,
    PLAYHOUSE_ELECTRON_ID: 'com.playhouse.app.e2e.worker' }
  const cli = (...argv) => {
    const response = JSON.parse(execFileSync(process.execPath, [join(__dirname, 'src/main/cli/index.cjs'), ...argv], { env, encoding: 'utf8' }))
    assert.equal(response.ok, true)
    return response.result
  }
  let worker
  async function start() {
    worker = new Worker(join(__dirname, 'out/runtime/core/worker.cjs'), { workerData: { request, socket, test: true } })
    assert.deepEqual(await once(worker, 'message'), ['ready'])
  }
  async function close() {
    const exit = once(worker, 'exit')
    worker.postMessage('close')
    assert.deepEqual(await exit, [0])
    assert.equal(existsSync(socket), false)
    worker = undefined
  }
  t.after(async () => {
    if (worker) await worker.terminate()
    rmSync(root, { recursive: true, force: true })
  })
  await start()
  assert.equal(cli('status').processID, process.pid)
  cli('settings', 'set-default-provider', 'claude')
  cli('settings', 'set-parent', root)
  const { id } = cli('task', 'create', '--title', 'Check persistence', '--prompt', 'First draft')
  cli('task', 'todo', 'add', id, '--title', 'First', '--title', 'Second')
  cli('task', 'todo', 'complete', id, '1')
  cli('task', 'todo', 'unset', id, '#1')
  cli('schedule', 'set', id, '--once', new Date(Date.now() + 86400000).toISOString(), '--prompt', 'Tomorrow')
  await close()
  const db = new DatabaseSync(join(request.dataDirectory, 'Playhouse-v3.sqlite'), { readOnly: true })
  try {
    assert.equal(db.prepare('PRAGMA user_version').get().user_version, 14)
    assert.equal(db.prepare('SELECT savedPrompt FROM board_tasks WHERE id=?').get(id).savedPrompt, 'Tomorrow')
  } finally { db.close() }
  await start()
  assert.equal(cli('settings', 'get').defaultParentFolder, root)
  const task = cli('task', 'get', id)
  assert.equal(task.conversationProvider, 'claude')
  assert.deepEqual(task.todos.map(todo => todo.id), [2, 1])
  assert.equal(cli('schedule', 'list').tasks[0].id, id)
  cli('task', 'draft', id, '--text', 'Revised', '--write-revision', '123')
  cli('task', 'draft', id, '--text', 'Stale', '--if-draft-revision', '122')
  assert.equal(cli('task', 'list', '--active').tasks[0].savedPrompt, 'Revised')
  await close()
})

test('board feed batches committed changes, handles removals and recovers stale readers', t => {
  const { Store } = require('./out/runtime/core/store.cjs')
  const { boardFeed } = require('./out/runtime/core/board-feed.cjs')
  const root = mkdtempSync('/tmp/playhouse-board-')
  const store = new Store(root)
  t.after(() => { store.close(); rmSync(root, { recursive: true, force: true }) })
  const add = (id, createdAt) => store.write(tx => tx.insert('board_tasks', {
    id, createdAt, title: id, statusRawValue: 'Backlog'
  }))
  add('a', 1)
  add('b', 2)
  const first = boardFeed(store)
  assert.deepEqual(first.tasks.map(row => row.id), ['b', 'a'])
  for (const title of ['one', 'two']) store.write(tx => tx.update('board_tasks', 'a', { title }))
  const update = boardFeed(store, first.revision)
  assert.deepEqual(update.tasks.map(row => row.title), ['two'])
  assert.equal(update.order, undefined)
  assert.deepEqual(boardFeed(store, update.revision).tasks, [])
  add('c', 2.1)
  store.write(tx => tx.remove('board_tasks', 'a'))
  const changed = boardFeed(store, update.revision)
  assert.deepEqual(changed.order, ['c', 'b'])
  assert.deepEqual(changed.removed, ['a'])
  assert.equal(boardFeed(store, first.revision).tasks.length, 2)
  const other = new DatabaseSync(store.path)
  other.exec("UPDATE board_tasks SET title='external' WHERE id='b'")
  other.close()
  assert.equal(boardFeed(store, changed.revision).tasks[1].title, 'external')
})
