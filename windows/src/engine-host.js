// 主程序这边管「合成窗口」：预览出图、播放、字幕识别、导出（对应 Mac 版 MakeBridge.swift 里的这些功能）
// 合成窗口是一个隐藏的网页，用画布画每一帧；读文件、混音、编码视频由这里用 ffmpeg 做。
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn } = require('child_process');
const { BrowserWindow, WebContentsView, ipcMain, protocol } = require('electron');
const { serveFile } = require('./range');
const ctx = require('./main');
const { FF, run, probe } = require('./media');
const audio = require('./audio');
const subs = require('./subs');

// ---------- 素材地址：aqrm://f/<文件地址>（只放行软件认识的文件） ----------
function allowedFiles() {
  const M = require('./make');
  const set = new Set();
  for (const u of M.allKnown()) set.add(u);
  for (const u of M.wmImages()) set.add(u);
  return set;
}
const mediaURL = file => 'aqrm://f/' + encodeURIComponent(ctx.toURL(file));
function registerProtocol() {
  protocol.handle('aqrm', async req => {
    let fileURL;
    try { fileURL = decodeURIComponent(new URL(req.url).pathname.slice(1)); } catch { return new Response('bad', { status: 400 }); }
    const file = allowedFiles().has(fileURL) ? ctx.fromURL(fileURL) : null;
    if (!file) return new Response('forbidden', { status: 403 });
    return serveFile(file, req.headers.get('range'));
  });
}

// ---------- 合成窗口 ----------
let eng = null, engReady = null;
function engine() {
  if (eng && !eng.isDestroyed()) return engReady;
  eng = new BrowserWindow({
    show: false, width: 400, height: 300,
    webPreferences: { preload: path.join(__dirname, 'engine', 'engine-preload.js'), contextIsolation: true, sandbox: true, backgroundThrottling: false, spellcheck: false },
  });
  eng.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  eng.webContents.on('will-navigate', e => e.preventDefault());
  engReady = new Promise(res => eng.webContents.once('did-finish-load', res));
  eng.loadFile(path.join(__dirname, 'engine', 'engine.html'));
  eng.on('closed', () => { eng = null; });
  if (!ctx.app?.isPackaged && process.env.AQR_ENGINE_DEVTOOLS) eng.webContents.openDevTools({ mode: 'detach' });
  return engReady;
}

/** 发给合成窗口的「认识的文件」：地址 → 本机路径 */
function knownMap() {
  const M = require('./make');
  const k = {}; for (const u of M.allKnown()) { const f = ctx.fromURL(u); if (f) k[u] = f; }
  const w = {}; for (const u of M.wmImages()) { const f = ctx.fromURL(u); if (f && ctx.exists(f)) w[u] = f; }
  return { known: k, wm: w };
}
let reqId = 0; const waiting = new Map();
async function call(cmd, body) {
  await engine();
  const id = ++reqId;
  return new Promise((resolve, reject) => {
    waiting.set(id, { resolve, reject });
    eng.webContents.send('eng:cmd', id, cmd, body, knownMap());
  });
}
ipcMain.on('eng:done', (e, id, err, val) => {
  if (!eng || e.sender !== eng.webContents) return;
  const w = waiting.get(id); if (!w) return;
  waiting.delete(id);
  err ? w.reject(new Error(err)) : w.resolve(val);
});

// 合成窗口要用的服务
const services = {
  async scan(file) {
    if (!isAllowedPath(file)) throw new Error('不认识的文件');
    const r = await audio.scan(file);
    const i = await probe(file);
    return { ...r, vdur: i && i.video ? i.dur : 0, adur: i && i.audio ? i.dur : 0, w: i ? i.w : 0, h: i ? i.h : 0 };
  },
  async probe(file) { if (!isAllowedPath(file)) return null; return probe(file); },
  subsCached(seq) { return subs.cached(seq); },
  subsStore(seq, words) { subs.store(seq, words); return true; },
  mediaURL(file) { return isAllowedPath(file) ? mediaURL(file) : null; },
  reply(fn, obj) { ctx.reply(fn, obj); },
  toast(m, ms) { ctx.toast(m, ms); },
  cancelled() { return exportCancel; },
  expStart(o) { return expStart(o); },
  expFrame(id, buf) { return expFrame(id, buf); },
  expEnd(id, ok) { return expEnd(id, ok); },
  exportDir() { return require('./make').exportDir(); },
  markExported(dir) { require('./make').exportedDirs.add(dir); return true; },
  async transcribe(seq, plan) { return transcribe(seq, plan); },
};
function isAllowedPath(file) {
  if (typeof file !== 'string') return false;
  const u = ctx.toURL(file);
  return allowedFiles().has(u);
}
ipcMain.handle('eng:svc', async (e, name, args) => {
  if (!eng || e.sender !== eng.webContents) throw new Error('forbidden');
  const f = services[name]; if (!f) throw new Error('no such service');
  return f(...(Array.isArray(args) ? args : []));
});

// ---------- 声音：按时间线把各段接起来（切点淡入淡出），再加上音乐音效 ----------
const RATE = 48000;
async function pcmOf(file, cache, from = 0, len = null) {
  const key = file + '|' + from + '|' + len;
  if (cache.has(key)) return cache.get(key);
  const args = [];
  if (from > 0) args.push('-ss', String(from));
  args.push('-i', file);
  if (len != null) args.push('-t', String(len));
  args.push('-vn', '-ac', '2', '-ar', String(RATE), '-f', 'f32le', '-');
  const r = await run(args);
  const b = r.stdout;
  const f = new Float32Array(b.buffer.slice(b.byteOffset, b.byteOffset + (b.length & ~7)));
  cache.set(key, f);
  return f;
}

/** 混好的声音写成 wav 文件；voiceOnly = 只要人声（识别字幕用） */
async function renderAudio(plan, duration, outWav, voiceOnly = false) {
  const n = Math.max(1, Math.ceil(duration * RATE));
  const mix = new Float32Array(n * 2);
  const cache = new Map();
  const FADE = 0.012;
  for (const s of plan.main) {
    if (!(s.gain > 0)) continue;
    const src = await pcmOf(s.file, cache);
    const a = Math.round(s.a * RATE), b = Math.min(Math.round(s.b * RATE), src.length / 2), at = Math.round(s.at * RATE);
    const len = b - a, fl = Math.round(FADE * RATE);
    for (let i = 0; i < len; i++) {
      const o = at + i; if (o >= n) break;
      let g = s.gain;
      if (s.fadeIn && i < fl) g *= i / fl;
      if (s.fadeOut && len - i < fl) g *= (len - i) / fl;
      mix[o * 2] += src[(a + i) * 2] * g; mix[o * 2 + 1] += src[(a + i) * 2 + 1] * g;
    }
  }
  if (!voiceOnly) {
    for (const x of plan.extra) {
      const src = await pcmOf(x.file, cache, x.from, x.len);
      const at = Math.round(x.at * RATE), len = Math.min(src.length / 2, Math.round(x.len * RATE));
      for (let i = 0; i < len; i++) { const o = at + i; if (o >= n) break; mix[o * 2] += src[i * 2] * x.vol; mix[o * 2 + 1] += src[i * 2 + 1] * x.vol; }
    }
  }
  // 写 32 位浮点 wav
  const data = Buffer.from(mix.buffer);
  const h = Buffer.alloc(44);
  h.write('RIFF', 0); h.writeUInt32LE(36 + data.length, 4); h.write('WAVE', 8); h.write('fmt ', 12);
  h.writeUInt32LE(16, 16); h.writeUInt16LE(3, 20); h.writeUInt16LE(2, 22); h.writeUInt32LE(RATE, 24);
  h.writeUInt32LE(RATE * 8, 28); h.writeUInt16LE(8, 32); h.writeUInt16LE(32, 34); h.write('data', 36); h.writeUInt32LE(data.length, 40);
  fs.writeFileSync(outWav, Buffer.concat([h, data]));
}
const tmpFile = ext => path.join(os.tmpdir(), 'aqr-' + crypto.randomUUID() + ext);

// ---------- 字幕识别 ----------
async function transcribe(seq, plan) {
  const c = subs.cached(seq); if (c) return c;
  const { Keys } = ctx;
  const keys = Keys.list();
  if (!keys.length) throw new Error('还没填 Gladia 密钥');
  const wav = tmpFile('.wav'), m4a = tmpFile('.m4a');
  try {
    await renderAudio(plan, plan.duration, wav, true);
    const r = await run(['-y', '-i', wav, '-c:a', 'aac', '-b:a', '128k', m4a]);
    if (r.code !== 0) throw new Error('导出音频失败');
    const start = Math.min(Keys.current, keys.length - 1);
    let words = null, lastErr = null;
    for (let n = 0; n < keys.length; n++) {
      const i = (start + n) % keys.length;
      try {
        words = await subs.transcribe(m4a, keys[i]);
        if (i !== Keys.current) { Keys.current = i; require('./make').keyInfo(); }
        break;
      } catch (e) {
        if (!(e instanceof subs.KeyError)) throw e;
        lastErr = e;
        if (keys.length > 1) ctx.toast(`第 ${i + 1} 个密钥（…${keys[i].slice(-4)}）${e.message}，换下一个`);
      }
    }
    if (!words) throw new Error(keys.length > 1 ? `${keys.length} 个 Gladia 密钥都用不了（${lastErr?.message || ''}），请在「字幕」里添加新的` : `${lastErr?.message || 'Gladia 出错'}，请在「字幕」里换一个密钥`);
    if (!words.length) throw new Error('Gladia 没识别出说话内容');
    subs.store(seq, words);
    return words;
  } finally { for (const f of [wav, m4a]) { try { fs.unlinkSync(f); } catch {} } }
}

// ---------- 导出：合成窗口一帧帧送 JPEG 过来，这里交给 ffmpeg 编码 ----------
let exporting = false, exportCancel = false;
const jobs = new Map(); let expSeq = 0;
async function expStart(o) {
  const out = String(o.out);
  fs.mkdirSync(path.dirname(out), { recursive: true });
  const wav = tmpFile('.wav');
  await renderAudio(o.audio, o.duration, wav, false);
  const tmp = path.join(path.dirname(out), '.' + crypto.randomUUID() + '.mp4');
  const args = ['-hide_banner', '-nostdin', '-y', '-f', 'image2pipe', '-framerate', String(o.fps), '-c:v', 'mjpeg', '-i', '-', '-i', wav,
    '-map', '0:v', '-map', '1:a', '-c:v', 'libx264', '-preset', 'medium', '-crf', '17', '-pix_fmt', 'yuv420p', '-r', String(o.fps),
    '-c:a', 'aac', '-b:a', '192k', '-shortest', '-movflags', '+faststart', tmp];
  const p = spawn(FF, args, { windowsHide: true });
  let err = '';
  p.stderr.on('data', d => { err = (err + d).slice(-4000); });
  const done = new Promise(res => p.on('close', code => res(code)));
  p.stdin.on('error', () => {});
  const id = ++expSeq;
  jobs.set(id, { p, done, out, tmp, wav, errText: () => err });
  return id;
}
async function expFrame(id, buf) {
  const j = jobs.get(id); if (!j) throw new Error('导出已经结束');
  const b = Buffer.from(buf);
  if (!j.p.stdin.write(b)) await new Promise(r => j.p.stdin.once('drain', r));
  return true;
}
async function expEnd(id, ok) {
  const j = jobs.get(id); if (!j) return false;
  jobs.delete(id);
  if (!ok) j.p.kill();
  j.p.stdin.end();
  const code = await j.done;
  try { fs.unlinkSync(j.wav); } catch {}
  if (!ok || code !== 0) { try { fs.unlinkSync(j.tmp); } catch {} if (ok) throw new Error('编码失败：' + j.errText().split('\n').filter(Boolean).slice(-2).join(' ')); return false; }
  try { fs.rmSync(j.out, { force: true }); } catch {}
  fs.renameSync(j.tmp, j.out);
  return true;
}

// ---------- 播放（盖在网页预览图位置上的播放窗口） ----------
let player = null, playToken = 0, playWantT = 0, lastRect = null;
function placePlayer(r, c) {
  if (!player || !ctx.win) return;
  const n = v => Math.round(+v || 0);
  const img = { x: n(r.x), y: n(r.y), w: n(r.w), h: n(r.h) }, clip = c ? { x: n(c.x), y: n(c.y), w: n(c.w), h: n(c.h) } : img;
  player.setBounds({ x: clip.x, y: clip.y, width: Math.max(1, clip.w), height: Math.max(1, clip.h) });
  player.webContents.send('pl:rect', { x: img.x - clip.x, y: img.y - clip.y, w: img.w, h: img.h, ox: clip.x, oy: clip.y });
}
function stopPlay(report, atEnd) {
  playToken++;
  if (!player) { if (report) ctx.reply('mkPaused', { t: atEnd ?? playWantT }); return; }
  const p = player; player = null;
  const finish = t => {
    try { ctx.win && ctx.win.contentView.removeChildView(p); } catch {}
    try { p.webContents.close(); } catch {}
    if (report) ctx.reply('mkPaused', { t: Number.isFinite(t) ? t : 0 });
  };
  if (atEnd != null) { finish(atEnd); return; }
  p.webContents.executeJavaScript('window.plTime ? plTime() : 0').then(finish, () => finish(playWantT));
}
ipcMain.on('pl:evt', (e, type, v) => {
  if (!player || e.sender !== player.webContents) return;
  if (type === 'time') { if (!Number.isFinite(v)) return; playWantT = v; ctx.reply('mkPlayTime', { t: v }); }
  else if (type === 'playing') ctx.reply('mkPlaying', { on: true });
  else if (type === 'end') stopPlay(true, Number.isFinite(v) ? v : undefined);
  else if (type === 'click') stopPlay(true);
  else if (type === 'wheel' && ctx.win && v && typeof v === 'object') {
    // 只转发滚轮：数字过一遍、修饰键只认这几个（播放窗口万一被插进代码，也没法借这里冒充别的输入）
    const n = x => Math.max(-1e5, Math.min(1e5, Number(x) || 0));
    const mods = Array.isArray(v.mods) ? v.mods.filter(m => ['control', 'shift', 'alt', 'meta'].includes(m)) : [];
    ctx.win.webContents.sendInputEvent({ type: 'mouseWheel', x: n(v.x), y: n(v.y), deltaX: -n(v.dx), deltaY: -n(v.dy), canScroll: true, modifiers: mods });
  }
});

async function play(body) {
  stopPlay(false);
  const token = ++playToken;
  const t = +body.t || 0; playWantT = t;
  const r = body.rect; if (!r || typeof r !== 'object') return;
  let B;
  try { B = await call('play', body); }
  catch (e) { if (token === playToken) { ctx.reply('mkPaused', { t }); ctx.toast('播放失败：' + e.message); } return; }
  if (token !== playToken || !ctx.win) return;
  const v = new WebContentsView({ webPreferences: { preload: path.join(__dirname, 'engine', 'player-preload.js'), contextIsolation: true, sandbox: true, backgroundThrottling: false } });
  v.setBackgroundColor('#000000');
  v.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  v.webContents.on('will-navigate', e => e.preventDefault());
  player = v;
  ctx.win.contentView.addChildView(v);
  placePlayer(r, body.clip);
  await v.webContents.loadFile(path.join(__dirname, 'engine', 'player.html'));
  if (token !== playToken) return;
  const loop = Array.isArray(body.loop) && body.loop.length === 2 && body.loop[1] - body.loop[0] > 0.2 ? body.loop : null;
  v.webContents.send('pl:start', { B, t, rate: body.rate == null ? 1 : +body.rate, loop });
  placePlayer(r, body.clip);
}

// ---------- 网页消息 ----------
async function handle(cmd, body) {
  switch (cmd) {
    case 'mkPreview': {
      try { const reply = await call('preview', body); if (reply) ctx.reply('mkFrame', reply); }
      catch (e) { ctx.reply('mkFrame', { key: body.key ?? '', t: +body.t || 0, err: e.message }); }
      break;
    }
    case 'mkSubs': {
      const key = body.key ?? '';
      try { await call('subs', body); ctx.reply('mkSubsDone', { key }); }
      catch (e) { ctx.reply('mkSubsDone', { key, err: e.message }); }
      break;
    }
    case 'mkExport': {
      if (exporting) { ctx.toast('正在导出中，请等这一批完成'); break; }
      if (!Array.isArray(body.items) || !body.items.length) break;
      exporting = true; exportCancel = false;
      try { const r = await call('export', body); ctx.reply('mkDone', { ...r, cancelled: exportCancel }); }
      catch (e) { ctx.reply('mkDone', { ok: 0, failed: [e.message], dirs: [], cancelled: exportCancel }); }
      finally { exporting = false; }
      break;
    }
    case 'mkCancel': exportCancel = true; break;
    case 'mkPlay': play(body); break;
    case 'mkPlayerRect': if (player && body.rect) placePlayer(body.rect, body.clip); break;
    case 'mkPause': stopPlay(true); break;
    case 'mkStopPlay': stopPlay(false); break;
    case 'mkSeek': if (player) player.webContents.send('pl:seek', Math.max(0, +body.t || 0)); break;
    case 'mkRate': if (player) player.webContents.send('pl:rate', +body.rate || 1); break;
  }
}

module.exports = {
  handle: (cmd, body) => handle(cmd, body).catch(e => { console.error(cmd, e); ctx.toast('出错了：' + e.message); }),
  registerProtocol, exporting: () => exporting,
  clearCache() { if (eng && !eng.isDestroyed()) eng.webContents.send('eng:clear'); },
};
