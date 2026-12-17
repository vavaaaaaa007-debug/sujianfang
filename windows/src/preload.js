// 预加载脚本：让共用的 index.html 以为自己在 Mac 版的原生壳里
// （window.webkit.messageHandlers.native.postMessage、__NATIVE、__QA_STORE …）
const { contextBridge, ipcRenderer, webUtils } = require('electron');

const init = ipcRenderer.sendSync('init-sync') || { store: '{}', bam: false, win: false };
let store = {};
try { store = JSON.parse(init.store); } catch {}

contextBridge.exposeInMainWorld('webkit', {
  messageHandlers: { native: { postMessage: m => ipcRenderer.send('native', m) } },
});
contextBridge.exposeInMainWorld('__aqr', {
  prompt: (m, d) => ipcRenderer.sendSync('prompt-sync', String(m ?? ''), String(d ?? '')),
  // 剪辑预览画面（make-view.js 用）
  on: (ch, fn) => { if (/^aqr:/.test(ch)) ipcRenderer.on(ch, (_e, ...a) => fn(...a)); },
});

contextBridge.executeInMainWorld({
  func: (store, bam, win) => {
    window.__NATIVE = true;
    window.__BAM = bam;
    window.__QA_STORE = store;
    window.__WIN = win;
    window.prompt = (m, d) => window.__aqr.prompt(m, d);
    if (!win) return;
    // Windows：⌘ 当 Ctrl 用（网页里判断 metaKey 的地方都能用 Ctrl 按）
    for (const C of [KeyboardEvent, MouseEvent]) {
      Object.defineProperty(C.prototype, 'metaKey', { get() { return this.ctrlKey; }, configurable: true });
    }
    // 界面上的 Mac 按键符号、说法换成 Windows 的
    const KB = { '⌘': 'Ctrl', '⇧': 'Shift', '⌥': 'Alt' };
    const fix = s => s
      .replace(/<kbd>([⌘⇧⌥])<\/kbd>/g, (_, c) => '<kbd>' + KB[c] + '</kbd>')
      .replace(/([⌘⇧⌥])(?=[^\s<])/g, (_, c) => KB[c] + '+')
      .replace(/[⌘⇧⌥]/g, c => KB[c])
      .replace(/废纸篓/g, '回收站').replace(/访达/g, '资源管理器')
      .replace(/右键「放回原处」/g, '里还原');
    const RX = /[⌘⇧⌥]|废纸篓|访达/;
    const ATTRS = ['data-tip', 'title', 'placeholder', 'aria-label'];
    const fixNode = n => {
      if (n.nodeType === 3) { if (RX.test(n.data)) n.data = fix(n.data); return; }
      if (n.nodeType !== 1) return;
      for (const a of ATTRS) { const v = n.getAttribute(a); if (v && RX.test(v)) n.setAttribute(a, fix(v)); }
      const w = document.createTreeWalker(n, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
      while (w.nextNode()) {
        const x = w.currentNode;
        if (x.nodeType === 3) { if (RX.test(x.data)) x.data = fix(x.data); }
        else for (const a of ATTRS) { const v = x.getAttribute(a); if (v && RX.test(v)) x.setAttribute(a, fix(v)); }
      }
    };
    new MutationObserver(ms => {
      for (const m of ms) {
        if (m.type === 'characterData') fixNode(m.target);
        else if (m.type === 'attributes') fixNode(m.target);
        else m.addedNodes.forEach(fixNode);
      }
    }).observe(document, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRS });
    document.addEventListener('DOMContentLoaded', () => fixNode(document.body));
  },
  args: [store, !!init.bam, !!init.win],
});

// ---------- 把视频 / 文件夹拖进窗口 ----------
// 和 Mac 版一样：拖进来的是文件就由软件处理，网页自己的拖动（时间线上拖片段）不受影响
const hasFiles = e => !!e.dataTransfer && Array.from(e.dataTransfer.types || []).includes('Files');
const hint = on => contextBridge.executeInMainWorld({ func: on => { window.dropHint && window.dropHint(on); }, args: [on] });
let hover = false, hoverT = null;
const setHover = on => { if (on !== hover) { hover = on; hint(on); } };
window.addEventListener('dragover', e => {
  if (!hasFiles(e)) return;
  e.preventDefault(); e.stopPropagation();
  e.dataTransfer.dropEffect = 'copy';
  setHover(true);
  clearTimeout(hoverT); hoverT = setTimeout(() => setHover(false), 250);
}, true);
window.addEventListener('dragenter', e => { if (hasFiles(e)) { e.preventDefault(); e.stopPropagation(); } }, true);
window.addEventListener('drop', e => {
  if (!hasFiles(e)) return;
  e.preventDefault(); e.stopPropagation();
  clearTimeout(hoverT); setHover(false);
  const paths = Array.from(e.dataTransfer.files || []).map(f => { try { return webUtils.getPathForFile(f); } catch { return ''; } }).filter(Boolean);
  if (paths.length) ipcRenderer.send('drop', paths);
}, true);
