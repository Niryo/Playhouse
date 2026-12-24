import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../api'

contextBridge.exposeInMainWorld('playhouse', {
  platform: process.platform,
  tasks: () => ipcRenderer.invoke('tasks'),
  newTask: () => ipcRenderer.invoke('new-task'),
  saveDraft: (taskID, prompt) => ipcRenderer.invoke('save-draft', taskID, prompt),
  discardIfEmpty: taskID => ipcRenderer.invoke('discard-if-empty', taskID),
  windowInfo: () => ipcRenderer.invoke('window-info'),
  windowControl: action => ipcRenderer.invoke('window-control', action),
  setMinimumWidth: width => ipcRenderer.invoke('minimum-width', width),
  openCatalog: () => ipcRenderer.invoke('open-catalog'),
  setHighlight: enabled => ipcRenderer.invoke('set-highlight', enabled),
  onCommand(callback) {
    const listener = (_event: unknown, name: unknown) => { if (name === 'settings') callback(name) }
    ipcRenderer.on('command', listener)
    return () => { ipcRenderer.off('command', listener) }
  },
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
