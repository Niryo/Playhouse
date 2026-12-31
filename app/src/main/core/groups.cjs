const { deleteRow } = require('./dependencies.cjs')
const { randomUUID } = require('node:crypto')
const { decode, blob, iso, seconds } = require('./store.cjs')
const { invalid, fail, uuid } = require('./errors.cjs')
const { requireTask } = require('./tasks.cjs')

const palette = {
  epic: ['#EC4899', '#06B6D4', '#E6C70A', '#D926B8', '#84CC16', '#0891B2', '#F472B6', '#B8A00B', '#22D3EE', '#65A30D'],
  label: ['#0D9488', '#6366F1', '#CA8A04', '#BE185D', '#4D7C0F', '#0E7490', '#818CF8', '#A16207', '#14B8A6', '#9D174D']
}
const slot = n => ((n % 10) + 10) % 10

function nextColor(rows, last = rows.at(-1)?.colorIndex ?? -1) {
  const taken = new Set(rows.filter(row => !row.completedAt).map(row => slot(row.colorIndex)))
  for (let i = 1; i <= 10; i++) if (!taken.has(slot(last + i))) return slot(last + i)
  return slot(last + 1)
}

function members(store, kind) {
  const column = kind === 'epic' ? 'epicID' : 'labelIDsData'
  const rows = store.db.prepare(`SELECT id,title,statusRawValue AS status,${column},scheduleKindRawValue
    FROM board_tasks WHERE ${column} IS NOT NULL ORDER BY createdAt DESC`).all()
  const map = new Map()
  for (const row of rows) {
    for (const id of kind === 'epic' ? [row.epicID] : decode(row.labelIDsData)) {
      if (!map.has(id)) map.set(id, [])
      map.get(id).push(row)
    }
  }
  return map
}

function describe(kind, row, tasks = []) {
  const colorIndex = slot(row.colorIndex)
  const result = {
    id: row.id, createdAt: iso(row.createdAt), colorIndex, color: palette[kind][colorIndex],
    tasks: tasks.filter(t => t.scheduleKindRawValue !== 'recurring').map(({ id, title, status }) => ({ id, title, status }))
  }
  if (kind === 'label') return { ...result, name: row.name }
  const progress = { waiting: 0, done: 0, started: 0 }
  for (const task of result.tasks) progress[task.status === 'Backlog' ? 'waiting' : task.status === 'Done' ? 'done' : 'started']++
  if (progress.done && progress.done === result.tasks.length && row.completedAt) result.completedAt = iso(row.completedAt)
  return { ...result, title: row.title, isExpanded: !!row.isExpanded, progress }
}

function organize(store, command, args) {
  const [kind, op] = command.split('.')
  const epic = kind === 'epic'
  const table = epic ? 'board_epics' : 'board_labels'
  const name = epic ? 'title' : 'name'
  const rows = store.db.prepare('SELECT * FROM ' + table + ' ORDER BY createdAt').all()
  const groups = members(store, kind)
  if (op === 'list') {
    if (!epic) rows.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: 'accent' }))
    return rows.map(row => describe(kind, row, groups.get(row.id))).filter(row => args.includeDone || !row.completedAt)
  }
  const creating = op === 'create'
  const id = creating ? randomUUID().toUpperCase() : uuid(args[kind + 'ID'], kind + 'ID')
  const row = creating ? { id, createdAt: seconds(), colorIndex: nextColor(rows), ...(epic && { isExpanded: 0 }) }
    : rows.find(row => row.id === id)
  if (!row) fail('not_found', 'No ' + kind + ' exists with ID ' + id + '.')
  const tasks = groups.get(id) ?? []
  const current = describe(kind, row, tasks)
  if (op === 'get') return current
  const changes = {}
  if (creating || op === 'rename') {
    const value = args[name]?.trim()
    if (!value) invalid(epic ? "Epic title can't be empty." : "A label's name can't be empty.")
    if (!epic) {
      if ([...value].length > 40) invalid("A label's name can't be longer than 40 characters.")
      const found = rows.find(r => r.id !== id && r.name.toLowerCase() === value.toLowerCase())
      if (found) invalid("A label named '" + found.name + "' already exists (" + found.id + ').')
    }
    changes[name] = value
  }
  if (op === 'expand' || op === 'collapse') changes.isExpanded = Number(op === 'expand')
  if (op === 'done') {
    const total = current.tasks.length
    if (current.completedAt) fail('invalid_transition', "The epic '" + row.title + "' is already done.")
    if (!total) fail('invalid_transition', "The epic '" + row.title + "' has no tasks, so it can't be marked done.")
    if (current.progress.done !== total) fail('invalid_transition', "The epic '" + row.title +
      "' can be marked done only when all its tasks are done; " + current.progress.done + ' of ' + total + ' are.')
    changes.completedAt = seconds()
  }
  if (op === 'reopen' && !current.completedAt) fail('invalid_transition', "The epic '" + row.title + "' isn't done.")
  if (epic && (op === 'reopen' || op === 'add') && row.completedAt) {
    changes.completedAt = null
    if (rows.some(r => !r.completedAt && slot(r.colorIndex) === current.colorIndex)) changes.colorIndex = nextColor(rows, row.colorIndex)
  }
  if ((op === 'add' || op === 'remove') && !args.taskIDs?.length) invalid('Name at least one task.')
  const selected = op === 'delete' ? tasks : [...new Set(args.taskIDs ?? [])].map(taskID => requireTask(store, taskID))
  for (const task of selected) {
    if (op === 'remove' && !tasks.some(t => t.id === task.id)) invalid('Task ' + task.id +
      (epic ? " isn't in the epic '" : " doesn't have the label '") + row[name] + "'.")
    if ((op === 'add' || creating) && task.scheduleKindRawValue === 'recurring') {
      invalid('Task ' + task.id + " is a recurring schedule, which stays off the board, so it can't " + (epic ? 'join an epic.' : 'be labeled.'))
    }
  }
  const removing = op === 'remove' || op === 'delete'
  const empty = !epic && op === 'remove' && tasks.length === selected.length
  const deletedTaskIDs = [], ungroupedTaskIDs = []
  store.write(tx => {
    if (creating) tx.insert(table, { ...row, ...changes })
    else if (op === 'delete' || empty) tx.remove(table, id)
    else tx.update(table, id, changes)
    for (const task of selected) {
      if (epic && op === 'delete' && args.deleteTasks && task.status === 'Backlog' && task.scheduleKindRawValue !== 'recurring') {
        deleteRow(store, tx, task.id)
        deletedTaskIDs.push(task.id)
        continue
      }
      if (epic) tx.update('board_tasks', task.id, { epicID: removing ? null : id })
      else {
        const labels = new Set(decode(task.labelIDsData))
        if (removing) labels.delete(id)
        else labels.add(id)
        tx.update('board_tasks', task.id, { labelIDsData: labels.size ? blob([...labels]) : null })
      }
      ungroupedTaskIDs.push(task.id)
    }
  })
  if (op === 'delete') return epic ? { deleted: true, deletedTaskIDs, ungroupedTaskIDs } : { deleted: true, untaggedTaskIDs: ungroupedTaskIDs }
  if (empty) return { ...current, tasks: [], deleted: true }
  return describe(kind, { ...row, ...changes }, members(store, kind).get(id))
}

function reopenForMember(db, tx, id) {
  const epic = db.prepare(`SELECT e.id,e.colorIndex FROM board_epics e JOIN board_tasks t ON t.epicID=e.id
    WHERE t.id=? AND e.completedAt IS NOT NULL AND t.statusRawValue!='Done'
    AND coalesce(t.scheduleKindRawValue,'')!='recurring'`).get(id)
  if (!epic) return
  const rows = db.prepare('SELECT colorIndex FROM board_epics WHERE completedAt IS NULL').all()
  const changes = { completedAt: null }
  if (rows.some(r => slot(r.colorIndex) === slot(epic.colorIndex))) changes.colorIndex = nextColor(rows, epic.colorIndex)
  tx.update('board_epics', epic.id, changes)
}

module.exports = { organize, reopenForMember }
