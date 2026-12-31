const { execFile } = require('node:child_process')
const { promisify } = require('node:util')
const { realpath, stat } = require('node:fs/promises')
const { join, isAbsolute } = require('node:path')
const { invalid, fail } = require('./errors.cjs')
const execute = promisify(execFile)

async function git(cwd, args, optional = false) {
  try {
    const { stdout } = await execute('git', ['-C', cwd, ...args], {
      timeout: 60000, maxBuffer: 32 * 1024 * 1024, env: { ...process.env, GIT_TERMINAL_PROMPT: '0' }
    })
    return stdout.trimEnd()
  } catch (error) {
    if (optional && Number.isInteger(error.code)) return null
    fail('operation_failed', error.stderr?.trim() || error.message)
  }
}

async function directory(path) {
  if (typeof path !== 'string' || !isAbsolute(path)) invalid('Use an absolute folder path.')
  const resolved = await realpath(path).catch(() => null)
  if (!resolved || !(await stat(resolved)).isDirectory()) invalid('Folder does not exist: ' + path)
  return resolved
}

async function pending(spec, previous = [], resolveDefaults = false, runtime, refresh=false) {
  let repo = await directory(spec.repositoryPath)
  let branch = spec.branch?.trim() || 'auto'
  const automatic = /^auto(?: [2-9]| [1-9]\d+)?$/.test(branch)
  const known = await stat(join(repo, '.git')).catch(() => null)
  if (!known) {
    repo = await git(repo, ['rev-parse', '--show-toplevel'], true)
    if (!repo) invalid('Not a Git repository: ' + spec.repositoryPath)
  }
  const taken = new Set(previous.filter(item => item.repositoryPath === repo).map(item => item.branch))
  if (automatic) {
    for (let i = 2; taken.has(branch); i++) branch = 'auto ' + i
  }
  if (taken.has(branch)) invalid("Each worktree of a repository needs its own branch; '" + branch + "' is given twice for " + repo + '.')
  const row = { repositoryPath: repo, branch, worktreePath: repo, branchFrom: '', createdByPlayhouse: false, isPending: true }
  if (known && automatic && !resolveDefaults && !spec.branchFrom?.trim() && !spec.mergeTarget?.trim()) return row
  const heads=await git(repo,['for-each-ref','--format=%(refname:short)','refs/heads'])
  const [head, current, remotes] = await Promise.all([
    git(repo, ['symbolic-ref', '--quiet', 'refs/remotes/origin/HEAD'], true),
    git(repo, ['branch', '--show-current']), git(repo, ['remote'])
  ])
  const locals = new Set(heads.split('\n').filter(Boolean))
  const remote = head?.replace(/^refs\/remotes\/origin\//, '')
  const target = spec.mergeTarget?.trim() || [remote, 'main', 'master', current].find(name => locals.has(name))
  if (!target || !locals.has(target)) invalid("Merge target '" + (target ?? current) + "' must name an existing local branch.")
  if (!automatic) {
    if (branch.startsWith('-') || await git(repo, ['check-ref-format', '--branch', branch], true) === null) {
      invalid("'" + branch + "' isn't a valid Git branch name.")
    }
    if (branch === target) invalid("A task branch can't also be its merge target: " + branch + '.')
  }
  const requested = spec.branchFrom?.trim()
  let base = requested || (locals.has('master') ? 'master' : remote || current)
  if (base.startsWith('-')) invalid("Branch-from names can't begin with a hyphen.")
  const isCommit = async ref => !!await git(repo, ['rev-parse', '--verify', '--quiet', '--end-of-options', ref + '^{commit}'], true)
  if (!requested || !await isCommit(base)) {
    const names = remotes.split('\n').filter(Boolean).sort((a, b) => Number(b === 'origin') - Number(a === 'origin'))
    for (const name of names) {
      if (await isCommit(name + '/' + base)) { base = name + '/' + base; break }
    }
  }
  if (runtime && remotes.split('\n').includes('origin') &&
      (base.startsWith('origin/') && refresh || !await isCommit(base))) {
    const name=base.replace(/^origin\//,'')
    if (await git(repo,['check-ref-format','refs/heads/'+name],true)!==null) {
      await require('./pull-requests.cjs').checkRemote(runtime,repo)
      const tracking='refs/remotes/origin/'+name
      try {
        await git(repo,['fetch','--no-tags','origin','+refs/heads/'+name+':'+tracking])
        base='origin/'+name
      } catch(error) {
        if (await isCommit(tracking)) base='origin/'+name
        else if (!/couldn't find remote ref/i.test(error.message))
          fail('operation_failed',"Playhouse couldn't fetch '"+name+"' from origin.")
      }
    }
  }
  if (!await isCommit(base)) invalid("Branch-from '" + base + "' doesn't exist in " + repo + ' or on its remotes.')
  return { ...row, branchFrom: base, mergeTarget: target }
}

module.exports = { directory, pending, git }

async function suggest(parent) {
  const { readdir } = require('node:fs/promises')
  const paths = []
  const queue = [await directory(parent)]
  while (queue.length) {
    await Promise.all(queue.splice(-16).map(async folder => {
      const children = await readdir(folder, { withFileTypes: true }).catch(() => [])
      if (children.some(child => child.name === '.git')) paths.push(folder)
      else for (const child of children) if (child.isDirectory()) queue.push(join(folder, child.name))
    }))
  }
  return paths.sort(new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' }).compare)
}

module.exports.suggest = suggest
