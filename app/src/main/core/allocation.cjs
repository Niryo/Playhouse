const { mkdir, open } = require('node:fs/promises')
const { join } = require('node:path')
const { setTimeout: delay } = require('node:timers/promises')
const { tryLock } = require('./peer.node')
const { decode } = require('./store.cjs')
const { invalid } = require('./errors.cjs')
const owners = new Map()

function hash(path) {
  let value = 14695981039346656037n
  for (const byte of Buffer.from(path)) value = BigInt.asUintN(64, (value ^ BigInt(byte)) * 1099511628211n)
  return value.toString(16).padStart(16, '0')
}

async function allocate(runtime, trees, operation) {
  if (!trees.length) return operation()
  return locked(runtime, 'repository-allocation', trees.map(tree => hash(tree.repositoryPath)), operation)
}

async function locked(runtime, name, ids, operation, busy, timeout) {
  const deadline=timeout ? Date.now()+timeout : Infinity
  function checkDeadline(){ if(Date.now()>=deadline) throw Error("The operation didn't finish within "+timeout/1000+" seconds.") }
  const directory = join(runtime.profile.request.dataDirectory, name + '-locks')
  await mkdir(directory, { recursive: true, mode: 0o700 })
  const locks = []
  try {
    for (const id of [...new Set(ids)].sort()) {
      const key = join(directory, id + '.lock')
      if (busy && owners.has(key)) return busy()
      while (owners.has(key)) {
        checkDeadline()
        if (timeout) await delay(25)
        else await owners.get(key)
      }
      const gate = Promise.withResolvers()
      owners.set(key, gate.promise)
      locks.push(async () => { owners.delete(key); gate.resolve() })
      const file = await open(key, 'a+', 0o600)
      locks.push(() => file.close())
      while (!tryLock(file.fd)) {
        checkDeadline()
        if (busy) return busy()
        await delay(25)
      }
    }
    return await operation()
  } finally {
    for (const release of locks.reverse()) await release()
  }
}

function reservations(store, exceptID = '') {
  const occupied = new Map()
  for (const row of store.db.prepare("SELECT title, repositoryWorktreesData FROM board_tasks WHERE statusRawValue!='Done' AND id!=?").all(exceptID)) {
    for (const tree of decode(row.repositoryWorktreesData)) occupied.set(tree.repositoryPath + '\0' + tree.branch, row.title)
  }
  return occupied
}

const automatic = name => /^auto(?: [0-9]+)?$/.test(name)

function check(occupied, { repositoryPath, branch }) {
  if (automatic(branch)) return
  const owner = occupied.get(repositoryPath + '\0' + branch)
  if (owner) invalid('Branch `' + branch + '` is already used by task "' + owner + '".')
}

module.exports = { locked, allocate, check, automatic, reservations, hash }
