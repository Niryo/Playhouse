import type { Task } from '../api'

// TanStack can cancel a refetch while its IPC call is still running. Serialize
// cursor advances and share one trailing read across a burst of invalidations.
export function boardReader() {
  let cursor: string | undefined
  let rows: Task[] = []
  const positions = new Map<string, number>()
  let tail = Promise.resolve(rows)
  let queued: Promise<Task[]> | undefined

  async function read(): Promise<Task[]> {
    queued = undefined
    const { revision, tasks, removed, order } = await window.playhouse.boardUpdate(cursor)
    cursor = undefined // recover with a snapshot if applying the response fails
    if (!removed || order) {
      if (order) {
        const byID = new Map(rows.map(row => [row.id, row]))
        for (const row of tasks) byID.set(row.id, row)
        rows = order.map(id => {
          const row = byID.get(id)
          if (!row) throw Error('Incomplete board update')
          return row
        })
      } else rows = tasks
      positions.clear()
      rows.forEach((row, index) => positions.set(row.id, index))
    } else if (tasks.length) {
      const next = rows.slice()
      for (const row of tasks) {
        const index = positions.get(row.id)
        if (index === undefined) throw Error('Missing board position')
        next[index] = row
      }
      rows = next
    }
    cursor = revision
    return rows
  }
  return () => {
    if (!queued) queued = tail = tail.then(read, read)
    return queued
  }
}
