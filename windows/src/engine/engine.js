// 合成窗口：预览出图、准备播放、字幕识别、导出（对应 Mac 版 MakeBridge.swift 的 mkPreview / mkSubs / mkExport / mkPlay）
(function () {
  const M = AQRModel, D = AQRDraw;
  const svc = (name, ...a) => eng.svc(name, a);
  const service = { scan: f => svc('scan', f), subsCached: s => svc('subsCached', s), subsStore: (s, w) => svc('subsStore', s, w) };
  const media = AQRMedia.create(f => svc('mediaURL', f));
  const W = 1080, H = 1920;
  const full = document.createElement('canvas'); full.width = W; full.height = H;
  const fctx = full.getContext('2d', { willReadFrequently: false });

  /** 网页的设置 → 准备好的 job（读声音、剪气口、排字幕） */
  async function loadJob(jo, km) {
    const j = M.makeJob(jo, km.known, km.wm);
    if (!j) return null;
    await M.prepare(j, service);
    await AQRSub.loadFonts(j);
    return j;
  }
  /** 搭好时间线后补上背景视频的长度、水印图片 */
  async function finish(B) {
    for (const b of B.bg) { const i = await svc('probe', b.file); b.dur = i ? i.dur : 0; }
    const images = new Map();
    for (const w of B.job.watermark || []) if (w.imageFile) images.set(w.imageFile, await media.image(w.imageFile));
    B.images = images;
    return B;
  }
  function sharedOf(c) { if (!c.S) c.S = D.shared(c.B, c.B.images); return c.S; }

  async function drawAt(c, t) {
    const B = c.B, S = sharedOf(c);
    const frame = await media.gather(D.needs(B, t));
    D.drawFrame(fctx, B, S, t, frame);
  }

  // ---------- 预览 ----------
  let cache = null, token = 0;
  async function preview(body, km) {
    const my = ++token;
    const key = typeof body.key === 'string' ? body.key : '';
    const t = +body.t || 0;
    const sig = JSON.stringify(body.job || null);
    const maxW = Math.min(1080, Math.max(540, +body.maxW || 540));
    if (body.scrub && cache && cache.sig === sig) {
      // 拖时间码：工程没变就不重新搭时间线，只取那一帧
      const reply = { ...cache.base, t };
      const img = await snap(cache, t, maxW);
      if (my !== token) return null;
      if (img) reply.img = img;
      return reply;
    }
    const reply = { key, t };
    const j = await loadJob(body.job || {}, km);
    if (my !== token) return null;
    if (!j) { reply.err = '这个系列没有可用的视频'; return reply; }
    const hasSubs = await M.attachSubs(j, service);
    reply.needSubs = !hasSubs;
    let B;
    try { B = await finish(M.build(j)); } catch (e) { reply.err = e.message; return reply; }
    reply.duration = B.duration;
    reply.starts = B.clipStarts;
    reply.trims = j.clips.map(c => c.ranges.map(r => [r[0], r[1]]));
    reply.segs = B.segs;
    if (j.combined) reply.parts = M.split(j).map(p => ({ name: p.name, start: p.start, end: p.end }));
    cache = { sig, B, base: { ...reply }, S: null };
    if (body.info === true) {
      reply.info = j.clips.map(c => ({ dur: c.duration, auto: [c.auto[0], c.auto[1]], manual: c.manual != null, br: c.breaths.concat(c.autoGaps || []).map(b => [b[0], b[1]]), peaks: (c.peaks || []).map(v => Math.round(v * 100) / 100) }));
      reply.subs = j.subs.map(s => ({ start: s.start, end: s.end, text: s.text, k: s.key || '', p: s.part || '' }));
      reply.scriptInfo = j.scriptInfoBy;
    }
    if (my !== token) return null;
    const img = await snap(cache, t, maxW);
    if (my !== token) return null;
    if (img) reply.img = img;
    return reply;
  }
  const small = document.createElement('canvas');
  async function snap(c, t, maxW) {
    t = Math.min(Math.max(0, t), Math.max(0, c.B.duration - 0.05));
    await drawAt(c, t);
    small.width = Math.round(maxW); small.height = Math.round(maxW * H / W);
    const g = small.getContext('2d'); g.imageSmoothingQuality = 'high';
    g.drawImage(full, 0, 0, small.width, small.height);
    return small.toDataURL('image/jpeg', 0.82);
  }

  // ---------- 播放：把搭好的时间线交给播放窗口 ----------
  async function play(body, km) {
    const sig = JSON.stringify(body.job || null);
    let B = cache && cache.sig === sig ? cache.B : null;
    if (!B) {
      const j = await loadJob(body.job || {}, km);
      if (!j) throw new Error('没法搭好时间线');
      await M.attachSubs(j, service);
      B = await finish(M.build(j));
    }
    const files = new Set();
    for (const s of B.video) if (s.file) files.add(s.file);
    for (const b of B.bg) files.add(b.file);
    for (const l of B.layers) files.add(l.file);
    for (const a of B.audio.extra) files.add(a.file);
    for (const w of B.job.watermark || []) if (w.imageFile) files.add(w.imageFile);
    const urls = {};
    for (const f of files) urls[f] = await svc('mediaURL', f);
    const { images, ...rest } = B;
    return { ...rest, urls };
  }

  // ---------- 字幕识别 ----------
  async function subs(body, km) {
    const j = await loadJob(body.job || {}, km);
    if (!j) throw new Error('这个系列没有可用的视频');
    await M.recoverParts(j, service);
    const parts = j.combined ? M.split(j).map(p => p.job) : [j];
    const todo = [];
    for (const p of parts) if (!(await service.subsCached(M.seqKey(p)))) todo.push(p);
    for (let i = 0; i < todo.length; i++) {
      if (todo.length > 1) svc('toast', `正在识别字幕 ${i + 1} / ${todo.length}`, 3500);
      const pj = { ...todo[i], style: null };
      const B = M.build(pj);
      await svc('transcribe', M.seqKey(pj), { main: B.audio.main, extra: B.audio.extra, duration: B.duration });
    }
    return true;
  }

  // ---------- 导出 ----------
  const safeName = n => String(n || '成片').replace(/\//g, '／').replace(/:/g, '：').replace(/\\/g, '＼').replace(/[*?"<>|]/g, c => String.fromCharCode(c.charCodeAt(0) + 0xFEE0)).replace(/[\x00-\x1f]/g, '').trim() || '成片';
  const sep = navigator.userAgent.includes('Windows') ? '\\' : '/';
  const dirname = p => p.slice(0, Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\')));
  const join = (...a) => a.join(sep);
  async function exportAll(body, km) {
    const items = Array.isArray(body.items) ? body.items : [];
    const d = new Date(), pad = n => String(n).padStart(2, '0');
    const stamp = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}_${pad(d.getHours())}${pad(d.getMinutes())}`;
    let ok = 0; const failed = [], dirs = new Set();
    const outDir = await svc('exportDir');
    for (let i = 0; i < items.length; i++) {
      if (await svc('cancelled')) break;
      const it = items[i] || {};
      const key = typeof it.key === 'string' ? it.key : '';
      const name = safeName(it.name);
      const prog = (stage, p) => svc('reply', 'mkProgress', { key, i, n: items.length, stage, pct: p });
      for (const ver of ['full', 'pip']) {
        if (it[ver] !== true || !it.job || typeof it.job !== 'object') continue;
        if (await svc('cancelled')) break;
        const label = ver === 'full' ? '全屏版' : '小窗版';
        const jo = { ...it.job, mode: ver, subs: it[ver === 'full' ? 'subsFull' : 'subsPip'] === true };
        try {
          prog(`${label}：准备`, 0);
          let j = await loadJob(jo, km);
          if (j && j.combined && typeof jo.only === 'string') { const p = M.split(j).find(x => x.name === jo.only); j = p ? p.job : null; }
          if (!j) { failed.push(`${name}（${label}：没有可用的视频）`); continue; }
          // 识别过字幕就带字幕导出，没识别过就不带（导出时不再自动识别、不花钱）
          if (j.style) await M.attachSubs(j, service);
          const first = j.clips.find(c => c.file).file;
          const base = dirname(dirname(first));
          const out = outDir ? join(outDir, ver === 'full' ? '全屏版' : '小窗版', name + '.mp4')
            : ver === 'full' ? join(base, '成品', name + '.mp4') : join(base, '加字幕', stamp + '_速剪坊', name + '.mp4');
          const B = await finish(M.build(j));
          const c = { B, S: null };
          const fps = B.job.fps || 24, n = Math.max(1, Math.round(B.duration * fps));
          const id = await svc('expStart', { out, fps, duration: n / fps, audio: { main: B.audio.main, extra: B.audio.extra } });
          let good = true;
          for (let k = 0; k < n; k++) {
            if (k % 12 === 0) { if (await svc('cancelled')) { good = false; break; } prog(`${label}：导出`, k / n); }
            await drawAt(c, k / fps);
            const blob = await new Promise(r => full.toBlob(r, 'image/jpeg', 0.93));
            await svc('expFrame', id, new Uint8Array(await blob.arrayBuffer()));
          }
          await svc('expEnd', id, good);
          if (good) { ok++; const dd = dirname(out); dirs.add(dd); await svc('markExported', dd); }
        } catch (e) { failed.push(`${name}（${label}：${e.message}）`); }
      }
      prog('完成', 1);
    }
    media.clear();
    return { ok, failed, dirs: [...dirs] };
  }

  const cmds = { preview, play, subs, export: exportAll };
  eng.onCmd(async (id, cmd, body, km) => {
    try { const f = cmds[cmd]; if (!f) throw new Error('未知命令'); eng.done(id, null, await f(body || {}, km || { known: {}, wm: {} })); }
    catch (e) { console.error(e); eng.done(id, e.message || String(e), null); }
  });
  eng.onClear(() => { cache = null; media.clear(); });
})();
