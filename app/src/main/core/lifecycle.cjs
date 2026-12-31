const { seconds, decode, blob } = require('./store.cjs')
const { record, requireTask, statuses } = require('./tasks.cjs')
const { fail, invalid } = require('./errors.cjs')

const outcomes = { completed: 'Review', blocked: 'Blocked', 'waiting-response': 'Waiting Response' }

function transition(store, id, status, message = null, patch = {}) {
  const chat = store.get('standalone_chats', id)
  const row = chat ?? requireTask(store, id)
  const now = seconds()
  const active = status === 'In Progress'
  const elapsed = row.inProgressStartedAt == null ? 0 : Math.max(0, now - row.inProgressStartedAt)
  const update = {
    statusRawValue: status, statusMessage: message, lifecycleRevision: row.lifecycleRevision + 1,
    inProgressStartedAt: active ? now : null, totalInProgressSeconds: (row.totalInProgressSeconds || 0) + elapsed,
    progressLabel: null, progressDetail: null, progressTypeRawValue: null, ...patch
  }
  if (!chat && !active) update.pendingSubmittedPrompt = null
  if (!chat) update.completedAt = status === 'Done' ? now : null
  store.write(tx => tx.update(chat ? 'standalone_chats' : 'board_tasks', id, update))
  if (!chat && row.statusRawValue !== status) store.statusChanged?.(id,status)
  return record({ ...row, ...update })
}

function outcome(runtime, args) {
  const row = requireTask(runtime.store, args.taskID)
  const active = runtime.turns.get(row.id)
  const todos = record(row).todos
  if (args.outcome === 'in-progress') {
    if (active) { active.status = undefined; active.reason = undefined }
    return { recorded:false,taskID:row.id,taskStatus:row.statusRawValue,todos,
      message:'In Progress is no longer a turn outcome. Use completed, waiting-response or blocked --reason.' }
  }
  if (!Object.hasOwn(outcomes, args.outcome)) invalid('Unknown task outcome.')
  const reason = args.reason?.trim()
  if (args.outcome === 'blocked' && (!reason || [...reason].length > 500)) invalid('Supply --reason with 1 to 500 characters.')
  if (reason && args.outcome !== 'blocked') invalid('Only a blocked outcome takes --reason.')
  if (!active || active.preparing || active.closing) fail('invalid_transition', 'Task outcomes require an active turn.')
  if (args.outcome === 'completed' && decode(row.todosData).some(item => ['pending', 'in_progress'].includes(item.status))) {
    const open = todos.filter(t=>['pending','in_progress'].includes(t.status))
    invalid(open.length + (open.length === 1 ? ' todo is' : ' todos are')+' still open: '+open.map(t=>'#'+t.id+' '+t.title).join(', ')+'. Complete each one that is done, cancel each one that no longer applies.')

  }
  active.status = outcomes[args.outcome]
  active.reason = reason
  return { recorded:true, todos, taskID: row.id, outcome: args.outcome, taskStatus: row.statusRawValue, reason }
}

async function move(runtime, args, environment) {
  const row = requireTask(runtime.store, args.taskID)
  if (!statuses.includes(args.status)) invalid('Unknown task status.')
  if (!['Review','Done'].includes(args.status)) invalid('This status is controlled by Codex or the active provider.')
  if (row.statusRawValue === args.status) return record(row)
  const from = { Done: ['Waiting Response', 'Blocked', 'Review'], Review: ['Blocked', 'Waiting Response'] }
  if (runtime.turns.has(row.id)) invalid('A turn is still running.')
  if (!from[args.status]?.includes(row.statusRawValue)) {
    invalid(args.status === 'Review' ? 'Only a task in Waiting Response or Blocked can move to Review.' :
      'Only a task in Review, Waiting Response or Blocked can move to Done.')
  }

  runtime.turns.set(row.id, { closing: true })
  try {
    const task = record(row)
    if (args.status === 'Review') {
      await require('./pull-requests.cjs').sync(runtime,task,environment,{ manualReview:true })
      return transition(runtime.store, row.id, args.status)
    }
    if (args.allowUnmergedPullRequests) await require('./pull-requests.cjs').closeOpen(runtime,task,environment)
    else if (!args.skipMergeVerification) {
      const checks = await require('./pull-requests.cjs').status(runtime, task, environment, true)
      if (checks.some(item => !item.merged)) fail('invalid_transition', 'Unmerged pull requests: ' + checks.filter(item => !item.merged).map(item => '#' + item.number).join(', ') + '. Open linked pull requests will be closed.', 'unmerged_pull_requests')
      for (const tree of task.repositoryWorktrees) if (tree.pullRequestNumber) tree.isPullRequestMerged = true
    }
    runtime.archive.refresh(row.id)
    await require('./worktrees.cjs').cleanup(runtime, task.repositoryWorktrees, args.allowDiscardingUncommittedChanges === true)
    return transition(runtime.store, row.id, args.status, null, { repositoryWorktreesData: blob(task.repositoryWorktrees) })
  } finally {
    runtime.turns.delete(row.id)
  }
}
module.exports = { transition, move, outcome }
