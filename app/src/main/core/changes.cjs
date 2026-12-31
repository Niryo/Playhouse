const { git } = require('./repositories.cjs')
const { record, requireTask } = require('./tasks.cjs')
const { fail, invalid } = require('./errors.cjs')
const { promisify } = require('node:util')
const execute = promisify(require('node:child_process').execFile)
const { open, constants, realpath, readlink, lstat } = require('node:fs/promises')
const { join, dirname, sep } = require('node:path')
const { createHash } = require('node:crypto')

async function baseline(repo, tree) {
  // Before the first turn the picker exposes the selected checkout, not the future branch.
  const target = tree?.isPending ? undefined : tree?.mergeTarget
  if (!target) return 'HEAD'
  const [local, remote] = await Promise.all(['refs/heads/', 'refs/remotes/origin/'].map(prefix =>
    git(repo, ['merge-base','HEAD',prefix + target], true)))
  if (!local || !remote || local === remote) return local || remote || 'HEAD'
  return await git(repo, ['merge-base',local,remote]) === local ? remote : local
}

async function working(repo, name) {
  const file = join(repo, name)
  try {
    if (!(await realpath(dirname(file)) + sep).startsWith(repo + sep)) invalid('Invalid change path.')
    const stat = await lstat(file)
    if (stat.isSymbolicLink()) return Buffer.from(await readlink(file))
    if (!stat.isFile()) return null
    const handle = await open(file, constants.O_NOFOLLOW | constants.O_RDONLY | constants.O_NONBLOCK)
    try { return await handle.readFile() } finally { await handle.close() }
  } catch (error) {
    if (error.code === 'ENOENT') return null
    throw error
  }
}

async function blob(repo, ref) {
  if (!ref) return null
  const { stdout } = await execute('git', ['-C',repo,'cat-file','blob',ref], { encoding:'buffer', maxBuffer:32*1024*1024 })
  return stdout
}

const statuses = { A:'added', M:'modified', D:'deleted', '?':'untracked', T:'modified', U:'conflicted' }
const digest = bytes => bytes == null ? null : createHash('sha256').update(bytes).digest('hex')

async function scan(db, id, repo, tree) {
  const result = { viewed:[], unviewed:[], mergingRepositories:[] }
  if (await git(repo,['rev-parse','--show-toplevel'],true) !== repo) return result
  if (await git(repo,['rev-parse','--verify','MERGE_HEAD'],true)) {
    result.mergingRepositories.push(repo)
    return result
  }
  const base = await baseline(repo, tree)
  // Polling the Changes panel must not take the index lock from a concurrent git add.
  const [diff, status] = await Promise.all([
    git(repo,['--no-optional-locks','diff','--no-renames','--name-status','-z',base,'--'],true),
    git(repo,['--no-optional-locks','status','--porcelain','-z','--no-renames','-uall'])
  ])
  const paths = new Map()
  const dirty = new Map()
  for (const line of status.split('\0').filter(Boolean)) dirty.set(line.slice(3),line.slice(0,2))
  const parts = (diff || '').split('\0')
  for (let i=0; i+1<parts.length; i+=2) paths.set(parts[i+1],parts[i])
  for (const [name,code] of dirty) {
    if (code === '??' && !paths.has(name)) paths.set(name,'?')
    else if (!diff && !paths.has(name)) paths.set(name,code.trim()[0])
  }
  const saved = db.prepare('SELECT path,code,hash FROM reviewed_files WHERE task=? AND repo=?').all(id,repo)
  function entry(path, code, group, hasViewedSnapshot) {
    result[group].push({ repository:repo, path, group, status:statuses[code] || 'modified',
      statusCode:code === '?' ? '??' : code+' ', isUncommitted:dirty.has(path), hasViewedSnapshot })
  }
  for (const snapshot of saved) {
    const name = snapshot.path
    paths.delete(name)
    if (snapshot.code) entry(name,snapshot.code,'viewed',true)
    const current = digest(await working(repo,name))
    if (current !== snapshot.hash) entry(name,!current ? 'D' : snapshot.hash ? 'M' : 'A','unviewed',true)
  }
  for (const [name, code] of paths) entry(name,code,'unviewed',false)
  for (const group of [result.viewed, result.unviewed])
    group.sort((a,b) => a.path.localeCompare(b.path))
  return result
}

async function inventory(runtime, task) {
  const all = { viewed:[], unviewed:[], mergingRepositories:[] }
  if (task.status === 'Done') return all
  for (const repo of task.workspaceRoots) {
    const tree = task.repositoryWorktrees.find(item => item.worktreePath === repo)
    const rows = await scan(runtime.store.db,task.id,repo,tree)
    for (const key of Object.keys(all)) all[key].push(...rows[key])
  }
  runtime.log('workspace.files.inventory.succeeded',{taskID:task.id,unviewedCount:all.unviewed.length})
  return all
}

async function mark(db,id,{repository:repo,path}) {
  const key = [id,repo,path]
  const removed = await working(repo,path) === null
  if (!removed || await git(repo,['--literal-pathspecs','ls-files','--error-unmatch','--',path],true)) {
    await git(repo,['--literal-pathspecs','add','-A','--',path])
  }
  const ref = await git(repo,['rev-parse','--verify','--quiet',':'+path],true)
  const content = await blob(repo,ref)
  const base = db.prepare('SELECT base FROM reviewed_files WHERE task=? AND repo=? AND path=?').get(...key)
  const original = base ? base.base : await git(repo,['rev-parse','--verify','HEAD:'+path],true)
  const code = ref === original ? '' : !ref ? 'D' : !original ? 'A' : 'M'
  db.prepare('INSERT OR REPLACE INTO reviewed_files(task,repo,path,code,hash,base,content) VALUES(?,?,?,?,?,?,?)')
    .run(...key,code,digest(content),original,content)
}

async function changes(runtime, command, args) {
  const {db} = runtime.store
  const task = record(requireTask(runtime.store,args.taskID))
  const {id} = task
  db.exec('CREATE TABLE IF NOT EXISTS reviewed_files(task TEXT REFERENCES board_tasks(id) ON DELETE CASCADE,repo TEXT,path TEXT,code TEXT,hash TEXT,base TEXT,content BLOB,PRIMARY KEY(task,repo,path))')
  runtime.inventories ??= new Map()
  const pending = runtime.inventories
  if (!pending.has(id)) pending.set(id,inventory(runtime,task).finally(()=>pending.delete(id)))
  const rows = await pending.get(id)
  if (command === 'task.changes.list') return rows
  if (command === 'task.changes.mark-all-viewed') {
    for (const entry of rows.unviewed) await mark(db,id,entry)
    return {markedCount:rows.unviewed.length}
  }
  const {repository:repo,path} = args
  const group = command === 'task.changes.diff' ? args.group : command.endsWith('mark-unviewed') ? 'viewed' : 'unviewed'
  if (!['viewed','unviewed'].includes(group)) invalid('Invalid change group.')
  const entry = rows[group].find(row=>row.repository===repo && row.path===path)
  if (!entry) {
    runtime.log('workspace.file.read.failed',{taskID:id,path,group})
    fail('not_found','The change is no longer available.')
  }
  if (command === 'task.changes.mark-viewed') {
    await mark(db,id,entry)
    return {viewed:true}
  }
  if (command === 'task.changes.mark-unviewed') {
    db.prepare('DELETE FROM reviewed_files WHERE task=? AND repo=? AND path=?').run(id,repo,path)
    return {viewed:false}
  }
  const saved = db.prepare('SELECT content FROM reviewed_files WHERE task=? AND repo=? AND path=?').get(id,repo,path)
  const base = await baseline(repo,task.repositoryWorktrees.find(tree=>tree.worktreePath===repo))
  const original = saved && group === 'unviewed' ? saved.content :
    await blob(repo,await git(repo,['rev-parse','--verify',base+':'+path],true))
  const modified = group === 'viewed' ? saved.content : await working(repo,path)
  const isText = [original,modified].every(data =>
    !data || (!data.includes(0) && require('node:buffer').isUtf8(data)))
  const text = data => isText && data ? Buffer.from(data).toString() : ''
  runtime.log('workspace.file.read.succeeded',{taskID:id,path,group})
  return {repository:repo,path,group,original:text(original),modified:text(modified),isText,
    message:isText ? undefined : "This binary or non-UTF-8 file can't be shown as a text diff."}
}
module.exports = { changes }
