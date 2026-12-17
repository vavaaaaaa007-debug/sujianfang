// 播放窗口的预加载：只开放收播放命令、回报播放状态这几个口子
const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('pl', {
  onStart: fn => ipcRenderer.on('pl:start', (_e, o) => fn(o)),
  onRect: fn => ipcRenderer.on('pl:rect', (_e, r) => fn(r)),
  onSeek: fn => ipcRenderer.on('pl:seek', (_e, t) => fn(t)),
  onRate: fn => ipcRenderer.on('pl:rate', (_e, r) => fn(r)),
  evt: (type, v) => ipcRenderer.send('pl:evt', type, v),
});
