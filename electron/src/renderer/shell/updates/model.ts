/**
 * What the update controls show (UpdatePill, UpdateSettingsSection and LinuxUpdateStatusBar),
 * built from the same atoms: the title-bar button for each phase, the installed-update notice and
 * its What's new popover, Settings → Updates and the Linux status bar.
 */
import type { UpdateAction, UpdateInstall, UpdateRelease, UpdateState, UpdateStatus } from '../../../api'
import type { PluginNode } from '../../atoms/types'
import type { TreeBuilder } from '../board/model'

/** BoardTaskManager.draftWritingInterval: a message counts as being written for this long after its last edit. */
const draftWritingMinutes = 10

export type PillState = {
  /** The accessibility label; also the visible text unless `text` is set. */
  title: string; text?: string; help: string
  prominent: boolean; busy: boolean; disabled: boolean
  action?: UpdateAction
}

/** UpdatePill.waitReason: why a downloaded update is waiting, such as "1 agent is still working". */
export function waitReason(status: UpdateStatus): string {
  const reasons: string[] = []
  const turns = status.activeTurns ?? 0, drafts = status.unsentDrafts ?? 0
  if (turns > 0) reasons.push(turns === 1 ? '1 agent is still working' : `${turns} agents are still working`)
  if (drafts > 0) reasons.push(drafts === 1 ? 'a message is being written' : `${drafts} messages are being written`)
  const reason = reasons.length ? reasons.join(' and ') : 'agents are still working'
  return reason.charAt(0).toUpperCase() + reason.slice(1)
}

function waitEnd(status: UpdateStatus): string {
  const turns = status.activeTurns ?? 0, drafts = status.unsentDrafts ?? 0
  if (drafts > 0 && turns === 0) return `no message has been edited for ${draftWritingMinutes} minutes`
  if (drafts > 0) return `agents finish and no message has been edited for ${draftWritingMinutes} minutes`
  return 'they finish'
}

/** UpdatePill.pillState: the button for the update's phase. */
export function pillState(state: UpdateState, status: UpdateStatus, release: UpdateRelease): PillState {
  const notes = release.notes.trim()
  const released = release.publishedDay ? `, released ${release.publishedDay}` : ''
  const summary = `Playhouse ${release.version}${released}` + (notes ? `\n\n${notes}` : '')
  const base = { prominent: true, busy: false, disabled: false }
  switch (status.phase) {
    case 'waiting':
      return {
        ...base, title: 'Restart to update', disabled: state.working, action: 'restart-now',
        help: `Playhouse ${release.version} is downloaded. ${waitReason(status)}, so Playhouse restarts by itself when ${waitEnd(status)}. Click to restart now; running agents keep working.`
      }
    case 'downloading':
      return {
        ...base, title: `Downloading ${Math.round((status.progress ?? 0) * 100)}%`, prominent: false, busy: true, action: 'cancel',
        help: `Downloading Playhouse ${release.version} in the background. Click to cancel.`
      }
    case 'installing':
      return { ...base, title: 'Updating…', help: `Installing Playhouse ${release.version}. Playhouse restarts when it's done.`, prominent: false, busy: true, disabled: true }
    case 'failed':
      return {
        ...base, title: 'Update failed', prominent: false, disabled: state.working, action: 'update',
        help: `${status.error ?? state.lastError ?? "The update didn't finish."}\n\nClick to try again.`
      }
    case 'ready':
      return {
        ...base, title: 'Restart to update', busy: state.working, disabled: state.working, action: 'update',
        help: `Playhouse ${release.version} is downloaded. Click to restart into it once no agent is running.`
      }
    default:
      return { ...base, title: `Update to ${release.version}`, text: 'Update', help: summary, busy: state.working, disabled: state.working, action: 'update' }
  }
}

/** The title-bar pill's quiet rounded capsule (TitlebarPillChrome): a muted fill of the tint for the offer, a faint wash for status text. */
function chrome(b: TreeBuilder, tint: string, filled: boolean, children: PluginNode[]): PluginNode {
  return b.node('Stack', { axis: 'h', spacing: 5, fill: tint, fillOpacity: filled ? 0.48 : 0.12, cornerRadius: 6, paddingX: 9, height: 21 }, children)
}

/** The update button at the trailing end of the title bar, or nothing when there is nothing to say. */
export function pillTree(b: TreeBuilder, state: UpdateState, notesShown: boolean,
  actions: { run: (action: UpdateAction) => void; showNotes: (shown: boolean) => void }): PluginNode | undefined {
  if (state.notice) return noticeTree(b, state.notice, notesShown, actions)
  const status = state.status, release = status?.available
  if (!status || !release || status.phase === 'development') return undefined
  const pill = pillState(state, status, release)
  return b.keyed('update-pill', 'Button', { testID: 'update-pill', label: pill.title, value: status.phase, help: pill.help, disabled: pill.disabled }, [
    chrome(b, pill.prominent ? 'accent' : 'secondary', pill.prominent, [
      // The spinner is decorative: its own value would replace the button's phase.
      ...(pill.busy ? [b.node('Spinner', { size: 'mini', decorative: true })] : []),
      b.node('Text', { text: pill.text ?? pill.title, size: 12, weight: 'medium', color: pill.prominent ? 'white' : undefined, lineLimit: 1, monospacedDigits: true })
    ])
  ], event => { if (event === 'onPress' && pill.action) actions.run(pill.action) }, ['onPress'])
}

/** What the last install did, until its notice is opened: clicking an installed one shows what's new, a failed one dismisses it. */
function noticeTree(b: TreeBuilder, record: UpdateInstall, notesShown: boolean,
  actions: { run: (action: UpdateAction) => void; showNotes: (shown: boolean) => void }): PluginNode {
  const installed = record.status === 'installed'
  const title = installed ? `Updated to ${record.toVersion}` : "Update didn't install"
  const help = installed
    ? `Playhouse was updated from ${record.fromVersion} to ${record.toVersion}. Click to see what's new.`
    : `${record.message ?? "The update didn't install."} Click to dismiss.`
  const button = b.keyed('update-notice', 'Button', { testID: 'update-notice', label: title, value: record.status, help }, [
    chrome(b, installed ? 'green' : 'orange', false, [
      b.node('Label', { text: title, icon: installed ? 'checkmark.circle.fill' : 'exclamationmark.triangle.fill', size: 12, weight: 'medium', color: installed ? 'green' : 'orange' })
    ])
  ], event => {
    if (event !== 'onPress') return
    if (installed) actions.showNotes(!notesShown)
    else actions.run('dismiss-notice')
  }, ['onPress'])
  const notes = record.notes?.trim() ?? ''
  // ReleaseNotesView: what's new in the version Playhouse just updated to. Closing it is what the
  // notice was for, so it doesn't come back.
  const notesTitle = `What's new in Playhouse ${record.toVersion}`
  return b.keyed('update-notes-popover', 'Popover', {
    isPresented: notesShown && installed, arrowEdge: 'bottom', width: 320, inset: 14, spacing: 8, testID: 'update-notes-popover', label: notesTitle
  }, [
    button,
    b.node('Text', { text: notesTitle, size: 13, weight: 'semibold', testID: 'update-notes-title' }),
    b.node('Scroll', { maxHeight: 240 }, [
      b.node('Text', { text: notes || 'This release has no notes.', size: 12, selectable: true, testID: 'update-notes-body', fillWidth: true })
    ])
  ], event => {
    if (event !== 'onDismiss') return
    actions.showNotes(false)
    actions.run('dismiss-notice')
  }, ['onDismiss'])
}

/** The day and time of the last check, as Date.formatted(date: .abbreviated, time: .shortened) shows it. */
export function checkedAt(iso: string): string {
  const date = new Date(iso)
  const day = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', year: 'numeric' }).format(date)
  const time = new Intl.DateTimeFormat('en-US', { hour: 'numeric', minute: '2-digit' }).format(date)
  return `${day} at ${time}`
}

/** UpdateSettingsSection.summary: what Settings → Updates says under its version row. */
export function settingsSummary(state: UpdateState, status: UpdateStatus): string {
  const error = state.lastError ?? status.error
  if (error) return error
  if (status.available) return `Playhouse ${status.available.version} is available.`
  if (!status.lastCheckedAt) return 'Not checked yet.'
  return `Up to date. Last checked ${checkedAt(status.lastCheckedAt)}.`
}

/** Settings → Updates (UpdateSettingsSection): the version with Check Now, and what the last check found. */
export function settingsTree(b: TreeBuilder, state: UpdateState, run: (action: UpdateAction) => void): PluginNode {
  const status = state.status
  const summary = (text: string, size?: number) => b.node('Text', { text, size, color: 'secondary', testID: 'update-settings-summary', fillWidth: true })
  let rows: PluginNode[]
  if (status?.phase === 'misplaced') {
    rows = [summary('Move Playhouse to Applications to receive updates.')]
  } else if (status && status.phase !== 'development') {
    rows = [
      b.node('Stack', { axis: 'h', fillWidth: true }, [
        b.node('Text', { text: `Playhouse ${status.currentVersion}`, testID: 'update-current-version' }),
        b.node('Spacer'),
        b.node('Button', { style: 'automatic', disabled: state.working, testID: 'update-check-now-button', help: 'Check GitHub for a newer Playhouse release' },
          [b.node('Text', { text: 'Check Now' })], event => { if (event === 'onPress') run('check') }, ['onPress'])
      ]),
      summary(settingsSummary(state, status), 12)
    ]
  } else {
    rows = [summary('This is a development build. It updates from source, not from releases.')]
  }
  return b.node('Stack', { spacing: 8, align: 'leading', fillWidth: true, testID: 'update-settings-section' }, [
    b.node('Text', { text: 'Updates', size: 13, weight: 'semibold' }),
    b.node('Stack', { spacing: 8, align: 'leading', fill: 'secondary', fillOpacity: 0.06, cornerRadius: 8, padding: 12, fillWidth: true }, rows)
  ])
}

/** LinuxUpdateStatusBar.waitingReason. */
function linuxWaitingReason(status: UpdateStatus): string {
  const reasons: string[] = []
  if ((status.activeTurns ?? 0) > 0) reasons.push('active conversations')
  if ((status.unsentDrafts ?? 0) > 0) reasons.push('unsent drafts')
  if (!reasons.length) return 'Waiting to restart'
  return 'Waiting for ' + (reasons.length === 2 ? `${reasons[0]} and ${reasons[1]}` : reasons[0])
}

/**
 * The Linux window's update row under its title bar (LinuxUpdateStatusBar), for a release build:
 * the last error, the install notice, and the phase's buttons, with Check for Updates at hand.
 */
export function statusBarTree(b: TreeBuilder, state: UpdateState, notesShown: boolean,
  actions: { run: (action: UpdateAction) => void; showNotes: (shown: boolean) => void }): PluginNode | undefined {
  const status = state.status
  if (!status || status.channel !== 'stable') return undefined
  const button = (title: string, testID: string, action: () => void, help?: string, disabled = false) =>
    b.node('Button', { testID, label: title, help, disabled }, [b.node('Text', { text: title, size: 12, weight: 'medium' })],
      event => { if (event === 'onPress') action() }, ['onPress'])
  const check = () => button('Check for Updates', 'update-check-now', () => actions.run('check'))
  const restartNowHelp = 'Restart into the update now; running agents keep working.'
  const children: PluginNode[] = [b.node('Spacer')]
  const error = state.lastError ?? status.error
  if (error) children.push(b.node('Text', { text: error, color: 'red', testID: 'update-error' }))
  if (state.notice && status.phase !== 'installing') {
    const record = state.notice
    const installed = record.status === 'installed'
    children.push(button(installed ? record.message ?? `Updated to ${record.toVersion}` : "Update didn't install", 'update-notice', () => {
      if (installed) actions.showNotes(true)
      else actions.run('dismiss-notice')
    }, installed ? 'Show the release notes.' : record.message))
  }
  const release = status.available
  switch (status.phase) {
    case 'installing': children.push(b.node('Text', { text: 'Installing update…', size: 12, testID: 'update-installing' })); break
    case 'waiting':
      children.push(b.node('Text', { text: linuxWaitingReason(status), size: 12, testID: 'update-waiting' }),
        button('Restart Now', 'update-restart-now', () => actions.run('restart-now'), restartNowHelp))
      break
    case 'ready':
      children.push(button('Restart When Idle', 'update-install', () => actions.run('update')),
        button('Restart Now', 'update-restart-now', () => actions.run('restart-now'), restartNowHelp))
      break
    case 'downloading':
      children.push(b.node('Text', { text: `Downloading update… ${Math.floor((status.progress ?? 0) * 100)}%`, size: 12, testID: 'update-progress' }),
        button('Cancel Download', 'update-cancel-download', () => actions.run('cancel')))
      break
    case 'available':
      if (release) {
        const name = release.publishedDay ? `Playhouse ${release.version} was published ${release.publishedDay}.` : `Playhouse ${release.version}`
        const notes = release.notes.trim()
        children.push(button(`Update to ${release.version}`, 'update-action', () => actions.run('update'), notes ? `${name}\n${notes}` : name, state.working))
      }
      children.push(check())
      break
    case 'failed':
      if (release) {
        children.push(button('Update failed', 'update-retry', () => actions.run('update'),
          [error, 'Click to try again.'].filter(Boolean).join('\n'), state.working))
      }
      children.push(check())
      break
    default: children.push(check())
  }
  const bar = b.node('Stack', { axis: 'h', spacing: 6, fillWidth: true, paddingX: 20, paddingY: 8 }, children)
  const record = state.notice
  if (!notesShown || !record) return bar
  const closeNotes = () => { actions.showNotes(false); actions.run('dismiss-notice') }
  return b.keyed('update-release-notes-modal', 'Modal', { isPresented: true, width: 420, testID: 'update-release-notes-modal' }, [
    bar,
    b.node('Stack', { spacing: 14, align: 'leading', testID: 'update-release-notes', fillWidth: true, padding: 20 }, [
      b.node('Text', { text: `What's New in Playhouse ${record.toVersion}`, size: 17, weight: 'bold' }),
      b.node('Text', { text: record.notes ?? '', selectable: true, testID: 'update-release-notes-body', fillWidth: true }),
      button('Close', 'update-close-notes', closeNotes)
    ])
  ], event => { if (event === 'onDismiss') closeNotes() }, ['onDismiss'])
}
