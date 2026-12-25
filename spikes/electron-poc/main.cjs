const {app, BrowserWindow, ipcMain} = require('electron')
const fs = require('node:fs/promises')
let win
app.whenReady().then(() => {
  const start = performance.now()
  win = new BrowserWindow({width:1060,height:820,minWidth:920,backgroundColor:'#14161b',
    webPreferences:{preload:app.getAppPath()+'/out/preload/preload.js', sandbox:true, contextIsolation:true,nodeIntegration:false}})
  win.webContents.setWindowOpenHandler(()=>({action:'deny'}))
  win.webContents.on('will-navigate',e=>e.preventDefault())
  ipcMain.handle('history',(_,id)=>fs.readFile(app.getAppPath()+'/fixtures/'+(id===1?'linux':'conversation')+'.json','utf8'))
  ipcMain.once('paint',()=>console.log('Window creation to frame (ms)',performance.now()-start))
  ipcMain.once('done',(_,stats)=>{
    console.log(stats,app.getAppMetrics().map(m=>[m.type,Math.round(m.memory.workingSetSize/1024)]))
    app.quit()
  })
  win.loadFile('out/renderer/index.html',{query:{bench:String(process.argv.includes('--bench'))}})
})
app.on('window-all-closed',()=>app.quit())
