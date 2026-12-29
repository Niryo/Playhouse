/**
 * The task terminal's shells (TaskTerminalSession and TaskTerminalPane), run in the main process
 * through node-pty so no renderer ever holds a process: one shell per created repository worktree,
 * started from the daemon's `task terminal` launch (the account's login shell with -l, TERM and
 * PLAYHOUSE_TASK_ID set, in that worktree). The renderer draws them with xterm.js and sends keys
 * and sizes back. A window's shells outlive its terminal panel; closing the task's conversation,
 * the window or the app ends them.
 */
import { randomUUID } from 'node:crypto'
import type { IPty } from 'node-pty'
import type { TerminalEvent, TerminalPane, TerminalSession } from '../api'
import type { TerminalLaunch } from './bridge'
import { desktopEnvironment } from './gtk-theme'

type Spawn = typeof import('node-pty').spawn

type Pane = {
  id: string; name: string; directory: string; repositoryPath: string
  process?: IPty; exitStatus?: string
}

type Session = { owner: number; taskID: string; panes: Pane[]; error?: string; size: { cols: number; rows: number } }

const clamp = (value: unknown, fallback: number, maximum: number) =>
  typeof value === 'number' && Number.isInteger(value) && value > 0 ? Math.min(value, maximum) : fallback

export class Terminals {
  private readonly sessions = new Map<string, Session>()
  private readonly panes = new Map<string, { session: Session; pane: Pane }>()

  constructor(
    private readonly launch: (taskID: string) => Promise<TerminalLaunch>,
    private readonly send: (owner: number, event: TerminalEvent) => void,
    private readonly spawn: Spawn,
    private readonly record: (event: string, fields: Record<string, string>) => void = () => {}
  ) {}

  /** Starts the task's shells the first time; later calls reuse running shells and follow its worktrees. */
  async open(owner: number, taskID: string, size: { cols: number; rows: number }): Promise<TerminalSession> {
    const key = `${owner}:${taskID}`
    const session = this.sessions.get(key) ?? { owner, taskID, panes: [], size: { cols: 80, rows: 24 } }
    this.sessions.set(key, session)
    session.size = { cols: clamp(size?.cols, 80, 1000), rows: clamp(size?.rows, 24, 500) }
    try {
      const launch = await this.launch(taskID)
      // Closed while the daemon answered (the conversation or its window went away): start nothing.
      if (this.sessions.get(key) !== session) return { panes: [] }
      session.error = undefined
      this.sync(session, launch)
    } catch (error) {
      if (this.sessions.get(key) !== session) return { panes: [] }
      const message = error instanceof Error ? error.message : String(error)
      // Shells already running stay open and a pane left without one closes; the error replaces
      // the panes only once none runs.
      if (session.panes.some(pane => pane.process)) {
        for (const pane of session.panes.filter(pane => !pane.process)) this.drop(pane)
        session.panes = session.panes.filter(pane => pane.process)
      } else {
        this.terminate(session)
        session.error = message
      }
    }
    return this.snapshot(session)
  }

  /** Restart in one pane (its worktree gets a new shell), or Try Again for the whole session. */
  async restart(owner: number, taskID: string, paneID?: string): Promise<TerminalSession> {
    const session = this.sessions.get(`${owner}:${taskID}`)
    if (!session) return this.open(owner, taskID, { cols: 80, rows: 24 })
    const pane = paneID ? session.panes.find(candidate => candidate.id === paneID) : undefined
    if (paneID && !pane) throw Error('Unknown terminal pane')
    if (pane) this.stop(pane)
    else this.terminate(session)
    return this.open(owner, taskID, session.size)
  }

  close(owner: number, taskID: string) {
    const key = `${owner}:${taskID}`
    const session = this.sessions.get(key)
    if (!session) return
    this.terminate(session)
    this.sessions.delete(key)
  }

  /** A closed window's shells. */
  closeOwner(owner: number) {
    for (const session of [...this.sessions.values()]) if (session.owner === owner) this.close(owner, session.taskID)
  }

  closeAll() {
    for (const session of [...this.sessions.values()]) this.close(session.owner, session.taskID)
  }

  input(owner: number, paneID: string, data: string) {
    const found = this.panes.get(paneID)
    if (found?.session.owner !== owner || typeof data !== 'string' || data.length > 1_000_000) return
    found.pane.process?.write(data)
  }

  resize(owner: number, paneID: string, cols: number, rows: number) {
    const found = this.panes.get(paneID)
    if (found?.session.owner !== owner) return
    const size = { cols: clamp(cols, 80, 1000), rows: clamp(rows, 24, 500) }
    found.session.size = size
    try { found.pane.process?.resize(size.cols, size.rows) } catch {}
  }

  private sync(session: Session, launch: TerminalLaunch) {
    const existing = session.panes
    for (const pane of existing) if (!launch.panes.some(spec => spec.directory === pane.directory)) this.drop(pane)
    session.panes = launch.panes.map(spec => {
      const pane = existing.find(candidate => candidate.directory === spec.directory) ??
        { id: randomUUID(), name: spec.name, directory: spec.directory, repositoryPath: spec.repositoryPath }
      this.panes.set(pane.id, { session, pane })
      if (!pane.process) this.start(session, pane, launch)
      return pane
    })
  }

  private start(session: Session, pane: Pane, launch: TerminalLaunch) {
    const environment: Record<string, string> = {}
    for (const [name, value] of Object.entries(desktopEnvironment())) {
      // Electron's own switches would turn a node or electron the shell runs into something else.
      if (typeof value === 'string' && !name.startsWith('ELECTRON_')) environment[name] = value
    }
    Object.assign(environment, launch.environment)
    const shell = this.spawn(launch.shell, launch.arguments, {
      name: environment.TERM ?? 'xterm-256color', cwd: pane.directory, env: environment,
      cols: session.size.cols, rows: session.size.rows
    })
    pane.process = shell
    pane.exitStatus = undefined
    shell.onData(data => {
      if (pane.process === shell) this.send(session.owner, { type: 'data', paneID: pane.id, data })
    })
    shell.onExit(({ exitCode }) => {
      // A shell replaced by Restart can report its exit after the new one started.
      if (pane.process !== shell) return
      pane.process = undefined
      pane.exitStatus = Number.isInteger(exitCode) ? `Shell exited with status ${exitCode}.` : 'Shell exited.'
      this.send(session.owner, { type: 'exit', paneID: pane.id, exitStatus: pane.exitStatus })
      this.record('terminal.session.exited', { taskID: session.taskID, directory: pane.directory, exitCode: String(exitCode) })
    })
    this.record('terminal.session.started', { taskID: session.taskID, directory: pane.directory, shell: launch.shell })
  }

  /** Ends a pane's shell, keeping the pane. */
  private stop(pane: Pane) {
    const shell = pane.process
    pane.process = undefined
    pane.exitStatus = undefined
    if (!shell) return
    try { shell.kill() } catch {}
  }

  private drop(pane: Pane) {
    this.stop(pane)
    this.panes.delete(pane.id)
  }

  private terminate(session: Session) {
    for (const pane of session.panes) this.drop(pane)
    session.panes = []
  }

  private snapshot(session: Session): TerminalSession {
    return {
      panes: session.panes.map((pane): TerminalPane => ({
        id: pane.id, name: pane.name, directory: pane.directory, repositoryPath: pane.repositoryPath,
        running: pane.process !== undefined, exitStatus: pane.exitStatus
      })),
      error: session.error
    }
  }
}
