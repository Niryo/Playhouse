const { decode, blob, iso } = require('./store.cjs')
const { invalid, uuid } = require('./errors.cjs')
const { requireTask } = require('./tasks.cjs')

function candidate(store, id) {
  const task = requireTask(store, id)
  if (task.scheduleKindRawValue === 'recurring') invalid('Task ' + id +
    " is a recurring schedule, which stays off the board, so it can't take part in dependencies.")
  return task
}

const member = row => ({ id: row.id, title: row.title, status: row.statusRawValue })
const dependencies = row => decode(row?.dependencyIDsData)

function satisfied(row) {
  if (!row || row.statusRawValue === 'Done') return true
  const prs = [...decode(row.repositoryWorktreesData).filter(tree => tree.pullRequestNumber != null), ...decode(row.linkedPullRequestsData)]
  return prs.length > 0 && prs.every(pr => pr.isPullRequestMerged)
}

function reaches(store, start, target) {
  const pending = [start], seen = new Set()
  const query = store.db.prepare('SELECT dependencyIDsData FROM board_tasks WHERE id=?')
  while (pending.length) {
    const id = pending.pop()
    if (id === target) return true
    if (seen.has(id)) continue
    seen.add(id)
    pending.push(...dependencies(query.get(id)))
  }
  return false
}

function dependenciesFor(store, command, args) {
  const taskID = uuid(args.taskID)
  const task = candidate(store, taskID)
  const ids = new Set(dependencies(task))
  if (command === 'task.dependency.choices') {
    const query = args.search?.trim().toLowerCase() ?? ''
    const choices = store.db.prepare(`SELECT id, title, statusRawValue AS status FROM board_tasks
      WHERE statusRawValue != 'Done' AND scheduleKindRawValue IS NOT 'recurring' AND legacyStandaloneChatMarker IS NOT 1
      ORDER BY title COLLATE NOCASE, id`).all().filter(row => row.id !== taskID && !ids.has(row.id) &&
        (row.title.toLowerCase().includes(query) || row.id.toLowerCase().includes(query)))
    return { taskID, choices }
  }
  if (command === 'task.dependency.add' || command === 'task.dependency.remove') {
    if (!args.dependencyIDs?.length) invalid('Name at least one dependency.')
    const count = ids.size
    for (const id of new Set(args.dependencyIDs.map(value => uuid(value, 'dependencyID')))) {
      if (command.endsWith('.add')) {
        if (id === taskID) invalid("A task can't depend on itself.")
        if (ids.has(id)) continue
        candidate(store, id)
        if (reaches(store, id, taskID)) invalid('Task ' + id + ' already depends on task ' + taskID + ", so " + taskID + " can't depend on it.")
        ids.add(id)
      } else if (!ids.delete(id)) invalid('Task ' + taskID + " doesn't depend on task " + id + '.')
    }
    if (ids.size !== count) {
      task.dependenciesMetAt = null
      store.write(tx => tx.update('board_tasks', taskID, { dependencyIDsData: ids.size ? blob([...ids]) : null, dependenciesMetAt: null }))
    }
  }
  const linked = [...ids].map(id => store.get('board_tasks', id)).filter(Boolean)
  const dependents = store.db.prepare(`SELECT id,title,statusRawValue,dependencyIDsData FROM board_tasks
    WHERE dependencyIDsData IS NOT NULL ORDER BY createdAt DESC`).all().filter(row => dependencies(row).includes(taskID))
  return {
    taskID, dependencies: linked.map(member), dependents: dependents.map(member), waiting: linked.some(row => !satisfied(row)),
    ...(task.dependenciesMetAt != null && { dependenciesMetAt: iso(task.dependenciesMetAt) })
  }
}

function ready(store) {
  return store.db.prepare(`SELECT id,dependencyIDsData FROM board_tasks WHERE dependencyIDsData IS NOT NULL
    AND statusRawValue='Backlog' AND scheduleKindRawValue IS NULL AND dependenciesMetAt IS NULL
    AND pendingSubmittedPrompt IS NULL AND codexThreadID IS NULL AND claudeSessionID IS NULL AND openCodeSessionID IS NULL`)
    .all().filter(row => {
      const ids = dependencies(row)
      return ids.length && ids.every(id => satisfied(store.get('board_tasks', id)))
    }).map(row => row.id)
}

function deleteRow(store, tx, id) {
  const labels = decode(store.get('board_tasks', id).labelIDsData)
  tx.remove('board_tasks', id)
  for (const row of store.db.prepare('SELECT id,dependencyIDsData FROM board_tasks WHERE dependencyIDsData IS NOT NULL').all()) {
    const ids = dependencies(row)
    if (!ids.includes(id)) continue
    const remaining = ids.filter(other => other !== id)
    tx.update('board_tasks', row.id, { dependencyIDsData: remaining.length ? blob(remaining) : null })
  }
  if (labels.length) {
    const used = new Set(store.db.prepare('SELECT labelIDsData FROM board_tasks WHERE labelIDsData IS NOT NULL').all()
      .flatMap(row => decode(row.labelIDsData)))
    for (const label of labels) if (!used.has(label)) tx.remove('board_labels', label)
  }
  for (const artifact of store.db.prepare('SELECT id FROM conversation_artifacts WHERE taskID=?').all(id)) {
    tx.remove('conversation_artifacts', artifact.id)
  }
}

module.exports = { dependenciesFor, ready, deleteRow }
