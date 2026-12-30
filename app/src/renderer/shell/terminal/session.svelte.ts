/**
 * A task's terminal as one open conversation sees it (TaskTerminalSession): the panes the main
 * process runs and an xterm.js view for each. The views live as long as the conversation, so
 * hiding the panel and showing it again reattaches the same screen and scrollback to the same
 * shell; closing the conversation ends the shells. Keys and sizes go to the shell in main, and its
 * output comes back through `onTerminal`.
 */
import { FitAddon } from '@xterm/addon-fit'
import { Terminal } from '@xterm/xterm'
import '@xterm/xterm/css/xterm.css'
import type { TerminalPane, TerminalSession } from '../../../api'
import { loadFonts } from '../../design/typography'
import { terminalTheme } from './theme'

export type PaneView = {
  readonly id: string
  readonly element: HTMLDivElement
  readonly terminal: Terminal
  readonly fit: FitAddon
  opened: boolean
}

/** TerminalPanelLayout. */
export const terminalLayout = {
  defaultWidth: 460, minimumWidth: 320,
  /** The conversation keeps at least this much of the space the panel floats over. */
  minimumUncovered: 260,
  /** Each shell in a multi-repository split keeps at least this height. */
  minimumPaneHeight: 90,
  clampedWidth(width: number, available: number) {
    const maximum = Math.max(this.minimumWidth, available - this.minimumUncovered)
    return Math.min(Math.max(width, this.minimumWidth), maximum)
  }
}

/** The buffer as the lines the shell wrote: rows soft-wrapped at the terminal's width are joined back. */
export function logicalText(terminal: Terminal): string {
  const buffer = terminal.buffer.active
  const lines: string[] = []
  for (let row = 0; row < buffer.length; row++) {
    const line = buffer.getLine(row)
    if (!line) continue
    const continues = buffer.getLine(row + 1)?.isWrapped === true
    const text = line.translateToString(!continues)
    if (line.isWrapped && lines.length) lines[lines.length - 1] += text
    else lines.push(text)
  }
  return lines.join('\n').trim()
}

function monospacedFont(): string {
  return getComputedStyle(document.documentElement).getPropertyValue('--ph-font-monospaced').trim() || 'monospace'
}

export class TerminalSessionView {
  panes = $state<TerminalPane[]>([])
  error = $state<string>()
  /** True once the first open answered, so the panel can tell "no panes yet" from a failure. */
  loaded = $state(false)
  readonly views = new Map<string, PaneView>()
  private dark = true
  private readonly stop: () => void
  private closed = false

  constructor(readonly taskID: string) {
    this.stop = window.playhouse.onTerminal(update => {
      const view = this.views.get(update.paneID)
      if (!view) return
      if (update.type === 'data') view.terminal.write(update.data)
      else this.panes = this.panes.map(pane => pane.id === update.paneID ? { ...pane, running: false, exitStatus: update.exitStatus } : pane)
    })
  }

  /** Starts the shells the first time; later calls follow the task's worktrees and keep running shells. */
  async open() {
    // xterm measures its cell once, when it opens.
    await loadFonts()
    // Closed meanwhile: shells started now would have nothing to end them.
    if (this.closed) return
    this.apply(await window.playhouse.openTerminal(this.taskID, this.size()))
  }

  /** Restart in one pane, or Try Again for every pane. */
  async restart(paneID?: string) {
    const view = paneID ? this.views.get(paneID) : undefined
    view?.terminal.reset()
    this.apply(await window.playhouse.restartTerminal(this.taskID, paneID))
  }

  setDark(dark: boolean) {
    this.dark = dark
    for (const view of this.views.values()) view.terminal.options.theme = terminalTheme(dark)
  }

  /** Ends the shells, as closing the task's conversation does. */
  close() {
    if (this.closed) return
    this.closed = true
    this.stop()
    void window.playhouse.closeTerminal(this.taskID).catch(() => {})
    for (const view of this.views.values()) view.terminal.dispose()
    this.views.clear()
  }

  /** The first pane's size, for shells started before their view is laid out. */
  private size() {
    const first = this.views.values().next().value
    return first ? { cols: first.terminal.cols, rows: first.terminal.rows } : { cols: 80, rows: 24 }
  }

  private apply(session: TerminalSession) {
    if (this.closed) return
    for (const [id, view] of this.views) {
      if (session.panes.some(pane => pane.id === id)) continue
      view.terminal.dispose()
      this.views.delete(id)
    }
    for (const pane of session.panes) if (!this.views.has(pane.id)) this.views.set(pane.id, this.view(pane.id))
    this.panes = session.panes
    this.error = session.error
    this.loaded = true
  }

  private view(id: string): PaneView {
    const terminal = new Terminal({
      fontFamily: monospacedFont(), fontSize: 12, allowTransparency: true, theme: terminalTheme(this.dark),
      scrollback: 10_000, macOptionIsMeta: false, allowProposedApi: false, cursorBlink: false
    })
    const fit = new FitAddon()
    terminal.loadAddon(fit)
    terminal.onData(data => window.playhouse.terminalInput(id, data))
    terminal.onBinary(data => window.playhouse.terminalInput(id, data))
    terminal.onResize(({ cols, rows }) => window.playhouse.resizeTerminal(id, cols, rows))
    // Copy with Command-C (Control-Shift-C on Linux, where Control-C interrupts the shell) while
    // text is selected; without a selection the keys reach the shell.
    terminal.attachCustomKeyEventHandler(event => {
      const copy = event.type === 'keydown' && event.key.toLowerCase() === 'c' &&
        (window.playhouse.platform === 'darwin' ? event.metaKey && !event.ctrlKey : event.ctrlKey && event.shiftKey)
      if (!copy || !terminal.hasSelection()) return true
      void window.playhouse.copyText(terminal.getSelection())
      event.preventDefault()
      return false
    })
    const element = document.createElement('div')
    element.className = 'terminal-view'
    element.dataset.testid = 'task-terminal-view'
    element.setAttribute('role', 'group')
    element.setAttribute('aria-label', 'Terminal')
    // The text the shell wrote, as the native view reports its accessibility value.
    Object.defineProperty(element, 'logicalText', { value: () => logicalText(terminal) })
    return { id, element, terminal, fit, opened: false }
  }
}

/** Puts a pane's view in `host`, opening xterm.js there the first time, and keeps it fitted to the host's size. */
export function attachPane(host: HTMLElement, view: PaneView, focus: boolean) {
  host.appendChild(view.element)
  if (!view.opened) {
    view.terminal.open(view.element)
    view.opened = true
  }
  const fit = () => {
    if (!host.isConnected || host.clientWidth < 20 || host.clientHeight < 20) return
    try { view.fit.fit() } catch {}
  }
  fit()
  const observer = new ResizeObserver(() => fit())
  observer.observe(host)
  // Opening the panel is a request to type in it.
  if (focus) requestAnimationFrame(() => view.terminal.focus())
  return () => {
    observer.disconnect()
    if (view.element.parentElement === host) host.removeChild(view.element)
  }
}
