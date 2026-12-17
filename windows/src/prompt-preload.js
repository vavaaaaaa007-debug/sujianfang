const { contextBridge, ipcRenderer } = require('electron');
contextBridge.exposeInMainWorld('answer', v => ipcRenderer.send('prompt-answer', v));
