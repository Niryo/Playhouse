const { execFile } = require('node:child_process')
const { promisify } = require('node:util')
const { existsSync, realpathSync } = require('node:fs')
const { join } = require('node:path')
const { git } = require('./repositories.cjs')
const { requireTask, record } = require('./tasks.cjs')
const { blob } = require('./store.cjs')
const { invalid, fail } = require('./errors.cjs')
const execute = promisify(execFile)

async function gh(runtime, environment, cwd, args, raw = false) {
  const env = { ...process.env, ...environment, GH_PROMPT_DISABLED: '1' }
  const command = runtime.profile.test ? join(env.PATH.split(':')[0], 'gh') : 'gh'
  if (runtime.profile.test) {
    const base = realpathSync(runtime.profile.request.dataDirectory) + '/'
    const state = env.PLAYHOUSE_E2E_GH_STATE_PATH || join(require('node:path').dirname(command),'state')
    if (![command,...(env.PLAYHOUSE_E2E_GH_STATE_PATH?[state]:[])].every(file => existsSync(file) && realpathSync(file).startsWith(base))) {
      fail('operation_failed','No GitHub fixture available.')
    }
  }
  const { stdout } = await execute(command, args, { cwd, env, timeout: 45000, maxBuffer: 16777216 }).catch(error => {
    fail('operation_failed',"GitHub CLI couldn't complete the request. " + (error.stderr?.trim() || 'Check gh auth login.'))
  })
  return raw ? stdout.trim() : JSON.parse(stdout)
}

function latestChecks(info) {
  const checks=new Map()
  for (const check of info.statusCheckRollup ?? []) {
    const key = [check.workflowName, check.name ?? check.context].join('/')
    const previous = checks.get(key)
    const date = item => item.startedAt ?? item.createdAt ?? item.completedAt
    if (!previous || !date(previous) || date(check) >= date(previous)) checks.set(key, check)
  }
  return checks
}
function health(info) {
  if (info.mergedAt || info.state === 'MERGED') return 'merged'
  if (info.state === 'CLOSED') return 'closed'
  if (info.mergeable === 'CONFLICTING') return 'red'
  const checks = latestChecks(info)
  let waiting = false
  for (const check of checks.values()) {
    const result = check.conclusion || check.state
    if (!result || result === 'PENDING' || result === 'EXPECTED') waiting = true
    else if (!['SUCCESS', 'SKIPPED', 'NEUTRAL'].includes(result)) return 'red'
  }
  return waiting ? 'pending' : 'green'
}

const detail = 'number,url,state,headRefName,baseRefName'
function saveLinks(runtime,task) {
  const patch = { repositoryWorktreesData:blob(task.repositoryWorktrees), pastRepositoryWorktreesData:blob(task.pastRepositoryWorktrees),
    linkedPullRequestsData:blob(task.linkedPullRequests) }
  runtime.store.write(tx => tx.update('board_tasks',task.id,patch))
  return record(requireTask(runtime.store,task.id))
}
function attach(task,tree,info) {
  if (tree.pullRequestNumber && tree.pullRequestURL !== info.url) task.pastRepositoryWorktrees.push({ ...tree })
  if(tree.branch!==info.headRefName&&tree.createdByPlayhouse) tree.allocatedBranch??=tree.branch
  Object.assign(tree,{ branch:info.headRefName, pullRequestNumber:info.number, pullRequestURL:info.url,
    isPullRequestClosed:info.state === 'CLOSED', isPullRequestMerged:info.state === 'MERGED' })
  task.linkedPullRequests = task.linkedPullRequests.filter(link => link.url !== info.url)
}
async function detect(runtime,task,environment) {
  for (const tree of task.repositoryWorktrees) {
    if (tree.isPending || !existsSync(tree.worktreePath)) continue
    const branch = await git(tree.worktreePath,['branch','--show-current'],true)
    if (!branch || branch === tree.mergeTarget || branch === tree.branch && tree.pullRequestNumber && !tree.isPullRequestClosed) continue
    const data = await gh(runtime,environment,tree.worktreePath,['pr','list','--head',branch,'--state','all','--json',detail]).catch(() => [])
    const found = data.find(row => row.headRefName === branch)
    if (found) attach(task,tree,found)
  }
}
function signature(task) {
  return JSON.stringify([task.repositoryWorktrees, task.pastRepositoryWorktrees, task.linkedPullRequests])
}
async function status(runtime, task, environment, verify = false) {
  const original = signature(task)
  const archived = task.status === 'Done'
  if (!archived && !verify) await detect(runtime,task,environment)
  const links = task.repositoryWorktrees.filter(tree => tree.pullRequestNumber).map(tree => ({ tree }))
    .concat(task.linkedPullRequests.map(tree => ({ tree,linkOnly:true })))
  if (!verify) links.push(...task.pastRepositoryWorktrees.filter(tree => tree.pullRequestNumber).map(tree => ({ tree,past:true })))
  const fields = verify ? 'mergedAt,url,baseRefName' : 'mergedAt,mergeable,headRefOid,statusCheckRollup,state,url,baseRefName'
  const merged = []
  const results = await Promise.all(links.map(async ({tree,linkOnly,past}) => {
    const { repositoryPath = tree.repository, worktreePath = '', pullRequestNumber:number = tree.number, pullRequestURL:url = tree.url, branch = tree.headRefName } = tree
    const item = { problem:tree.autopilotProblem,repositoryPath, worktreePath, number, url, linkOnly, branch, past, targetBranch:tree.mergeTarget }
    if (archived && !linkOnly || past) return { ...item, merged:!!tree.isPullRequestMerged, closed:!!tree.isPullRequestClosed,
      health:tree.isPullRequestMerged ? 'merged' : tree.isPullRequestClosed ? 'closed' : 'unknown' }
    const cwd = linkOnly ? runtime.profile.request.dataDirectory : repositoryPath
    const read = folder => gh(runtime, environment, folder, ['pr', 'view', linkOnly ? url : String(number), '--json', fields])
    let localHeadOid = worktreePath && existsSync(worktreePath) && await git(worktreePath, ['rev-parse', 'HEAD'], true)
    let info
    if (localHeadOid) {
      try { info = await read(worktreePath) } catch (error) { if (existsSync(worktreePath)) throw error }
      if (!existsSync(worktreePath)) {
        localHeadOid = undefined
        info = await read(cwd)
      }
    } else info = await read(cwd)
    item.targetBranch = info.baseRefName ?? item.targetBranch
    const state = health(info)
    if (!tree.isPullRequestMerged && state === 'merged') merged.push(item)
    if (!verify || state === 'merged') tree.isPullRequestMerged = state === 'merged'
    if (!verify) tree.isPullRequestClosed = state === 'closed'
    const failingChecks = [...new Set([...latestChecks(info).values()].filter(check =>
      ['FAILURE','ERROR','CANCELLED','TIMED_OUT'].includes(check.conclusion || check.state)).map(check => check.name ?? check.context))]
    return { ...item, health:state, merged:state === 'merged', closed:state === 'closed', failingChecks,
      checks:!info.statusCheckRollup?.length ? 'none' : failingChecks.length ? 'failure' : state === 'pending' ? 'pending' : 'success',
      hasConflicts:info.mergeable === 'CONFLICTING', headRefOid:info.headRefOid, localHeadOid:localHeadOid || undefined }
  }))
  if (signature(task) !== original && signature(record(requireTask(runtime.store,task.id))) === original) {
    saveLinks(runtime,task)
    for (const item of merged) {
      const payload = { ...item,taskID:task.id }
      runtime.monitors.publish('task.pullRequestMerged',payload)
      runtime.plugins.broadcast('task.pullRequestMerged',payload).catch(() => runtime.log('plugin.service.failed',{}))
    }
  }
  return results
}

async function link(runtime, args, environment) {
  const task = record(requireTask(runtime.store, args.taskID))
  if (task.status === 'Done') fail('invalid_transition','Cannot edit a completed task.')
  const match = /^https:\/\/github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)\/?$/.exec(args.url)
  if (!match) invalid('Use a GitHub pull request URL.')
  if (!args.repositoryPath && !args.worktreePath) {
    const info = await gh(runtime,environment,runtime.profile.request.dataDirectory,
      ['pr','view',args.url,'--json',detail+',isCrossRepository'])
    for (const tree of task.repositoryWorktrees) {
      if (tree.branch === info.headRefName && !info.isCrossRepository &&
          await repository(tree.repositoryPath) === match[1].toLowerCase()) {
        attach(task,tree,info)
        return saveLinks(runtime,task)
      }
    }
    if (!task.linkedPullRequests.some(link => link.url === info.url) && !task.repositoryWorktrees.some(tree => tree.pullRequestURL === info.url)) {
      task.linkedPullRequests.push({ url:info.url,number:info.number,repository:match[1],headRefName:info.headRefName,
        isCrossRepository:!!info.isCrossRepository,isPullRequestMerged:info.state === 'MERGED',isPullRequestClosed:info.state === 'CLOSED' })
    }
    return saveLinks(runtime,task)
  }
  const trees = task.repositoryWorktrees.filter(tree => args.worktreePath ? tree.worktreePath === args.worktreePath : tree.repositoryPath === args.repositoryPath)
  if (trees.length !== 1) invalid('The repository has ' + trees.length + ' worktrees on this task. Select --worktree from ' + trees.map(t => t.worktreePath).join(', '))
  const tree = trees[0]
  const branch = await git(tree.worktreePath,['branch','--show-current'])
  if (!branch || branch === tree.mergeTarget) invalid("Worktree is on branch '" + branch + "', which can't be a task branch.")
  const info = await gh(runtime, environment, tree.worktreePath, ['pr', 'view', args.url, '--json', detail])
  if (info.headRefName !== branch) invalid("The pull request is for branch '" + info.headRefName + "' but the worktree is on branch '" + branch + "'.")
  attach(task,tree,info)
  return saveLinks(runtime,task)
}

function unlink(runtime,args) {
  const task = record(requireTask(runtime.store,args.taskID))
  const index = task.linkedPullRequests.findIndex(item => item.url === args.url)
  if (task.repositoryWorktrees.some(tree => tree.pullRequestURL === args.url)) invalid('This pull request belongs to a worktree.')
  if (index < 0) fail('not_found','No matching pull request link.')
  task.linkedPullRequests.splice(index,1)
  return saveLinks(runtime,task)
}
module.exports = { status, link, unlink }

async function syncTree(runtime, task, tree, environment, options) {
  const cwd = tree.worktreePath
  const run = (...args) => git(cwd, args)
  const branch = await run('branch','--show-current')
  if (!branch || branch !== tree.branch) fail('operation_failed', cwd + " is on branch '" + branch + "', not its pull request branch '" + tree.branch + "'.")
  if (!tree.isPullRequestMerged) {
    const remote = await git(cwd,['remote','get-url','origin'],true)
    if (!remote) return 'no-remote'
    await checkRemote(runtime,cwd)
  }
  if (await run('status','--porcelain','--untracked-files=all') || await git(cwd,['rev-parse','-q','--verify','MERGE_HEAD'],true)) {
    if (await run('ls-files','-u')) fail('operation_failed','Resolve merge conflicts before syncing.')
    await run('add','-A')
    await run('commit','-m',task.title)
  }
  if (tree.isPullRequestMerged) return 'merged'
  if (!runtime.profile.test || environment?.PLAYHOUSE_E2E_GH_STATE_PATH) {
    const info = await gh(runtime,environment,cwd,['pr','view',String(tree.pullRequestNumber),'--json','mergedAt,url,baseRefName'])
    if (info.mergedAt) return 'merged'
  }
  const ref = 'refs/heads/' + branch
  let available
  try { available = await run('ls-remote','--heads','origin',ref) }
  catch (error) { fail('operation_failed','Cannot read origin. ' + error.message) }
  if (!available) return 'no-remote-branch'
  await run('fetch','--no-tags','origin',ref)
  const target = await run('rev-parse','FETCH_HEAD')
  const head = await run('rev-parse','HEAD')
  if (head === target) return 'up-to-date'
  const behind = await git(cwd,['merge-base','--is-ancestor',target,head],true) === null
  if (behind) {
    try { await run('merge','--no-edit',target) }
    catch (error) {
      if(!await run('ls-files','-u')) fail('operation_failed',"Git couldn't merge the remote task branch. "+error.message)
      await repair(runtime,task,cwd,environment,options)
      if(await run('ls-files','-u')||await run('rev-parse','HEAD')!==head||await run('branch','--show-current')!==branch||
        await run('rev-parse','MERGE_HEAD')!==target||await run('diff','--name-only'))
        fail('operation_failed',"Playhouse couldn't resolve every merge conflict.")
      await run('commit','--no-edit')
      await checkRemote(runtime,cwd)
    }
    if (await run('rev-parse','HEAD') === target) return 'updated'
  }
  await run('push','origin','HEAD:' + ref)
  return behind ? 'merged-and-pushed' : 'pushed'
}

async function sync(runtime, task, environment,options={}) {
  const records = []
  for (const tree of task.repositoryWorktrees) {
    if (tree.pullRequestSkippedHead && existsSync(tree.worktreePath) &&
        (tree.pullRequestSkippedHead !== await git(tree.worktreePath,['rev-parse','HEAD']) || await git(tree.worktreePath,['status','--porcelain']))) {
      delete tree.pullRequestSkippedHead
      saveLinks(runtime,task)
    }
    if (!tree.pullRequestNumber || tree.isPending || (tree.isPullRequestMerged && !options.manualReview)) continue
    const action = await syncTree(runtime,task,tree,environment,options)
    records.push({ ...tree, action })
  }
  return records
}

async function refresh(runtime, args, environment) {
  const task = record(requireTask(runtime.store,args.taskID))
  if (runtime.turns.has(task.id)) return { records:[], skipped:'turn-active',status:task.status }
  runtime.turns.set(task.id,{ closing:true })
  const { transition } = require('./lifecycle.cjs')
  try {
    const records = await sync(runtime,task,environment,args)
    if (task.status === 'Blocked' && task.statusMessage?.startsWith(syncError)) transition(runtime.store, task.id,'Review')
    return { records, status:requireTask(runtime.store,task.id).statusRawValue }
  } catch (error) {
    transition(runtime.store,task.id,'Blocked',syncError + ' ' + error.message)
    throw error
  } finally { runtime.turns.delete(task.id) }
}
const syncError = "Playhouse couldn't sync this task's changes with its pull request."
Object.assign(module.exports,{ sync,refresh,syncError })

async function checkRemote(runtime,cwd) {
  if (!runtime.profile.test) return
  const urls = await Promise.all([[],['--push']].map(flags => git(cwd,['remote','get-url',...flags,'--all','origin'])))
  const { resolve } = require('node:path')
  const root = realpathSync(runtime.profile.request.dataDirectory) + '/'
  for (const url of urls.flatMap(output => output.split('\n'))) {
    const path = resolve(cwd,url)
    if (!url.startsWith('/') || !path.startsWith(root) || existsSync(path) && !realpathSync(path).startsWith(root)) {
      fail('operation_failed','Test sync requires an isolated origin.')
    }
  }
}
module.exports.checkRemote = checkRemote

async function create(runtime,args,env) {
  runtime.prProbes?.delete(args.taskID)
  const task = record(requireTask(runtime.store,args.taskID))
  if (runtime.turns.has(task.id)) fail('invalid_transition','A turn is still running.')
  runtime.turns.set(task.id,{ closing:true })
  try {
    for (const tree of task.repositoryWorktrees) {
      if (tree.isPending || tree.pullRequestNumber) continue
      const cwd = existsSync(tree.worktreePath) ? tree.worktreePath : tree.repositoryPath
      const remote = await git(cwd,['remote','get-url','origin'],true)
      if (!remote) fail('operation_failed',"Playhouse couldn't publish the task branch. There is no Git remote configured for publishing. Configure origin and run gh auth login.")
      await checkRemote(runtime,cwd)
      const branch = tree.branch
      if (cwd === tree.worktreePath) {
        if (await git(cwd,['branch','--show-current']) !== branch) fail('operation_failed','Worktree branch changed.')
        if (await git(cwd,['status','--porcelain'])) {
          await git(cwd,['add','-A'])
          await git(cwd,['commit','-m',task.title])
        }
      }
      const base = tree.mergeTarget
      const ref = 'refs/heads/' + branch
      const head = await git(cwd,['rev-parse',ref])
      const target = await git(cwd,['rev-parse','--verify','refs/remotes/origin/'+base],true) || base
      if (!await git(cwd,['diff','--name-only',target+'...'+head,'--'])) {
        tree.pullRequestSkippedHead = head
        saveLinks(runtime,task)
        continue
      }
      delete tree.pullRequestSkippedHead
      await git(cwd,['push','--set-upstream','origin',ref+':'+ref])
      const current = await gh(runtime,env,cwd,['pr','list','--head',branch,'--state','open','--json',detail])
      let info = current[0]
      if (!info) {
        const url = await gh(runtime,env,cwd,['pr','create','--base',base,'--head',branch,'--title',args.title || task.title,
          '--body',args.body ?? await description(runtime,task,args,env)],true)
        const match = /^https:\/\/github\.com\/[^/]+\/[^/]+\/pull\/(\d+)$/.exec(url)
        if (!match) fail('operation_failed','GitHub did not return a pull request URL.')
        info = { url,number:Number(match[1]),headRefName:branch,state:'OPEN' }
      }
      attach(task,tree,info)
      saveLinks(runtime,task)
    }
    if (!args.ifNeeded && !task.repositoryWorktrees.some(tree => tree.pullRequestNumber)) {
      fail('invalid_transition','No repository in this task has changes to open a pull request for.')
    }
    return record(requireTask(runtime.store,task.id))
  } finally { runtime.turns.delete(task.id) }
}
module.exports.create = create

async function repository(cwd) {
  const url = await git(cwd,['config','--get','remote.origin.url'],true)
  return url?.match(/github\.com[:/]([\w.-]+\/[\w.-]+?)(?:\.git)?$/i)?.[1].toLowerCase()
}
module.exports.repository = repository

async function conflicts(runtime,task,environment) {
  const repositories = []
  for (const tree of task.repositoryWorktrees) {
    if (tree.isPending || !existsSync(tree.worktreePath) || !tree.mergeTarget) continue
    const args = ['merge-tree','--write-tree','HEAD',tree.mergeTarget]
    try { await execute('git',['-C',tree.worktreePath,...args],{ timeout:30000 }) }
    catch (error) {
      if (error.code === 1) repositories.push(tree.repositoryPath)
      else fail('operation_failed',error.stderr || 'Cannot check merge conflicts.')
    }
  }
  if (task.linkedPullRequests.length) {
    const rows = await status(runtime,task,environment)
    for (const row of rows) if (row.linkOnly && row.hasConflicts) repositories.push(row.repositoryPath+'#'+row.number)
  }
  return { repositories }
}
async function closeOpen(runtime,task,environment) {
  for (const tree of [...task.repositoryWorktrees,...task.linkedPullRequests]) {
    const url = tree.pullRequestURL ?? tree.url
    if (!url || tree.isPullRequestMerged || tree.isPullRequestClosed) continue
    const cwd = tree.repositoryPath ?? runtime.profile.request.dataDirectory
    const { state } = await gh(runtime,environment,cwd,['pr','view',url,'--json','state,baseRefName'])
    if (state === 'MERGED') tree.isPullRequestMerged = true
    else {
      if (state !== 'CLOSED') {
        try { await gh(runtime,environment,cwd,['pr','close',url],true) }
        catch (error) { fail('operation_failed',error.message || 'Could not close pull request.') }
      }
      tree.isPullRequestClosed = true
    }
    saveLinks(runtime,task)
  }
}
Object.assign(module.exports,{ conflicts,closeOpen })

async function description(runtime,task,args,env) {
  const provider = task.conversationProvider
  const run = { claude:require('./claude.cjs').claude, codex:require('./codex.cjs').codex }[provider]
  if (!runtime.transcript.hasHistory(task.id)) return task.title
  const config = require('./turns.cjs').configuration(runtime.profile, task,args,env)
  const history = runtime.transcript.history(task.id,{ deferImages:true })
  const transcript = history.messages.filter(row => !row.internal && row.phase !== 'commentary')
    .map(row => row.role + ': ' + row.text).join('\n').slice(-24000)
  const message = runtime.settings.prompt('pr-description').text + '\n\nTask: ' + task.title + '\n\nConversation:\n' + transcript
  const instructions = 'Return only the public pull request description. Omit private information and secrets. Do not run tools.'
  let body
  const turn = { model:require('./selection.cjs').selectedModel(runtime.settings,provider),mode:'default',effort:'low',
    items:[], session(id) { this.threadID = id }, assistant(value) { body = value }, activity() {}, delta() {} }
  if (!run) fail('operation_failed','Supply a pull request description with --body.')
  await run(turn,{ ...config, instructions, session:undefined,args:{ message } })
  if (!body?.trim()) fail('operation_failed','No pull request description was returned.')
  return body.trim()
}

async function resolveConflicts(runtime,args) {
  if (!['keep','resolve-only','resolve-and-push'].includes(args.action)) invalid('Unknown conflict action.')
  const task = record(requireTask(runtime.store,args.taskID))
  if (args.action === 'keep') return task
  for (const tree of task.repositoryWorktrees) {
    const cwd = tree.worktreePath
    if (tree.isPending || !await git(cwd,['rev-parse','-q','--verify','MERGE_HEAD'],true)) continue
    if (await git(cwd,['branch','--show-current']) !== tree.branch) fail('operation_failed','Worktree branch changed.')
    if (await git(cwd,['ls-files','-u'])) fail('operation_failed','Stage the conflict resolutions first.')
    await git(cwd,['commit','--no-edit'])
    if (args.action === 'resolve-and-push') {
      await checkRemote(runtime,cwd)
      await git(cwd,['push','--set-upstream','origin','HEAD:refs/heads/'+tree.branch])
    }
  }
  return task
}
module.exports.resolveConflicts = resolveConflicts

async function autopilot(runtime,args,environment) {
  const running=runtime.following??=new Set()
  const id=requireTask(runtime.store,args.taskID).id
  if(running.has(id)) return {taskID:id,action:'inactive',reason:'Autopilot is already handling this task.'}
  running.add(id)
  try { return await follow(runtime,args,environment) } finally { running.delete(id) }
}
async function follow(runtime,args,environment) {
  runtime.prProbes?.delete(args.taskID)
  const task = record(requireTask(runtime.store,args.taskID))
  const taskID = task.id
  const confirmed = () => !args.confirmWith || (args.confirmWith === 'pull-request-mode' &&
    require('./pr-mode.cjs').stored(runtime,taskID) === (args.merge ? 'merge' : 'autopilot'))
  const result = { taskID, taskStatus:task.status, action:'inactive', states:[] }
  if(!confirmed()) runtime.log('plugin.pull_request_mode.declined',{taskID,action:args.merge?'merge':'fix'})
  if (task.status !== 'Review' || !confirmed() || runtime.turns.has(taskID)) return result
  const states = await status(runtime,task,environment)
  result.states = states
  const active = states.filter(row => !row.past && !row.closed)
  if (!active.length) return result
  result.action = 'merged'
  for (const row of active) {
    if (row.merged) continue
    const review=await reviewThreads(runtime,environment,row.worktreePath||runtime.profile.request.dataDirectory,row)
    if(row.linkOnly&&(row.health==='red'||args.merge&&row.health==='green')) {
      try {
        await require('./pr-checkout.cjs').checkout(runtime,taskID,row,environment,confirmed,gh,attach)
      } catch(error) {
        const current=record(requireTask(runtime.store,taskID))
        const link=current.linkedPullRequests.find(item=>item.url===row.url)
        if(!link||current.status!=='Review'||!confirmed()||runtime.turns.has(taskID)) return {...result,action:'inactive'}
        link.autopilotProblem=error.message
        saveLinks(runtime,current)
        return require('./pr-fix.cjs').stall(runtime,result,error.message)
      }
    }
    if (row.unresolvedReviewThreads || review.pageInfo?.hasNextPage || row.health === 'red') {
      result.action = 'red'
      continue
    }
    const cwd=row.worktreePath||runtime.profile.request.dataDirectory
    if (row.checks === 'none' && row.localHeadOid) {
      const created = await git(cwd,['show','-s','--format=%ct',row.localHeadOid])
      if (Date.now()/1000 - Number(created) < 120) row.health = 'pending'
    }
    if (row.health !== 'green' || !row.localHeadOid || row.localHeadOid !== row.headRefOid) {
      result.action = 'pending'
      continue
    }
    if (!args.merge) { result.action = 'green'; continue }
    const methods = await gh(runtime,environment,cwd,['repo','view','--json','squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed'])
    const flag = methods.squashMergeAllowed ? '--squash' : methods.mergeCommitAllowed ? '--merge' : methods.rebaseMergeAllowed ? '--rebase' : null
    if (!confirmed() || runtime.turns.has(taskID) || requireTask(runtime.store,taskID).statusRawValue !== 'Review') return { ...result,action:'inactive' }
    try {
      if (!flag) throw Error('No merge method is available.')
      await gh(runtime,environment,cwd,['pr','merge',String(row.number),flag,'--match-head-commit',row.headRefOid],true)
      ;(result.mergedPullRequests ??= []).push(row.number)
    } catch (error) {
      result.action = 'stalled'
      result.taskStatus = 'Waiting Response'
      require('./lifecycle.cjs').transition(runtime.store,taskID,result.taskStatus,"Playhouse couldn't merge pull request #" + row.number + '. ' + error.message)
      return result
    }
  }
  if(active.some(row=>row.health==='red'))
    return require('./pr-fix.cjs').fix(runtime,args,environment,result,confirmed)
  if(['green','merged'].includes(result.action)&&requireTask(runtime.store,taskID).pullRequestAutopilotFixAttempts)
    runtime.store.write(tx=>tx.update('board_tasks',taskID,require('./pr-fix.cjs').reset))
  if (result.mergedPullRequests) {
    result.states = await status(runtime,record(requireTask(runtime.store,taskID)),environment)
    require('./submission.cjs').startReady(runtime,args,environment)
  }
  return result
}
module.exports.autopilot = autopilot

async function reviewThreads(runtime,environment,cwd,row) {
    const [owner,repo] = row.url.split('/').slice(3)
    const query = 'query($owner:String!,$repo:String!,$number:Int!){repository(owner:$owner,name:$repo){pullRequest(number:$number){reviewThreads(first:100){nodes{isResolved} pageInfo{hasNextPage}}}}}'
    const threads = await gh(runtime,environment,cwd,['api','graphql','-f','query='+query,'-f','owner='+owner,'-f','repo='+repo,'-F','number='+row.number])
    const review = threads.data.repository.pullRequest.reviewThreads
    row.unresolvedReviewThreads = review.nodes.filter(thread => !thread.isResolved).length
    if(row.unresolvedReviewThreads || review.pageInfo?.hasNextPage) row.health='red'
    return review
}

async function probe(runtime,args,environment) {
  const task=record(requireTask(runtime.store,args.taskID))
  const load=async()=>{
    const rows=await status(runtime,task,environment)
    if(args.reviewThreads) {
      for(const row of rows) if(!row.past&&!row.closed&&!row.merged)
        await reviewThreads(runtime,environment,row.worktreePath||runtime.profile.request.dataDirectory,row)
    }
    return rows
  }
  if(!args.shared) return load()
  const probes=runtime.prProbes??=new Map()
  const cacheKey=()=>JSON.stringify([signature(task),task.status,!!args.reviewThreads])
  const key=cacheKey()
  const current=probes.get(task.id)
  if(current?.key===key && current.until>Date.now()) {
    runtime.log('task.pr.status.shared',{taskID:task.id})
    return current.value
  }
  const entry={key,value:load(),until:Infinity}
  probes.set(task.id,entry)
  try {
    const rows=await entry.value
    // status() persists merged and closed flags. Match the resulting links
    // while still invalidating this entry if a different PR was linked.
    entry.key=cacheKey()
    const seconds=runtime.profile.test?Number(environment.PLAYHOUSE_E2E_PR_STATUS_CACHE_SECONDS)||5:5
    entry.until=Date.now()+seconds*1000
    const forget=()=>{if(probes.get(task.id)===entry) probes.delete(task.id)}
    setTimeout(forget,seconds*1000).unref()
    return rows
  } catch(error) {
    if(probes.get(task.id)===entry) probes.delete(task.id)
    throw error
  }
}
module.exports.probe=probe

async function repair(runtime,task,cwd,environment,args) {
  const provider=task.conversationProvider
  const run={codex:require('./codex.cjs').codex,claude:require('./claude.cjs').claude,opencode:require('./open-turn.cjs').run}[provider]
  const config=require('./turns.cjs').configuration(runtime.profile,task,args,environment)
  const message=['Git stopped on conflicts while merging the remote task branch in '+cwd+'.',
    runtime.settings.prompt('merge-conflicts').text,
    'Stage the resolved files. Do not commit or push. Report which conflicts you resolved.'].join('\n\n')
  const turn={provider,model:require('./selection.cjs').selectedModel(runtime.settings,provider),mode:'default',effort:'medium',
    items:[],ask(){fail('operation_failed',"Playhouse couldn't resolve every merge conflict. The provider needs input.")},session(id){this.threadID=id},assistant(){},activity(){},delta(){},diff(){}}
  await run(turn,{...config,cwd,roots:[cwd],session:undefined,args:{message},instructions:'Resolve only the current Git merge in this worktree.'})
}
