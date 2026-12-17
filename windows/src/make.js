// 剪辑页的原生功能（对应 Mac 版 MakeBridge.swift）：选文件夹、素材区、缩略图、音波、密钥…
// 画面合成、预览、播放、导出交给 engine-host.js（隐藏的合成窗口）。
const fs = require('fs');
const path = require('path');
const { dialog, shell } = require('electron');
const ctx = require('./main');
const { run, probe } = require('./media');
const audio = require('./audio');
const { S, Keys } = ctx;

const IMAGE_EXTS = new Set(['jpg', 'jpeg', 'png', 'heic', 'webp', 'gif', 'tif', 'tiff', 'bmp']);
const AUDIO_EXTS = new Set(['mp3', 'm4a', 'wav', 'aac', 'aif', 'aiff', 'flac', 'caf']);
const MOVIE_EXTS = new Set(['mp4', 'mov', 'm4v']);
const VIDEO_EXTS = new Set(['mp4', 'mov', 'm4v', 'webm']);

let dropToPool = false;
const poolKnown = new Set(S.strings('mkPool'));
const poolSave = () => S.set('mkPool', [...poolKnown]);
const wmImages = () => new Set(S.strings('wmImages'));
const exportedDirs = new Set();

function allKnown() { return new Set([...ctx.knownURLs, ...ctx.knownBg, ...poolKnown]); }
/** 网页传来的地址 → 本机文件路径（只认软件自己知道的文件） */
function knownFile(u, known = allKnown()) { return typeof u === 'string' && known.has(u) ? ctx.fromURL(u) : null; }

function exportDir() {
  const p = S.get('exportDir', null);
  return typeof p === 'string' && ctx.isDir(p) ? p : null;
}
function outDirInfo() { const set = S.get('exportDir', null); ctx.reply('mkOutDir', { path: exportDir() || '', missing: !!set && !exportDir() }); }
function keyInfo() {
  const a = Keys.list();
  ctx.reply('mkKeyInfo', { hasKey: a.length > 0, keys: a.map(k => '…' + k.slice(-4)), cur: a.length ? Math.min(Keys.current, a.length - 1) : 0 });
}

// ---------- 取画面 ----------
const dataURL = (buf, type = 'jpeg') => buf && buf.length ? `data:image/${type};base64,` + buf.toString('base64') : '';
const scaleTo = n => `scale='if(gt(iw,ih),min(${n},iw),-2)':'if(gt(iw,ih),-2,min(${n},ih))'`;

/** 视频某一时刻的一帧（精确到帧），最长边不超过 max */
async function frameAt(file, t, max) {
  const r = await run(['-ss', String(Math.max(0, t)), '-i', file, '-frames:v', '1', '-vf', scaleTo(max), '-q:v', '4', '-f', 'image2pipe', '-c:v', 'mjpeg', '-']);
  return r.code === 0 && r.stdout.length ? r.stdout : null;
}
/** 图片缩小 */
async function imageThumb(file, max, png = false) {
  const r = await run(['-i', file, '-frames:v', '1', '-vf', scaleTo(max), ...(png ? ['-f', 'image2pipe', '-c:v', 'png'] : ['-q:v', '4', '-f', 'image2pipe', '-c:v', 'mjpeg']), '-']);
  return r.code === 0 && r.stdout.length ? r.stdout : null;
}
/** 把 mjpeg 流拆成一张张 JPEG */
function splitJpegs(buf) {
  const out = []; let s = -1;
  for (let i = 0; i < buf.length - 1; i++) {
    if (buf[i] === 0xFF && buf[i + 1] === 0xD8 && s < 0) s = i;
    else if (buf[i] === 0xFF && buf[i + 1] === 0xD9 && s >= 0) { out.push(buf.subarray(s, i + 2)); s = -1; i++; }
  }
  return out;
}

// 一个一个排队取图（同时开太多 ffmpeg 会卡）
let q = Promise.resolve();
const queue = fn => (q = q.then(fn, fn));

async function thumbs(u, file) {
  const info = await probe(file);
  const d = info ? info.dur : 0;
  if (!(d > 0)) { ctx.reply('mkThumbsR', { url: u, step: 1, imgs: [] }); return; }
  const n = Math.max(2, Math.min(60, Math.ceil(d / 0.5)));
  const step = d / n;
  const r = await run(['-i', file, '-vf', `fps=${n / d},${scaleTo(200)}`, '-q:v', '6', '-f', 'image2pipe', '-c:v', 'mjpeg', '-']);
  let jp = splitJpegs(r.stdout).map(b => dataURL(b));
  const imgs = [];
  for (let i = 0; i < n; i++) imgs.push(jp[Math.min(jp.length - 1, i)] || imgs[i - 1] || '');
  ctx.reply('mkThumbsR', { url: u, step, imgs });
}

async function frames(body) {
  const req = body.req | 0;
  const items = Array.isArray(body.items) ? body.items : [];
  const known = allKnown();
  const imgs = [];
  for (const it of items) {
    const f = knownFile(it && it.url, known);
    if (!f) { imgs.push(''); continue; }
    const info = await probe(f);
    let b = null;
    if (info && info.video && info.dur > 0 && !IMAGE_EXTS.has(ctx.ext(f))) {
      const t = Math.max(0, Math.min(info.dur - 0.001, +it.t || 0));
      b = await frameAt(f, t, 640);
    } else b = await imageThumb(f, 640);
    imgs.push(b ? dataURL(b) : '');
  }
  ctx.reply('mkFramesR', { req, imgs });
}

// ---------- 素材区 ----------
async function poolAdd() {
  const r = await dialog.showOpenDialog(ctx.win, {
    title: '选择要放进素材区的图片、视频、音乐（可以多选）',
    properties: ['openFile', 'multiSelections'],
    filters: [{ name: '图片、视频、音乐', extensions: [...IMAGE_EXTS, ...MOVIE_EXTS, ...AUDIO_EXTS] }],
  });
  if (!r.canceled && r.filePaths.length) poolProcess(r.filePaths);
}

async function poolProcess(paths) {
  const files = [];
  const natural = (a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' });
  for (const p of paths) {
    if (ctx.isDir(p)) {
      let names = []; try { names = fs.readdirSync(p).filter(n => !n.startsWith('.')).sort(natural); } catch {}
      files.push(...names.map(n => path.join(p, n)));
    } else files.push(p);
  }
  const items = [];
  for (const f of files) {
    const e = ctx.ext(f);
    const kind = IMAGE_EXTS.has(e) ? 'image' : AUDIO_EXTS.has(e) ? 'audio' : MOVIE_EXTS.has(e) ? 'video' : '';
    if (!kind || ctx.isDir(f)) continue;
    const it = { url: ctx.toURL(f), name: path.basename(f), kind };
    if (kind === 'image') {
      const b = await imageThumb(f, 240);
      if (!b) continue;
      it.thumb = dataURL(b); it.dur = 0;
    } else {
      const info = await probe(f);
      if (!info || !(info.dur > 0)) continue;
      it.dur = info.dur;
      if (kind === 'video') { const b = await frameAt(f, Math.min(0.5, info.dur / 2), 240); if (b) it.thumb = dataURL(b); }
    }
    items.push(it);
  }
  for (const it of items) poolKnown.add(it.url);
  poolSave();
  if (!items.length) ctx.toast('没有可以用的图片、视频或音乐');
  ctx.reply('mkPoolAdded', { items });
}

// ---------- 背景 ----------
/** 背景视频：自己选过背景文件夹就用它；没选过就用视频文件夹旁边的「视频」文件夹 */
function bgDir(clipURL) {
  const s = S.get('bgDir', null);
  if (typeof s === 'string' && ctx.isDir(s)) return s;
  const f = ctx.fromURL(clipURL || '');
  if (!f) return null;
  // 视频在 日期/动画/某次/1-1.mp4 时，依次找：动画/视频、日期/素材/视频、日期/视频
  const up1 = path.dirname(path.dirname(f)), up2 = path.dirname(up1);
  const cands = [path.join(up1, '视频'), path.join(up2, '素材', '视频'), path.join(up2, '视频')];
  return cands.find(d => ctx.isDir(d)) || cands[0];
}
function bgList(body) {
  const dir = bgDir(typeof body.clip === 'string' ? body.clip : '');
  if (!dir) return;
  let names = [];
  try { names = fs.readdirSync(dir).filter(n => !n.startsWith('.') && VIDEO_EXTS.has(ctx.ext(n))).sort((a, b) => a.localeCompare(b, undefined, { numeric: true })); } catch {}
  for (const n of names) ctx.knownBg.add(ctx.toURL(path.join(dir, n)));
  ctx.reply('mkBgList', { dir, files: names.map(n => ({ name: n, url: ctx.toURL(path.join(dir, n)) })) });
}

// ---------- 网页消息 ----------
async function handle(cmd, body) {
  const H = require('./engine-host');
  switch (cmd) {
    case 'mkInit': keyInfo(); outDirInfo(); break;
    case 'mkChooseOut': {
      const r = await dialog.showOpenDialog(ctx.win, { title: '选择导出视频放在哪个文件夹', buttonLabel: '导出到这里', defaultPath: exportDir() || undefined, properties: ['openDirectory', 'createDirectory'] });
      if (!r.canceled && r.filePaths[0]) { S.set('exportDir', r.filePaths[0]); outDirInfo(); }
      break;
    }
    case 'mkOutReset': S.set('exportDir', null); outDirInfo(); break;
    case 'mkOutReveal': { const d = exportDir(); if (d) shell.openPath(d); break; }
    case 'mkReveal': {
      const p = body.path;
      if (typeof p === 'string' && (exportedDirs.has(p) || p === exportDir())) shell.openPath(p);
      break;
    }
    case 'mkAutoCut': {
      // 按用户习惯自动剪：算出每条要保留的段落，交给网页存（存成手动剪的，能撤销）
      const known = allKnown();
      const items = (Array.isArray(body.items) ? body.items : []).map(it => ({ key: it && it.key, f: knownFile(it && it.url, known) })).filter(x => typeof x.key === 'string' && x.f);
      const res = [];
      for (let i = 0; i < items.length; i++) {
        const r = await audio.habitCut(items[i].f);
        if (r) res.push({ key: items[i].key, ranges: r });
        if (i % 10 === 9) ctx.toast(`正在按习惯自动剪 ${i + 1} / ${items.length}`);
      }
      ctx.reply('mkAutoCutR', { items: res, n: items.length });
      break;
    }
    case 'mkSetKey': {
      const k = typeof body.key === 'string' ? body.key.trim() : '';
      if (k) { const a = Keys.list(); if (!a.includes(k)) { a.push(k); try { Keys.setList(a); } catch (e) { ctx.toast(e.message); } } }
      keyInfo(); break;
    }
    case 'mkDelKey': {
      const a = Keys.list(); const i = body.i | 0;
      if (i >= 0 && i < a.length) { a.splice(i, 1); Keys.setList(a); if (Keys.current >= i && Keys.current > 0) Keys.current = Keys.current - 1; }
      keyInfo(); break;
    }
    case 'mkBgList': bgList(body); break;
    case 'mkChooseBgDir': {
      const r = await dialog.showOpenDialog(ctx.win, { title: '选择放背景视频的文件夹（文件名 01 / 1 对应系列 1）', properties: ['openDirectory'] });
      if (r.canceled || !r.filePaths[0]) break;
      S.set('bgDir', r.filePaths[0]); bgList(body); poolProcess([r.filePaths[0]]);
      break;
    }
    case 'mkResetBgDir': S.set('bgDir', null); bgList(body); break;
    case 'mkChooseWM': {
      const r = await dialog.showOpenDialog(ctx.win, { title: '选择水印图片（PNG 透明底效果最好）', properties: ['openFile'], filters: [{ name: '图片', extensions: ['png', 'jpg', 'jpeg', 'webp', 'tif', 'tiff', 'heic'] }] });
      if (r.canceled || !r.filePaths[0]) break;
      const f = r.filePaths[0], u = ctx.toURL(f);
      const a = S.strings('wmImages'); if (!a.includes(u)) { a.push(u); S.set('wmImages', a); }
      const b = await imageThumb(f, 200, true);
      ctx.reply('mkWMChosen', { url: u, name: path.basename(f), thumb: b ? dataURL(b, 'png') : '' });
      break;
    }
    case 'mkChooseBg': {
      const d = bgDir(typeof body.clip === 'string' ? body.clip : '');
      const r = await dialog.showOpenDialog(ctx.win, { title: '选择这个系列的背景视频', defaultPath: d && ctx.isDir(d) ? d : undefined, properties: ['openFile'], filters: [{ name: '视频', extensions: [...MOVIE_EXTS] }] });
      if (r.canceled || !r.filePaths[0]) break;
      const u = ctx.toURL(r.filePaths[0]);
      ctx.knownBg.add(u);
      ctx.reply('mkBgChosen', { series: body.series ?? '', url: u, name: path.basename(r.filePaths[0]) });
      break;
    }
    case 'mkMode': dropToPool = body.on === true; break;
    case 'mkPoolAdd': poolAdd(); break;
    case 'mkPoolRemove': if (typeof body.url === 'string') { poolKnown.delete(body.url); poolSave(); } break;
    case 'mkPoolCheck': {
      const known = allKnown();
      const ok = (Array.isArray(body.urls) ? body.urls : []).filter(u => known.has(u) && ctx.exists(ctx.fromURL(u) || ''));
      ctx.reply('mkPoolOK', { urls: ok });
      break;
    }
    case 'mkProbe': {
      const known = allKnown(), out = {};
      for (const u of Array.isArray(body.urls) ? body.urls : []) { const f = knownFile(u, known); if (!f) continue; const i = await probe(f); if (i && i.dur > 0) out[u] = i.dur; }
      ctx.reply('mkProbed', { durs: out, tag: body.tag ?? '' });
      break;
    }
    case 'mkWave': {
      // 检查界面的音波：每 40 毫秒一个点（0…1）+ 自动切的气口
      const f = knownFile(body.url); if (!f) break;
      const r = await audio.scan(f);
      const pk = r.peaks.map(v => Math.round(v * 100) / 100);
      const auto = [];
      if (r.start >= 0.08) auto.push([0, r.start]);
      auto.push(...r.gaps);
      if (r.duration - r.end >= 0.08) auto.push([r.end, r.duration]);
      ctx.reply('qaWave', { url: body.url, peaks: pk, auto });
      break;
    }
    case 'mkThumbs': { const f = knownFile(body.url); if (f) queue(() => thumbs(body.url, f)); break; }
    case 'mkFrames': queue(() => frames(body)); break;
    // 画面合成相关的交给合成窗口
    case 'mkPreview': case 'mkSubs': case 'mkExport': case 'mkCancel':
    case 'mkPlay': case 'mkPlayerRect': case 'mkPause': case 'mkSeek': case 'mkRate': case 'mkStopPlay':
      H.handle(cmd, body); break;
    default: break;
  }
}

module.exports = {
  handle: (cmd, body) => Promise.resolve(handle(cmd, body)).catch(e => { console.error(cmd, e); ctx.toast('出错了：' + e.message); }),
  dropToPool: () => dropToPool, poolProcess, allKnown, knownFile, wmImages, exportDir, exportedDirs, keyInfo,
};
