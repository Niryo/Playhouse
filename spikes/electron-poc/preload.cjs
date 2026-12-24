const {contextBridge,ipcRenderer}=require('electron')
contextBridge.exposeInMainWorld('reader',{
  history:id=>ipcRenderer.invoke('history',id),
  painted:()=>ipcRenderer.send('paint'),
  done:stats=>ipcRenderer.send('done',stats)
})
