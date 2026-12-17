// 合成窗口的预加载：只开放和主程序说话的几个口子
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('eng', {
  onCmd: fn => ipcRenderer.on('eng:cmd', (_e, id, cmd, body, km) => fn(id, cmd, body, km)),
  onClear: fn => ipcRenderer.on('eng:clear', () => fn()),
  done: (id, err, val) => ipcRenderer.send('eng:done', id, err, val),
  svc: (name, args) => ipcRenderer.invoke('eng:svc', name, args),
});
