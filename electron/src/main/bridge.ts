import { randomUUID } from 'node:crypto'
import { createConnection } from 'node:net'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import type { CatalogRender, Settings, Task } from '../api'

import type { profile } from '../../profile.mjs'

/** The most interactions a catalog page replays (CatalogPage resets past it). */
export const maxCatalogEvents = 2000

const isID = (value: unknown) => typeof value === 'string' && /^[0-9A-Fa-f-]{36}$/.test(value)

/** A task record as the renderer sees it: the fields the board and the conversation shell read. */
function task(value: unknown): Task {
  const { id, title, status, savedPrompt, conversationProvider } = (value ?? {}) as Record<string, unknown>
  if (!isID(id) || typeof title !== 'string' || typeof status !== 'string') throw Error('Invalid task')
  return {
    id: id as string, title, status,
    savedPrompt: typeof savedPrompt === 'string' ? savedPrompt : undefined,
    provider: typeof conversationProvider === 'string' ? conversationProvider : undefined
  }
}

export function bridge(bin: string, { request: fields, env, socket }: ReturnType<typeof profile>) {
  let startup: Promise<unknown> | undefined
  function request(command: string, changed?: () => void, args: Record<string, unknown> = {}): Promise<unknown> {
    return new Promise((resolve, reject) => {
      const id = randomUUID()
      const payload = Buffer.from(JSON.stringify({ version: 1, id, command, arguments: args, ...fields }))
      const header = Buffer.alloc(4)
      header.writeUInt32BE(payload.length)
      const client = createConnection(socket)
      let buffer = Buffer.alloc(0)
      client.on('error', reject)
      client.on('close', () => reject(new Error('Bridge closed')))
      client.setTimeout(15000, () => client.destroy(new Error('Bridge timeout')))
      client.on('connect', () => {
        client.write(Buffer.concat([header, payload]))
        if (changed) {
          client.setTimeout(0)
          changed()
        }
      })
      client.on('data', chunk => {
        try {
          buffer = Buffer.concat([buffer, chunk])
          while (buffer.length >= 4) {
            const size = buffer.readUInt32BE()
            if (size > 64 * 1024 * 1024) throw Error('Oversized bridge frame')
            if (buffer.length < size + 4) return
            const { kind, value } = JSON.parse(buffer.toString('utf8', 4, size + 4))
            buffer = buffer.subarray(size + 4)
            if (value.version !== 1) throw Error('Unsupported bridge version')
            if (kind === 'event' && value.requestID === id && typeof value.type === 'string') {
              changed?.()
              continue
            }
            if (kind !== 'response' || value.id !== id) throw Error('Invalid bridge response')
            if (value.ok !== true) throw Error(value.error?.message ?? 'Bridge request failed')
            resolve(value.result)
            client.destroy()
            return
          }
        } catch (error) {
          reject(error)
          client.destroy()
        }
      })
    })
  }

  return {
    async tasks(): Promise<Task[]> {
      await startup
      const result = await request('task.list') as { tasks: Task[] }
      if (!Array.isArray(result?.tasks)) throw Error('Invalid task list')
      return result.tasks.map(task)
    },
    /** New Task (Command-N): the shared manager's empty pending Untitled task, as the native window opens it. */
    async newTask(): Promise<Task> {
      await startup
      return task(await request('task.new'))
    },
    /** The composer's draft (the task's saved prompt while unsent), as the native Back saves it. */
    async saveDraft(taskID: string, prompt: string): Promise<Task> {
      if (!isID(taskID) || typeof prompt !== 'string' || prompt.length > 1_000_000) throw Error('Invalid draft')
      await startup
      return task(await request('task.draft.save', undefined, { taskID, prompt }))
    },
    /** Back from a new task: the manager discards it only while nobody has added work to it. */
    async discardIfEmpty(taskID: string): Promise<boolean> {
      if (!isID(taskID)) throw Error('Invalid task')
      await startup
      const result = await request('task.delete', undefined, { taskID, ifEmpty: true }) as { deleted?: unknown }
      return result?.deleted === true
    },
    async settings(): Promise<Settings> {
      await startup
      const result = await request('settings.get') as { appearance?: unknown }
      if (result?.appearance !== 'dark' && result?.appearance !== 'light') throw Error('Invalid settings')
      return { appearance: result.appearance }
    },
    /** A catalog page rendered headlessly by the daemon's plugin runtime, with `events` replayed. */
    async renderCatalog(page: string, events: string[]): Promise<CatalogRender> {
      if (typeof page !== 'string' || !/^[A-Za-z][A-Za-z0-9]{0,63}$/.test(page)) throw Error('Invalid catalog page')
      // The catalog replays a page's whole interaction history on each render (its plugin state lives
      // only in the headless runtime), bounded so a long session can't send the daemon unbounded work.
      if (!Array.isArray(events) || events.length > maxCatalogEvents ||
        !events.every(event => typeof event === 'string' && event.length <= 4096)) throw Error('Invalid catalog events')
      await startup
      const result = await request('plugin.render', undefined, { page, events }) as CatalogRender
      if (!result || typeof result !== 'object' || !Array.isArray(result.atoms) || !result.tree) throw Error('Invalid catalog render')
      return {
        atoms: result.atoms, containerAtoms: result.containerAtoms ?? [], tree: result.tree,
        errors: result.errors ?? [], commits: result.commits ?? [], log: result.log ?? []
      }
    },
    async watch(changed: () => void) {
      let wait = 200
      for (;;) {
        try {
          // Delegate startup locking and stale binary detection to the Swift launcher.
          startup = promisify(execFile)(join(bin, 'playhouse-cli'), ['status'], { env, timeout: 20000 })
          await startup
          startup = undefined
          const start = Date.now()
          try {
            await request('events.subscribe', changed)
          } finally {
            if (Date.now() - start > 5000) wait = 200
          }
        } catch (error) {
          console.warn(String(error))
        }
        changed()
        await delay(wait)
        wait = Math.min(wait * 2, 5000)
      }
    }
  }
}
