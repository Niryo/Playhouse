import { BrowserWindow, ipcMain, shell } from 'electron'
import { mkdtemp, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { CPUUsage } from '../usage-types'
import { openOnDesktop } from './gtk-theme'
import type { usageOperations } from './usage'

/**
 * The usage IPC handlers (usage.ts): Token Stats and the raw input sheet's reads, Open in editor,
 * the heatmaps' ceilings, and the daemon's CPU samples, which every window hears (`cpu-usage`) and
 * a window opening later reads once.
 */
export function registerUsageHandlers(operations: ReturnType<typeof usageOperations>, authorize: (event: Electron.IpcMainInvokeEvent) => void) {
  let latest: CPUUsage = {}
  ipcMain.handle('token-stats', (event, taskID, turnID) => {
    authorize(event)
    return operations.tokenStats(taskID, turnID ?? undefined)
  })
  ipcMain.handle('raw-input', (event, query) => { authorize(event); return operations.rawInput(query) })
  ipcMain.handle('raw-input-text', (event, query) => { authorize(event); return operations.rawInputText(query) })
  ipcMain.handle('raw-input-export', (event, query) => { authorize(event); return operations.rawInputExport(query) })
  ipcMain.handle('usage-scales', event => { authorize(event); return operations.usageScales() })
  ipcMain.handle('cpu-usage', event => { authorize(event); return latest })
  // The raw input sheet's Open in editor: the text in a temporary file the system opens, as natively.
  ipcMain.handle('open-text-in-editor', async (event, name, text) => {
    authorize(event)
    if (typeof name !== 'string' || !/^[A-Za-z0-9._-]{1,120}\.(txt|json)$/.test(name)) throw Error('Invalid file name')
    if (typeof text !== 'string' || text.length > 64 * 1024 * 1024) throw Error('Invalid text')
    // A fresh private folder per export, so a later export of the same name can't overwrite it,
    // written asynchronously because the text can be a long transcript.
    const file = join(await mkdtemp(join(tmpdir(), 'playhouse-raw-input-')), name)
    await writeFile(file, text, { mode: 0o600 })
    await openOnDesktop(() => shell.openPath(file))
  })
  void operations.watchCPUUsage(usage => {
    latest = usage
    for (const win of BrowserWindow.getAllWindows()) win.webContents.send('cpu-usage', usage)
  })
}
