// 「重生」：把不通过的视频打回「火狐多账号管理器」重新生成（对应 Mac 版 Regen.swift）
// 生成好后把新视频挪回原视频所在的文件夹，命名为 原名_v2.mp4（已有就 _v3 …）。
const fs = require('fs');
const os = require('os');
const path = require('path');
const { dialog } = require('electron');
const ctx = require('./main');

// ---------- 火狐多账号管理器的本机接口 ----------
function endpoint() {
  try {
    const d = JSON.parse(fs.readFileSync(path.join(os.homedir(), '.flowbrowser', 'ai-endpoint.json'), 'utf8'));
    if (!d || typeof d.token !== 'string' || !d.token) return null;
    const port = Number.isInteger(d.port) ? d.port : 19774;
    const u = new URL(typeof d.url === 'string' ? d.url : `http://127.0.0.1:${port}`);
    // 只接受本机地址，密钥不会发到别处
    if (u.protocol !== 'http:' || !['127.0.0.1', 'localhost', '[::1]', '::1'].includes(u.hostname)) return null;
    return { base: u, token: d.token };
  } catch { return null; }
}

async function call(method, p, body, timeout = 45) {
  const ep = endpoint();
  if (!ep) throw new Error('找不到火狐多账号管理器的连接信息，请先打开一次「火狐多账号管理器」。');
  const url = new URL(p, ep.base);
  const ac = new AbortController(); const t = setTimeout(() => ac.abort(), timeout * 1000);
  let res;
  try {
    res = await fetch(url, {
      method, signal: ac.signal, redirect: 'error',
      headers: { Accept: 'application/json', Authorization: 'Bearer ' + ep.token, ...(body ? { 'Content-Type': 'application/json; charset=utf-8' } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
  } catch (e) {
    if (e.name === 'AbortError') throw new Error('火狐多账号管理器 did not respond in time');
    throw new Error('连不上「火狐多账号管理器」，请先把它打开。');
  } finally { clearTimeout(t); }
  let obj = {}; try { obj = await res.json(); } catch {}
  if (!obj || typeof obj !== 'object') obj = {};
  if (res.status >= 400 || obj.ok === false) {
    throw new Error(res.status === 401 ? '火狐多账号管理器拒绝连接（密钥不对），请重启它再试。' : (typeof obj.error === 'string' ? obj.error : `接口返回错误 ${res.status}`));
  }
  return obj;
}

function zhError(s) {
  s = String(s || '');
  if (s.includes('did not respond in time') || s.includes('unlocked')) return '火狐多账号管理器没有及时响应：可能正忙，或者处于锁定状态。请确认它开着、已经解锁，等一会儿再试。';
  if (!/\p{Script=Han}/u.test(s)) return '火狐多账号管理器返回：' + s;
  return s;
}

const num = v => { const n = typeof v === 'number' ? v : parseFloat(v); return Number.isFinite(n) ? n : 0; };
const regenFile = () => path.join(ctx.dataDir(), 'regen.json');
function loadRegen() { try { const o = JSON.parse(fs.readFileSync(regenFile(), 'utf8')); if (o && typeof o === 'object') return o; } catch {} return { pending: [], map: {} }; }
function saveRegen(o) { fs.writeFileSync(regenFile(), JSON.stringify(o, null, 2)); }

/** 本地视频 → 火狐里的任务：先按完整路径；挪过位置的按「文件名 + 下载时间（修改时间）」唯一匹配 */
function matchTask(file, tasks, map) {
  if (map[file]) return map[file];
  const same = (a, b) => ctx.IS_WIN ? path.resolve(a).toLowerCase() === path.resolve(b).toLowerCase() : a === b;
  const t = tasks.find(t => typeof t.localFile === 'string' && same(t.localFile, file));
  if (t && t.id) return t.id;
  let mt; try { mt = fs.statSync(file).mtimeMs / 1000; } catch { return null; }
  const name = path.basename(file);
  const cands = tasks.filter(t => typeof t.localFile === 'string' && path.basename(t.localFile) === name && t.status === 'done' && Math.abs(num(t.updatedAt) / 1000 - mt) < 120);
  return cands.length === 1 ? cands[0].id : null;
}

let regenBusy = false, regenNotes = [], regenTimer = null;

function alertBox(title, info) { dialog.showMessageBox(ctx.win, { message: title, detail: info }); }

async function regen(body) {
  if (regenBusy) { ctx.toast('上一批重生还在提交，请稍等…'); return; }
  const seen = new Set();
  const items = (Array.isArray(body.items) ? body.items : []).filter(i => i && typeof i.url === 'string' && ctx.knownURLs.has(i.url) && !seen.has(i.url) && seen.add(i.url));
  if (!items.length) return;
  ctx.toast('正在火狐多账号管理器里查找对应任务…', 2500);
  regenBusy = true;
  let tasks;
  try { tasks = (await call('GET', '/api/v1/tasks?limit=5000')).tasks || []; }
  catch (e) { regenBusy = false; alertBox('没法重生', zhError(e.message)); return; }
  const store = loadRegen();
  const map = store.map || {};
  const busy = new Set((store.pending || []).map(p => path.join(p.dir || '', p.clip || '')));
  const ok = [], miss = [], dup = [];
  for (const it of items) {
    const f = ctx.fromURL(it.url); if (!f) continue;
    if (busy.has(f)) { dup.push(path.basename(f)); continue; }
    const id = matchTask(f, tasks, map);
    const t = id && tasks.find(t => t.id === id);
    if (!t) { miss.push(path.basename(f)); continue; }
    ok.push({ item: it, file: f, id, origName: path.basename(t.localFile || ''), batch: t.batchName || '' });
  }
  const notes = [];
  const few = a => a.slice(0, 5).join('、') + (a.length > 5 ? ` 等 ${a.length} 条` : '');
  if (dup.length) notes.push('已经在重生中，跳过：' + few(dup));
  if (miss.length) notes.push('在火狐里找不到任务，跳过：' + few(miss));
  if (!ok.length) { regenBusy = false; ctx.toast(notes.length ? notes.join('；') : '没有可以重生的视频', 5000); return; }
  regenNotes = notes;

  // 一条一条提交，避免同时打太多请求
  const sent = [], failed = [], names = [];
  for (const x of ok) {
    const req = { action: 'regenerate', id: x.id };
    if (typeof x.item.prompt === 'string' && x.item.prompt.trim()) req.prompt = x.item.prompt;
    if (typeof x.item.duration === 'string' && x.item.duration) req.duration = x.item.duration;
    try {
      await call('POST', '/api/v1/tasks/action', req, 90);
      // 火狐返回的 newTaskIds 在几条同时提交时会串，不用它；之后按「同批次 + 同原名 + 提交之后创建」去认领新任务
      const st = loadRegen();
      st.pending = st.pending || [];
      const e = path.extname(x.file).slice(1);
      st.pending.push({ dir: path.dirname(x.file), base: typeof x.item.base === 'string' ? x.item.base : ctx.baseOf(path.basename(x.file)),
        ext: e || 'mp4', clip: path.basename(x.file), from: x.id, origBase: ctx.baseOf(x.origName), batch: x.batch, at: Date.now() / 1000 - 5 });
      saveRegen(st);
      sent.push(x.item.url);
      let nm = path.basename(x.file);
      if (req.duration) nm += `（改成 ${req.duration}）`;
      if (req.prompt) nm += '（新文案）';
      names.push(nm);
    } catch (e) { failed.push(`${path.basename(x.file)}：${zhError(e.message)}`); }
  }
  regenBusy = false;
  ctx.js(`window.regenSent&&regenSent(${JSON.stringify({ urls: sent })})`);
  if (!failed.length) {
    const what = names.length === 1 ? names[0] : `${sent.length} 条`;
    ctx.toast([`已提交重生：${what}，生成好会自动出现在「重新生成 · 待审」里`, ...regenNotes].join('；'), 5000);
  } else alertBox(sent.length ? `已提交 ${sent.length} 条，${failed.length} 条没提交成功` : '重生没有提交成功', failed.join('\n'));
  startRegenWatch();
}

// ---------- 等新视频生成好，挪回原文件夹 ----------
function startRegenWatch() {
  if (regenTimer) return;
  if (!(loadRegen().pending || []).length) return;
  regenTimer = setInterval(checkRegen, 20000);
  checkRegen();
}
function stopWatch() { if (regenTimer) { clearInterval(regenTimer); regenTimer = null; } }

function moveFile(src, dst) {
  try { fs.renameSync(src, dst); }
  catch (e) { if (e.code !== 'EXDEV') throw e; fs.copyFileSync(src, dst); fs.unlinkSync(src); }   // 跨磁盘
}

let checking = false;
async function checkRegen() {
  if (checking) return;
  if (!(loadRegen().pending || []).length) { stopWatch(); return; }
  checking = true;
  let tasks;
  try { tasks = (await call('GET', '/api/v1/tasks?limit=5000', null, 30)).tasks || []; }
  catch { checking = false; return; }   // 火狐没开或忙，下次再查
  try {
    const store = loadRegen();
    const map = store.map || {};
    const used = new Set(Object.values(map));
    const failedSeen = new Set(store.failedSeen || []);
    const left = [], msgs = [];
    const now = Date.now() / 1000;
    const list = (store.pending || []).slice().sort((a, b) => num(a.at) - num(b.at));
    for (const p of list) {
      const at = num(p.at);
      if (p.origBase == null) { const o = tasks.find(t => t.id === p.from); if (o) { p.origBase = ctx.baseOf(path.basename(o.localFile || '')); p.batch = o.batchName || ''; } }
      const ob = p.origBase ?? p.base ?? '';
      const batch = p.batch || '';
      const mine = tasks.filter(t => {
        const id = t.id || '';
        if (id === p.from || used.has(id) || failedSeen.has(id) || num(t.createdAt) / 1000 < at) return false;
        if (batch && t.batchName !== batch) return false;
        const lf = t.localFile || '';
        return !lf || ctx.baseOf(path.basename(lf)) === ob;
      }).sort((a, b) => num(a.createdAt) - num(b.createdAt));
      const doneT = mine.find(t => t.status === 'done' && t.localFile && ctx.exists(t.localFile));
      if (doneT) {
        const dir = p.dir || '', base = p.base || '重生', e = p.ext || 'mp4';
        let n = 2, dst = path.join(dir, `${base}_v${n}.${e}`);
        while (ctx.exists(dst)) { n++; dst = path.join(dir, `${base}_v${n}.${e}`); }
        try {
          fs.mkdirSync(dir, { recursive: true });
          moveFile(doneT.localFile, dst);
          map[dst] = doneT.id; used.add(doneT.id);
          msgs.push(`${path.basename(dst)} 已生成`);
        } catch { msgs.push(`${p.clip || ''} 生成好了，但没能挪回原文件夹：${doneT.localFile}`); used.add(doneT.id); }
        continue;
      }
      const ft = mine.find(t => t.status === 'failed');
      if (ft && (!ft.localFile || ob === ctx.baseOf(path.basename(ft.localFile)))) {
        failedSeen.add(ft.id);
        const e = typeof ft.error === 'string' ? `（${zhError(ft.error).slice(0, 40)}）` : '';
        msgs.push(`${p.clip || ''} 重生失败${e}`);
        continue;
      }
      if (!mine.length && now - at > 600) continue;   // 火狐里已经没有属于它的任务（重复提交留下的空记录）
      if (now - at > 12 * 3600) { msgs.push(`${p.clip || ''} 等了 12 小时还没生成好，不再等了`); continue; }
      left.push(p);
    }
    store.pending = left; store.map = map; store.failedSeen = [...failedSeen];
    saveRegen(store);
    if (msgs.length) { ctx.toast(msgs.join('；'), 5000); ctx.poll(true); }
    if (!left.length) stopWatch();
  } finally { checking = false; }
}

// ---------- 生成文案：查这条视频在火狐里用的提示词 ----------
let bamTasks = [], bamAt = 0, bamWaiters = null;
function bamTaskList(maxAge) {
  if (Date.now() / 1000 - bamAt < maxAge) return Promise.resolve(bamTasks);
  if (bamWaiters) return bamWaiters;
  bamWaiters = call('GET', '/api/v1/tasks?limit=5000', null, 20)
    .then(o => { bamTasks = o.tasks || []; bamAt = Date.now() / 1000; return bamTasks; })
    .finally(() => { bamWaiters = null; });
  return bamWaiters;
}

function promptInfo(t) {
  const o = { prompt: typeof t.prompt === 'string' ? t.prompt : '' };
  for (const k of ['batchName', 'accountName', 'productName']) if (typeof t[k] === 'string' && t[k]) o[k] = t[k];
  const st = t.settings;
  if (st && typeof st === 'object') {
    if (typeof st.duration === 'string') o.duration = st.duration; else if (typeof st.duration === 'number') o.duration = st.duration + '秒';
    if (typeof st.model === 'string') o.model = st.model;
  }
  return o;
}

async function promptFor(body) {
  const url = typeof body.url === 'string' ? body.url : '';
  if (!ctx.knownURLs.has(url)) return;
  const f = ctx.fromURL(url); if (!f) return;
  const reply = o => ctx.js(`window.showPrompt&&showPrompt(${JSON.stringify({ ...o, url })})`);
  if (!endpoint()) { reply({ err: '没找到火狐多账号管理器' }); return; }
  const map = loadRegen().map || {};
  const lookup = tasks => { const id = matchTask(f, tasks, map); return id ? tasks.find(t => t.id === id) : null; };
  try {
    let t = lookup(await bamTaskList(60));
    if (!t) t = lookup(await bamTaskList(5));   // 可能是刚生成的新视频：强制刷新再找一次
    reply(t ? promptInfo(t) : { err: '在火狐多账号管理器里找不到这条视频的任务' });
  } catch (e) { reply({ err: e.message }); }
}

module.exports = { hasBam: () => !!endpoint(), regen, startRegenWatch, promptFor };
