// 速剪坊 · Windows 版主程序（对应 Mac 版 main.swift）
// 界面和 Mac 版共用同一份 app/index.html；这里提供网页要用的「原生」功能。
const { app, BrowserWindow, ipcMain, dialog, Menu, shell, clipboard, session, protocol } = require('electron');
const path = require('path');
const fs = require('fs');
const { pathToFileURL, fileURLToPath } = require('url');

// 合成窗口读视频用的地址（能拖进度、画到画布上不算「跨域」）
protocol.registerSchemesAsPrivileged([{ scheme: 'aqrm', privileges: { standard: true, secure: true, stream: true, supportFetchAPI: true, corsEnabled: true } }]);

app.setName('动画快审');   // 软件改名为「速剪坊」，但存数据的文件夹沿用旧名，以前的设置和数据才找得到
// 开发时（没打包）用单独的数据文件夹，不碰正式数据
if (!app.isPackaged) app.setPath('userData', path.join(app.getPath('appData'), '动画快审-开发测试'));

const { S, Keys } = require('./settings');

const IS_WIN = process.platform === 'win32';
const APP_DIR = path.join(__dirname, '..', 'app');
const PAGE = path.join(APP_DIR, 'index.html');
const VIDEO_EXTS = new Set(['mp4', 'mov', 'm4v', 'webm']);

const ext = p => path.extname(p).slice(1).toLowerCase();
const toURL = p => pathToFileURL(p).href;
const fromURL = u => { try { const x = new URL(u); return x.protocol === 'file:' ? fileURLToPath(x) : null; } catch { return null; } };
const exists = p => { try { fs.accessSync(p); return true; } catch { return false; } };
const isDir = p => { try { return fs.statSync(p).isDirectory(); } catch { return false; } };

// 所有模块共用的状态和工具
const ctx = {
  win: null,
  pageReady: false,
  pendingPaths: [],
  roots: [],
  knownURLs: new Set(),
  knownBg: new Set(),
  storeFile: () => path.join(app.getPath('userData'), 'state.json'),
  dataDir: () => app.getPath('userData'),
  js(code) { if (ctx.win && !ctx.win.isDestroyed()) ctx.win.webContents.executeJavaScript(code, true).catch(() => {}); },
  toast(msg, ms = 3500) { ctx.js(`window.toast&&toast(${JSON.stringify(String(msg))},${ms | 0})`); },
  reply(fn, obj) { if (/^[A-Za-z_]\w*$/.test(fn)) ctx.js(`window.${fn}&&${fn}(${JSON.stringify(obj)})`); },
  toURL, fromURL, exists, isDir, ext, IS_WIN, APP_DIR, S, Keys,
  trashWord: IS_WIN ? '回收站' : '废纸篓',
};
module.exports = ctx;

// ---------- 打开文件夹 / 视频 ----------
function fileItem(full, shown) {
  let st; try { st = fs.statSync(full); } catch { return null; }
  return { name: path.basename(full), path: shown, url: toURL(full), size: st.size, mtime: st.mtimeMs / 1000 };
}

function scan(root) {
  const out = [];
  const rootName = path.basename(root);
  const walk = (dir, rel) => {
    let ents; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      if (e.name.startsWith('.')) continue;
      const full = path.join(dir, e.name);
      const r = rel ? rel + '/' + e.name : e.name;
      if (e.isDirectory()) walk(full, r);
      else if (e.isFile() && VIDEO_EXTS.has(ext(e.name))) { const it = fileItem(full, rootName + '/' + r); if (it) out.push(it); }
    }
  };
  walk(root, '');
  return out;
}

// 版本后缀（和网页里的规则一致）：72-1_v2 / 72-1 (1) / 72-1_副本 → 72-1
const VER_SUFFIX = /(?:[_\-\s.]*(?:v|ver|版本?)\s*\d+|\s*[（(]\d+[)）]|[_\-\s.]*(?:副本|拷贝|copy|new|重做|重生成|修改|改)\d*)+$/i;
function baseOf(name) { const b = name.slice(0, name.length - path.extname(name).length); const s = b.replace(VER_SUFFIX, ''); return s || b; }
ctx.baseOf = baseOf;

function collect(paths) {
  const files = [], seen = new Set();
  const add = f => { if (f && !seen.has(f.url)) { seen.add(f.url); files.push(f); } };
  for (const p of paths) {
    if (!exists(p)) continue;
    if (isDir(p)) scan(p).forEach(add);
    else if (VIDEO_EXTS.has(ext(p))) add(fileItem(p, path.basename(path.dirname(p)) + '/' + path.basename(p)));
  }
  // 直接拖进来的是一个个视频时：同一文件夹里它们的新版本（_v2、(1)…）也一起带上
  const bases = new Map();
  for (const p of paths) {
    if (isDir(p) || !VIDEO_EXTS.has(ext(p))) continue;
    const d = path.dirname(p);
    if (!bases.has(d)) bases.set(d, new Set());
    bases.get(d).add(baseOf(path.basename(p)));
  }
  for (const [d, bs] of bases) {
    let names; try { names = fs.readdirSync(d); } catch { continue; }
    for (const n of names) {
      if (n.startsWith('.') || !VIDEO_EXTS.has(ext(n)) || !bs.has(baseOf(n))) continue;
      add(fileItem(path.join(d, n), path.basename(d) + '/' + n));
    }
  }
  return files;
}

const sig = files => files.map(f => `${f.url}|${f.size}|${f.mtime}`).sort().join('\n');
let lastSig = '', candSig = null, watchTimer = null, scanning = false;

function load(paths) {
  if (!ctx.pageReady) { ctx.pendingPaths.push(...paths); return; }
  const files = collect(paths);
  if (!files.length) { ctx.toast('拖进来的内容里没有视频（mp4 / mov / m4v / webm）'); return; }
  ctx.roots = paths.slice();
  S.set('lastRoots', paths);
  const pr = new Set(S.strings('projRoots')); paths.forEach(p => pr.add(p)); S.set('projRoots', [...pr]);
  lastSig = sig(files); candSig = null;
  ctx.knownURLs = new Set(files.map(f => f.url));
  startWatching();
  ctx.js(`nativeOpened(${JSON.stringify({ files, roots: paths })})`);
  if (ctx.win) { if (ctx.win.isMinimized()) ctx.win.restore(); ctx.win.focus(); }
}
ctx.load = load;

function startWatching() { if (!watchTimer) watchTimer = setInterval(() => poll(false), 2000); }

// 每 2 秒扫一次；文件大小连续两次不变（写完了）才更新到界面上
function poll(force) {
  if (!ctx.roots.length || scanning || !ctx.pageReady) return;
  scanning = true;
  const r = ctx.roots;
  setImmediate(() => {
    let files = [];
    try { files = collect(r).filter(f => f.size > 0); } finally { scanning = false; }
    const s = sig(files);
    if (ctx.roots !== r || s === lastSig) { candSig = null; return; }
    if (!force && s !== candSig) { candSig = s; return; }
    lastSig = s; candSig = null;
    ctx.knownURLs = new Set(files.map(f => f.url));
    ctx.js(`nativeRefresh(${JSON.stringify({ files })})`);
  });
}
ctx.poll = poll;

async function openFolder() {
  const r = await dialog.showOpenDialog(ctx.win, { properties: ['openDirectory'], buttonLabel: '打开', title: '选择要审核的视频文件夹（可包含各系列的子文件夹）' });
  if (!r.canceled && r.filePaths[0]) load([r.filePaths[0]]);
}

// ---------- 删除（移到回收站） ----------
let trashBusy = false;
async function trash(body) {
  const urls = (Array.isArray(body.items) ? body.items : []).map(i => i && i.url).filter(u => typeof u === 'string' && ctx.knownURLs.has(u));
  const ps = urls.map(fromURL).filter(Boolean);
  if (!ps.length || trashBusy) return;
  trashBusy = true;
  const ok = [], failed = []; let lastErr = '';
  for (const p of ps) { try { await shell.trashItem(p); ok.push(p); } catch (e) { failed.push(path.basename(p)); lastErr = e.message; } }
  const tw = ctx.trashWord;
  let msg = ok.length === 0 ? '没删掉' : (ok.length === 1 && ps.length === 1 ? `已把 ${path.basename(ps[0])} 移到${tw}` : `已移到${tw} ${ok.length} 条`) + `（删错了可在${tw}里还原）`;
  if (failed.length) msg += (ok.length === 0 ? '：' : `，${failed.length} 条没删掉：`) + failed.join('、');
  if (!ok.length && lastErr) msg += `（${lastErr}）`;
  ctx.toast(msg, 3500);
  poll(true);
  trashBusy = false;
}

// ---------- 保存审片结果 CSV ----------
async function saveCSV(name, text) {
  const r = await dialog.showSaveDialog(ctx.win, { defaultPath: name });
  if (r.canceled || !r.filePath) return;
  try { fs.writeFileSync(r.filePath, text, 'utf8'); ctx.toast('已保存：' + path.basename(r.filePath), 1800); }
  catch (e) { dialog.showMessageBox(ctx.win, { type: 'error', message: '保存失败', detail: e.message }); }
}

// ---------- 导入达芬奇 ----------
function luaString(s) {
  let out = '"';
  for (const b of Buffer.from(String(s), 'utf8')) {
    const c = String.fromCharCode(b);
    if ((b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || ' /._-:()'.includes(c)) out += c;
    else out += '\\' + String(b).padStart(3, '0');
  }
  return out + '"';
}

function resolveScriptDir() {
  if (IS_WIN) return path.join(process.env.APPDATA || app.getPath('appData'), 'Blackmagic Design', 'DaVinci Resolve', 'Support', 'Fusion', 'Scripts', 'Utility');
  return path.join(app.getPath('home'), 'Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility');
}
// 达芬奇脚本读数据的位置（Windows 只能用英文路径）
function resolveDataFile() {
  if (IS_WIN) return path.join(process.env.APPDATA || app.getPath('appData'), 'AnimQuickReview', 'resolve-import.lua');
  return path.join(app.getPath('appData'), '动画快审', '达芬奇导入.lua');
}
function resolveApp() {
  if (IS_WIN) {
    const c = [path.join(process.env.ProgramFiles || 'C:\\Program Files', 'Blackmagic Design', 'DaVinci Resolve', 'Resolve.exe')];
    return c.find(exists) || null;
  }
  const p = '/Applications/DaVinci Resolve/DaVinci Resolve.app';
  return exists(p) ? p : null;
}

function installResolveScript() {
  try {
    const src = path.join(APP_DIR, '速剪坊导入.lua');
    const dir = resolveScriptDir();
    fs.mkdirSync(dir, { recursive: true });
    const dst = path.join(dir, '速剪坊导入.lua');
    // 改名前装过的旧脚本「动画快审导入」：确认是本软件装的，就删掉，免得达芬奇菜单里出现两个
    const old = path.join(dir, '动画快审导入.lua');
    try { if (fs.readFileSync(old, 'utf8').startsWith('-- 动画快审导入')) fs.unlinkSync(old); } catch {}
    const a = fs.readFileSync(src);
    if (exists(dst) && a.equals(fs.readFileSync(dst))) return true;
    fs.writeFileSync(dst, a);
    return true;
  } catch { return false; }
}

async function exportResolve(body) {
  const series = Array.isArray(body.series) ? body.series : null;
  if (!series) return;
  const note = typeof body.note === 'string' ? body.note : '';
  const q = luaString;
  const d = new Date(), pad = n => String(n).padStart(2, '0');
  let lua = `-- 由「速剪坊」生成，供达芬奇脚本「速剪坊导入」读取\nreturn {\n  created = ${q(`${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`)},\n  series = {\n`;
  let nSeries = 0, nClips = 0; const missing = [];
  const probe = require('./media').probe;
  for (const s of series) {
    const name = typeof s.name === 'string' ? s.name : '未命名';
    const paths = []; let w = 0, h = 0;
    for (const u of Array.isArray(s.clips) ? s.clips : []) {
      const p = typeof u === 'string' && ctx.knownURLs.has(u) ? fromURL(u) : null;
      if (!p || !exists(p)) { missing.push(p ? path.basename(p) : String(u).split('/').pop()); continue; }
      paths.push(p);
      if (!w) { const i = await probe(p).catch(() => null); if (i && i.w) { w = i.w; h = i.h; } }
    }
    if (!paths.length) continue;
    nSeries++; nClips += paths.length;
    lua += `    { name = ${q(name)}, width = ${w}, height = ${h}, clips = {\n` + paths.map(p => `      ${q(p)},`).join('\n') + '\n    } },\n';
  }
  lua += '  },\n}\n';
  try {
    const f = resolveDataFile();
    fs.mkdirSync(path.dirname(f), { recursive: true });
    fs.writeFileSync(f, lua, 'utf8');
  } catch (e) { dialog.showMessageBox(ctx.win, { type: 'error', message: '准备导入失败', detail: e.message }); return; }
  const installed = installResolveScript();
  const menu = IS_WIN ? '工作区 → 脚本 → 速剪坊导入' : '工作区 → 脚本 → 速剪坊导入';
  let info = `到达芬奇里：\n1. 先打开要放进去的时间线\n2. 点 ${menu}\n\n视频会按系列、按序号接到这条时间线的末尾，素材放进和时间线同名的素材箱。同一批只会导入一次，不会重复。\n\n如果菜单里还没有「速剪坊导入」，重启一次达芬奇即可。`;
  if (!installed) info += '\n\n⚠️ 脚本自动安装失败，请联系维护的人。';
  if (missing.length) info += '\n\n找不到文件（已跳过）：' + missing.join('、');
  if (note) info += '\n\n' + note;
  const r = await dialog.showMessageBox(ctx.win, { message: `已准备好：${nSeries} 个系列，${nClips} 条通过的视频`, detail: info, buttons: ['打开达芬奇', '好'], defaultId: 0, cancelId: 1 });
  if (r.response === 0) { const a = resolveApp(); if (a) shell.openPath(a); else ctx.toast('没找到达芬奇，请自己打开'); }
}

// ---------- 网页消息 ----------
const handlers = {
  open: () => openFolder(),
  openPaths: b => {
    const ok = new Set(S.strings('projRoots'));
    const ps = (Array.isArray(b.paths) ? b.paths : []).filter(p => typeof p === 'string' && ok.has(p) && exists(p));
    if (!ps.length) ctx.toast('找不到这个项目的文件夹了，可能被移动、改名或删除'); else load(ps);
  },
  save: b => saveCSV(typeof b.name === 'string' ? path.basename(b.name) : '审片结果.csv', typeof b.text === 'string' ? b.text : ''),
  store: b => { if (typeof b.data === 'string') { const f = ctx.storeFile(); fs.writeFileSync(f + '.tmp', b.data, 'utf8'); fs.renameSync(f + '.tmp', f); } },
  resolve: b => exportResolve(b),
  trash: b => trash(b),
  copy: b => { if (typeof b.text === 'string') clipboard.writeText(b.text); },
  clearCache: () => require('./cache').clearCache(),
  regen: b => require('./regen').regen(b),
  prompt: b => require('./regen').promptFor(b),
};

ipcMain.on('native', (e, body) => {
  if (!ctx.win || e.sender !== ctx.win.webContents) return;   // 只认主窗口发来的
  if (!body || typeof body !== 'object' || typeof body.cmd !== 'string') return;
  const cmd = body.cmd;
  try {
    if (cmd.startsWith('mk')) { require('./make').handle(cmd, body); return; }
    const h = handlers[cmd];
    if (h) Promise.resolve(h(body)).catch(err => { console.error(cmd, err); ctx.toast('出错了：' + err.message); });
  } catch (err) { console.error(cmd, err); ctx.toast('出错了：' + err.message); }
});

// 拖进窗口的文件（预加载脚本拿到路径后发过来）
ipcMain.on('drop', (e, paths) => {
  if (!ctx.win || e.sender !== ctx.win.webContents || !Array.isArray(paths)) return;
  const ps = paths.filter(p => typeof p === 'string' && p && exists(p));
  if (!ps.length) return;
  if (require('./make').dropToPool()) require('./make').poolProcess(ps); else load(ps);
});

// 页面一打开就要的东西：保存的审片进度、有没有火狐多账号管理器
ipcMain.on('init-sync', e => {
  if (!ctx.win || e.sender !== ctx.win.webContents) { e.returnValue = null; return; }
  e.returnValue = { store: readStore(), bam: require('./regen').hasBam(), win: IS_WIN };
});

const promptWaiters = new Map();
ipcMain.on('prompt-answer', (e, v) => { const f = promptWaiters.get(e.sender.id); if (f) { promptWaiters.delete(e.sender.id); f(v); } });

// 网页里的 prompt()：弹一个带输入框的小窗（同步返回）
ipcMain.on('prompt-sync', (e, msg, def) => {
  if (!ctx.win || e.sender !== ctx.win.webContents) { e.returnValue = null; return; }
  const pw = new BrowserWindow({
    parent: ctx.win, modal: true, width: 420, height: 170, resizable: false, minimizable: false, maximizable: false,
    title: '速剪坊', autoHideMenuBar: true, show: false, backgroundColor: '#1e1f22',
    webPreferences: { preload: path.join(__dirname, 'prompt-preload.js'), contextIsolation: true, sandbox: true },
  });
  let done = false;
  const finish = v => { if (done) return; done = true; e.returnValue = v; if (!pw.isDestroyed()) pw.destroy(); };
  promptWaiters.set(pw.webContents.id, v => finish(typeof v === 'string' ? v : null));
  pw.on('closed', () => promptWaiters.delete(pw.webContents?.id));
  pw.on('closed', () => finish(null));
  pw.loadFile(path.join(__dirname, 'prompt.html'), { query: { m: String(msg ?? ''), d: String(def ?? '') } });
  pw.once('ready-to-show', () => pw.show());
});

// ---------- 菜单 ----------
function buildMenu() {
  const tpl = [
    ...(IS_WIN ? [] : [{ label: app.name, submenu: [{ label: '清理缓存…', click: () => require('./cache').clearCache() }, { type: 'separator' }, { role: 'quit', label: '退出 速剪坊' }] }]),
    { label: '文件', submenu: [
      { label: '打开视频文件夹…', accelerator: 'CmdOrCtrl+O', click: () => openFolder() },
      ...(IS_WIN ? [{ label: '清理缓存…', click: () => require('./cache').clearCache() }] : []),
      { type: 'separator' },
      IS_WIN ? { role: 'quit', label: '退出' } : { role: 'close', label: '关闭窗口' },
    ] },
    { label: '编辑', submenu: [
      { label: '撤销', accelerator: 'CmdOrCtrl+Z', click: () => ctx.js('window.appUndo&&appUndo()') },
      { role: 'cut', label: '剪切' }, { role: 'copy', label: '拷贝' }, { role: 'paste', label: '粘贴' }, { role: 'selectAll', label: '全选' },
    ] },
    { label: '窗口', submenu: [
      { role: 'minimize', label: '最小化' },
      { role: 'togglefullscreen', label: '全屏', accelerator: IS_WIN ? 'F11' : 'Ctrl+Cmd+F' },
      { type: 'separator' },
      { role: 'toggleDevTools', label: '开发者工具', visible: !app.isPackaged },
    ] },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(tpl));
}

// ---------- 窗口 ----------
function readStore() {
  try { const s = fs.readFileSync(ctx.storeFile(), 'utf8'); const o = JSON.parse(s); if (o && typeof o === 'object' && !Array.isArray(o)) return s; } catch {}
  return '{}';
}

function createWindow() {
  const b = S.get('winBounds', null);
  const win = new BrowserWindow({
    width: b?.width || 1440, height: b?.height || 900, x: b?.x, y: b?.y,
    minWidth: 1000, minHeight: 640, title: '速剪坊', backgroundColor: '#17181b', show: false,
    autoHideMenuBar: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true, sandbox: true, nodeIntegration: false, spellcheck: false,   // 沙盒：网页和预加载脚本都碰不到 Node
    },
  });
  ctx.win = win;
  if (IS_WIN) win.setMenuBarVisibility(false);   // 不显示菜单栏（快捷键照样能用；按 Alt 也不会弹出来挡住 ⌥ 快捷键）
  if (b?.max) win.maximize();
  win.once('ready-to-show', () => win.show());
  const saveBounds = () => { if (!win.isDestroyed() && !win.isMinimized()) S.set('winBounds', { ...win.getNormalBounds(), max: win.isMaximized() }); };
  win.on('close', saveBounds);

  // 只允许停留在软件自带的 index.html，不跳转、不开新窗口
  win.webContents.on('will-navigate', (e, url) => { if (fromURL(url) !== PAGE) e.preventDefault(); });
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('did-finish-load', () => {
    ctx.pageReady = true;
    require('./regen').startRegenWatch();
    if (ctx.pendingPaths.length) { const p = ctx.pendingPaths; ctx.pendingPaths = []; load(p); }
    else { const last = S.strings('lastRoots').filter(exists); if (last.length) load(last); }
  });
  win.on('closed', () => { ctx.win = null; ctx.pageReady = false; });
  win.loadFile(PAGE);
}

// 命令行带进来的文件（「打开方式」/ 拖到图标上）
const argPaths = argv => argv.slice(1).filter(a => !a.startsWith('-') && a !== '.' && exists(a) && path.resolve(a) !== path.resolve(__dirname, '..'));

if (!app.requestSingleInstanceLock()) { app.quit(); }
else {
  app.on('second-instance', (_e, argv) => { const ps = argPaths(argv); if (ps.length) load(ps); else if (ctx.win) { ctx.win.restore(); ctx.win.focus(); } });
  app.on('open-file', (e, p) => { e.preventDefault(); load([p]); });
  app.whenReady().then(() => {
    // 网页不需要摄像头、麦克风、定位等任何权限
    session.defaultSession.setPermissionRequestHandler((_wc, _perm, cb) => cb(false));
    require('./engine-host').registerProtocol();
    buildMenu();
    createWindow();
    const ps = argPaths(process.argv); if (ps.length) ctx.pendingPaths.push(...ps);
  });
  app.on('window-all-closed', () => app.quit());
}
