import { contextBridge, ipcRenderer } from 'electron'
import type { Bridge } from '../api'

contextBridge.exposeInMainWorld('playhouse', {
  create: (title, prompt) => ipcRenderer.invoke('create', title, prompt),
  tasks: () => ipcRenderer.invoke('tasks'),
  onChange(callback) {
    const listener = () => callback()
    ipcRenderer.on('changed', listener)
    return () => { ipcRenderer.off('changed', listener) }
  }
} satisfies Bridge)
