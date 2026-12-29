/**
 * The system's file panels (dialog.showOpenDialog), driven as a person does and as the native cases
 * do: the path is typed into the panel's own location field and its button confirms. On macOS that
 * is Go to Folder in the open panel's sheet, through the Accessibility API; on Linux the GTK dialog's
 * location field, through xdotool. Both need the app in front, so a case using them carries the
 * app-focus annotation.
 */
import { expect, type ElectronApplication } from '@playwright/test'
import { spawnSync } from 'node:child_process'
import { statSync } from 'node:fs'
import { basename, dirname } from 'node:path'
import { appPID, bringToFront, sheetCount, systemUI } from './screen'
import { activateWindow, pressKey, windowTitled } from './x11'

export type SystemPanel = { title: string; confirm: string }
export const folderPanel: SystemPanel = { title: 'Suggestions from', confirm: 'Use This Folder' }
export const attachPanel: SystemPanel = { title: 'Attach files', confirm: 'Attach' }

const mac = process.platform === 'darwin'
const pause = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

/** The GTK dialog's window, found by its title. */
const dialogWindow = (panel: SystemPanel) => windowTitled(panel.title)

const isOpen = (pid: number, panel: SystemPanel) => mac ? sheetCount(pid) > 0 : dialogWindow(panel) !== ''

/** Runs `open` (a click on the button that opens the panel) and waits for the panel. */
async function openPanel(app: ElectronApplication, panel: SystemPanel, open: () => Promise<unknown>): Promise<number> {
  const pid = await appPID(app)
  await bringToFront(app)
  await open()
  await expect.poll(() => isOpen(pid, panel), { timeout: 10_000, message: `The ${panel.title} panel opens.` }).toBe(true)
  if (mac) expect(sheetCount(pid), 'One panel opens over the window.').toBe(1)
  return pid
}

const expectClosed = (pid: number, panel: SystemPanel) =>
  expect.poll(() => isOpen(pid, panel), { timeout: 10_000, message: `The ${panel.title} panel closes.` }).toBe(false)

/** Opens the panel, goes to `path` and confirms with the panel's button. */
export async function chooseInPanel(app: ElectronApplication, panel: SystemPanel, path: string, open: () => Promise<unknown>) {
  const pid = await openPanel(app, panel, open)
  if (!mac) {
    activateWindow(dialogWindow(panel))
    // Pasted, since the location field's completion swallows typed keys.
    const copied = spawnSync('xclip', ['-selection', 'clipboard', '-i'], { input: path, timeout: 10_000, stdio: ['pipe', 'ignore', 'ignore'] })
    if (copied.status !== 0) throw Error('xclip could not copy the path.')
    pressKey('ctrl+l')
    await pause(300)
    pressKey('ctrl+a', 'ctrl+v')
    await pause(1_000)
    // The Open button by its mnemonic: Return cancels Electron's GTK dialog, whose default button it is.
    pressKey('alt+o')
    return expectClosed(pid, panel)
  }
  const goToFolderOpen = () => systemUI<number>('panel-sheets', pid) > 0
  // A panel that has just opened may not be key yet and drops the shortcut, so press it again.
  for (let attempt = 0; attempt < 3 && !goToFolderOpen(); attempt++) {
    systemUI('go-to-folder', pid)
    for (let waited = 0; waited < 3_000 && !goToFolderOpen(); waited += 300) await pause(300)
  }
  expect(goToFolderOpen(), 'Go to Folder opens in the system panel.').toBe(true)
  systemUI('type-path', pid, path)
  const folder = basename(statSync(path).isDirectory() ? path : dirname(path))
  await expect.poll(() => isOpen(pid, panel) ? systemUI<string>('panel-location', pid) : folder,
    { timeout: 10_000, message: `The panel goes to ${folder}.` }).toContain(folder)
  // Confirming in Go to Folder can already have picked the file and closed the panel.
  if (isOpen(pid, panel)) {
    await expect.poll(() => systemUI<boolean>('panel-confirm', pid, panel.confirm), { timeout: 10_000, message: `The panel confirms with ${panel.confirm}.` }).toBe(true)
  }
  await expectClosed(pid, panel)
}

/**
 * Opens the panel, lets `shown` read it from the screen, and dismisses it with its Cancel button
 * (Escape in the GTK dialog).
 */
export async function cancelPanel(app: ElectronApplication, panel: SystemPanel, open: () => Promise<unknown>, shown?: () => Promise<unknown>) {
  const pid = await openPanel(app, panel, open)
  await shown?.()
  if (mac) {
    await expect.poll(() => systemUI<boolean>('panel-confirm', pid, 'Cancel'), { timeout: 5_000, message: `The ${panel.title} panel cancels.` }).toBe(true)
  }
  else {
    activateWindow(dialogWindow(panel))
    pressKey('Escape')
  }
  await expectClosed(pid, panel)
}
