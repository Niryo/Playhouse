const { summary } = require('./schedules.cjs')
const { randomUUID } = require('node:crypto')
const { seconds, iso, blob, decode } = require('./store.cjs')
const { fail, invalid, uuid } = require('./errors.cjs')

const statuses = ['Backlog', 'In Progress', 'Blocked', 'Waiting Response', 'Review', 'Done']
const providers = ['codex', 'claude', 'opencode']
const compact = record => Object.fromEntries(Object.entries(record).filter(([, value]) => value != null))
const todoRecords = todos => todos.map(todo => ({ ...todo, createdAt: iso(todo.createdAt), updatedAt: iso(todo.updatedAt) }))

function record(row, includeImages = true) {
  const status = row.statusRawValue
  const provider = row.conversationProviderRawValue ?? 'codex'
  const session = { codex: row.codexThreadID, claude: row.claudeSessionID, opencode: row.openCodeSessionID }[provider]
  const roots = decode(row.workspaceRootPathsData)
  const chat = !Object.hasOwn(row, 'workspaceRootPathsData')
  const kind = row.scheduleKindRawValue
  const recurrence = decode(row.scheduleRecurrenceData, null)
  return compact({
    tokenCounter: require('./tokens.cjs').counter(row),
    id: row.id, title: row.title, status, createdAt: iso(row.createdAt), statusMessage: row.statusMessage,
    progressType: row.progressTypeRawValue, progressLabel: row.progressLabel, progressDetail: row.progressDetail,
    codexThreadID: row.codexThreadID, claudeSessionID: row.claudeSessionID, openCodeSessionID: row.openCodeSessionID,
    conversationProvider: provider, conversationEffort: row.conversationEffortRawValue ?? 'medium',
    conversationContextMode: row.conversationContextModeRawValue ?? 'full',
    savedPrompt: row.savedPrompt, pendingSubmittedPrompt: row.pendingSubmittedPrompt,
    hasUnsentDraft: !!row.hasUnsentDraft, draftRevision: row.hasUnsentDraft ? row.draftEditedAt ?? row.createdAt : undefined,
    pendingCommentCount: decode(row.pendingAnnotationsData).length,
    workspaceRoots: roots, repositoryWorktrees: decode(row.repositoryWorktreesData),
    pastRepositoryWorktrees: decode(row.pastRepositoryWorktreesData), linkedPullRequests: decode(row.linkedPullRequestsData),
    contextFolders: row.pluginContextFolder ? [row.pluginContextFolder] : decode(row.contextFolderPathsData, roots),
    draftImageDataURLs: includeImages ? decode(row.draftImageDataURLsData) : undefined,
    schedule: kind && compact({
      kind, scheduledAt: iso(row.scheduledAt), recurrence, summary: kind === 'once' ? 'Once' : summary(recurrence),
      prompt: row.scheduledPrompt, imageCount: decode(row.scheduledImageDataURLsData).length,
      mode: row.scheduledModeRawValue, model: row.scheduledModelID, paused: !!row.schedulePaused,
      lastRunAt: iso(row.lastScheduledRunAt), lastRunTaskID: row.lastScheduledRunTaskID
    }),
    scheduleSourceTaskID: row.scheduleSourceTaskID, limitContinueAt: iso(row.limitContinueAt),
    parallelOfChatID:row.parallelOfChatID, pluginPlacement: row.pluginPlacement, authoredPluginID: row.authoredPluginID,
    pluginAuthoringName: row.pluginAuthoringName, pluginAuthoringPresentation: row.pluginAuthoringPresentation,
    epicID: row.epicID, labelIDs: decode(row.labelIDsData), todos: todoRecords(decode(row.todosData)),
    dependencyIDs: decode(row.dependencyIDsData), dependenciesMetAt: iso(row.dependenciesMetAt),
    totalInProgressSeconds: row.totalInProgressSeconds ?? 0,
    inProgressStartedAt: status === 'In Progress' ? iso(row.inProgressStartedAt) : undefined,
    offersBacklogStart: !chat && status === 'Backlog' && !session && row.pendingSubmittedPrompt == null && kind !== 'recurring',
    existingConversation: chat || !!session || row.pendingSubmittedPrompt != null || !['Backlog', 'Blocked'].includes(status)
  })
}

function taskList(store, { status, active, limit, offset }) {
  if (status != null && !statuses.includes(status)) invalid("Unknown task status '" + status + "'.")
  if (limit != null && (!/^\d+$/.test(limit) || limit < 1 || limit > 500)) invalid('Argument limit must be between 1 and 500.')
  if (offset != null && limit == null) invalid('Argument offset pages a list, so it needs limit.')
  if (offset != null && (!/^\d+$/.test(offset) || !Number.isSafeInteger(+offset))) invalid('Invalid offset.')
  const where = ["scheduleKindRawValue IS NOT 'recurring'"]
  const params = []
  if (status) {
    where.push('statusRawValue=?')
    params.push(status)
  }
  if (active) where.push("statusRawValue!='Done'")
  const order = status === 'Done' ? 'completedAt DESC, createdAt DESC, id' : 'createdAt DESC, id'
  const sql = 'SELECT board_tasks.progressLabel, board_tasks.* FROM board_tasks WHERE ' + where.join(' AND ') + ' ORDER BY ' + order + ' LIMIT ? OFFSET ?'
  const fields = {readID:randomUUID(),storePath:store.path,operation:'BoardTaskManager.list'}
  store.log?.('persistence.read.started',fields)
  try {
    const result = store.db.prepare(sql).all(...params, Number(limit ?? -1), Number(offset ?? 0))
    store.log?.('persistence.read.succeeded',{...fields,count:result.length})
    return {tasks:result.map(row=>record(row,false))}
  } catch(error) {
    store.log?.('persistence.read.failed',{...fields,...require('./persistence-error.cjs')(store.path,error,'prepare-failed')})
    throw error
  }
}

function requireTask(store, taskID) {
  const id = uuid(taskID)
  return store.readTask(id, () => store.get('board_tasks', id)) ?? fail('not_found', 'Task ' + id + ' was not found.')
}

function todo(store, command, args) {
  const taskID = uuid(args.taskID)
  if (store.get('standalone_chats', taskID)) invalid('Todos belong to board tasks, not chats.')
  const task = requireTask(store, taskID)
  const todos = decode(task.todosData)
  const response = () => ({ taskID, todos: todoRecords(todos) })
  if (command === 'task.todo.list') return response()
  if (task.statusRawValue === 'Done') fail('invalid_transition', "A Done task's todos can't change.")
  const now = seconds()
  if (command === 'task.todo.add') {
    if (!Array.isArray(args.titles) || !args.titles.length || args.titles.length > 20) invalid('Add 1 to 20 todos at a time.')
    const titles = args.titles.map(title => typeof title === 'string' ? title.trim() : '')
    const segments = new Intl.Segmenter()
    if (titles.some(title => !title || [...segments.segment(title)].length > 200)) invalid('Todo titles must contain 1 to 200 characters.')
    if (todos.length + titles.length > 50) invalid('A task holds at most 50 todos; it has ' + todos.length + '.')
    let id = Math.max(0, ...todos.map(item => item.id))
    for (const title of titles) todos.push({ id: ++id, title, status: 'pending', createdAt: now, updatedAt: now })
  } else {
    const status = { start: 'in_progress', complete: 'completed', cancel: 'cancelled', unset: 'pending' }[command.split('.')[2]]
    if (!status) invalid('Unknown todo command.')
    const number = String(args.todoID).replace(/^#/, '')
    if (!/^\d+$/.test(number) || +number < 1) invalid('Argument todoID must be a todo number from task todo list.')
    const index = todos.findIndex(item => item.id === +number)
    if (index < 0) fail('not_found', 'Task ' + taskID + ' has no todo ' + number + '.')
    const item = todos[index]
    if (item.status === status) return response()
    if (['completed', 'cancelled'].includes(item.status) && ['pending', 'in_progress'].includes(status)) {
      todos.splice(index, 1)
      todos.push(item)
    }
    Object.assign(item, { status, updatedAt: now })
  }
  store.write(tx => tx.update('board_tasks', taskID, { todosData: blob(todos) }))
  return response()
}

function taskRow(args, worktrees, folders, settings) {
  const title = args.title?.trim()
  if (!title) invalid('A task title is required.')
  const provider = args.provider ?? settings.defaultProvider ?? 'codex'
  if (!providers.includes(provider)) invalid("Unknown conversation provider '" + provider + "'.")
  const roots = [...new Set([...worktrees.map(tree => tree.repositoryPath), ...folders])]
  const id = randomUUID().toUpperCase()
  const row = {
    id, title, statusRawValue: 'Backlog', createdAt: seconds(), lifecycleRevision: 0, totalInProgressSeconds: 0,
    conversationProviderRawValue: provider, conversationEffortRawValue: 'medium',
    conversationContextModeRawValue: settings.conversationContextMode ?? null,
    savedPrompt: args.prompt?.trim() ? args.prompt : null, hasUnsentDraft: args.prompt?.trim() ? 1 : 0,
    workspaceRootPathsData: blob(roots), repositoryWorktreesData: blob(worktrees), contextFolderPathsData: blob(folders),
    totalInputTokens: 0, totalOutputTokens: 0, totalCacheReadTokens: 0, totalCacheCreationTokens: 0,
    autoCreatePullRequestOnReview: 1, pullRequestAutopilot: 0, pullRequestAutoMerge: 0,
    pullRequestAutopilotFixAttempts: 0, legacyStandaloneChatMarker: 0, schedulePaused: 0
  }
  return row
}
function createTask(store,args,worktrees,folders,settings) {
  const row=taskRow(args,worktrees,folders,settings)
  store.write(tx => tx.insert('board_tasks', row))
  return record(row)
}

module.exports = { taskRow,record, requireTask, taskList, todo, createTask, statuses, providers }
