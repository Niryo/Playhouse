import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../api'

contextBridge.exposeInMainWorld('playhouse', {
  platform: process.platform,
  create: (title, prompt) => ipcRenderer.invoke('create', title, prompt),
  tasks: () => ipcRenderer.invoke('tasks'),
  settings: () => ipcRenderer.invoke('settings'),
  onChange(callback) {
    const listener = () => callback()
    ipcRenderer.on('changed', listener)
    return () => { ipcRenderer.off('changed', listener) }
  },
  symbol: name => ipcRenderer.invoke('symbol', name),
  renderCatalog: (page, events) => ipcRenderer.invoke('render-catalog', page, events),
  highlight: () => ipcRenderer.invoke('highlight'),
  onSelectAll(callback) {
    const listener = () => callback()
    ipcRenderer.on('select-all', listener)
    return () => { ipcRenderer.off('select-all', listener) }
  },
  onHighlight(callback) {
    const listener = (_event: unknown, enabled: unknown) => callback(enabled === true)
    ipcRenderer.on('highlight', listener)
    return () => { ipcRenderer.off('highlight', listener) }
  }
} satisfies Bridge)
