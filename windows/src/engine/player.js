// 播放窗口：盖在网页预览图上，边播边画（对应 Mac 版 MakeBridge.swift 里的 AVPlayer 播放）
// - 正放：每条素材用 <video> 实时播放，画面按时间线画到画布上；声音用 Web Audio 控制音量，切点淡入淡出
// - 倒放：一帧一帧往回跳（和 Mac 版一样，视频没法直接倒着播）
// - 循环试听：在 [a, b] 之间反复播
(function () {
  const D = AQRDraw;
  const cv = document.getElementById('cv');
  const g = cv.getContext('2d');
  const FADE = 0.012;

  let B = null, S = null, urls = {}, loop = null, rate = 1, alive = false;
  let anchorT = 0, anchorAt = 0, master = null, curT = 0;
  let started = false, lastSent = 0, lastFrameKey = '', masterSeg = -1, masterAud = null, needResched = false;
  let ac = null;
  const els = new Map();      // 键 → { v, gain, file, used }
  const imgs = new Map();     // 文件 → Image（加载完才能画）
  let revTimer = null, revBusy = false, revMedia = null;

  const now = () => performance.now() / 1000;
  const wallT = () => anchorT + (now() - anchorAt) * rate;
  const anchor = t => { anchorT = t; anchorAt = now(); };
  const send = (type, v) => { try { pl.evt(type, v); } catch {} };
  window.plTime = () => curT;
  // 查问题用：当前播放状态
  window.plDebug = () => ({ t: curT, rate, seg: masterSeg, rev: !!revTimer,
    els: [...els.entries()].map(([k, o]) => ({ k, playing: !o.v.paused, ct: +o.v.currentTime.toFixed(3), rs: o.v.readyState, sk: o.v.seeking, pend: o.pend, gain: o.gain ? +o.gain.gain.value.toFixed(3) : null, master: o === master })) });

  // ---------- 素材 ----------
  function image(file) {
    if (!imgs.has(file)) {
      const im = new Image(); im.crossOrigin = 'anonymous';
      const p = new Promise(res => { im.onload = () => res(im); im.onerror = () => res(null); });
      im.src = urls[file] || '';
      imgs.set(file, { im, p, ok: false });
      p.then(x => { const o = imgs.get(file); if (o) o.ok = !!x; });
    }
    return imgs.get(file);
  }
  /** 取一个播放用的 <video>；withAudio = 声音接到 Web Audio 上（能调音量、淡入淡出） */
  function el(key, file, withAudio) {
    let o = els.get(key);
    if (!o) {
      const v = document.createElement('video');
      v.preload = 'auto'; v.crossOrigin = 'anonymous'; v.playsInline = true;
      v.muted = !withAudio;
      v.src = urls[file] || '';
      o = { v, gain: null, file };
      if (withAudio && ac) {
        try {
          const src = ac.createMediaElementSource(v);
          o.gain = ac.createGain(); o.gain.gain.value = 0;
          src.connect(o.gain).connect(ac.destination);
        } catch { v.muted = true; }
      }
      els.set(key, o);
      trim();
    }
    o.used = now();
    return o;
  }
  /** 同时开着的播放器不超过 16 个（最久没用的先关） */
  function trim() {
    if (els.size <= 16) return;
    const list = [...els.entries()].filter(([, o]) => o !== master).sort((a, b) => a[1].used - b[1].used);
    while (els.size > 16 && list.length) {
      const [k, o] = list.shift();
      o.v.pause(); o.v.removeAttribute('src'); o.v.load();
      els.delete(k);
    }
  }
  const ready = v => v.readyState >= 2 && !v.seeking;
  /** 跳到 x 秒；视频还没读到长度时先记下，读到了再跳（不然浏览器会忽略，从 0 开始播） */
  function setTime(o, x) {
    const v = o.v;
    if (v.readyState < 1) {
      o.pend = x;
      if (!o.hook) { o.hook = true; v.addEventListener('loadedmetadata', () => { if (o.pend != null) { const p = o.pend; o.pend = null; v.currentTime = p; } }); }
    } else { o.pend = null; v.currentTime = x; }
  }
  const pos = o => o.pend != null ? o.pend : o.v.currentTime;
  /** 让播放器停在 / 播到 want 秒；差太多就跳过去 */
  function sync(o, want, tol = 0.2) {
    const v = o.v;
    const d = Number.isFinite(v.duration) ? v.duration : Infinity;
    want = Math.max(0, Math.min(want, d - 0.02));
    if (!v.seeking && Math.abs(pos(o) - want) > tol) setTime(o, want);
    const r = Math.min(16, Math.max(0.0625, rate));
    if (v.playbackRate !== r) v.playbackRate = r;
    if (v.paused) v.play().catch(() => {});
  }
  function hold(o) { if (!o.v.paused) o.v.pause(); if (o.gain) setGain(o, 0); }
  function setGain(o, val) {
    if (!o.gain) return;
    const p = o.gain.gain, t = ac.currentTime;
    p.cancelScheduledValues(t); p.setValueAtTime(val, t);
  }

  // ---------- 时间线 ----------
  function segIndex(t) {
    const v = B.video; let lo = 0, hi = v.length - 1;
    if (t >= v[hi].t0) return hi;
    while (lo < hi) { const m = (lo + hi + 1) >> 1; if (v[m].t0 <= t) lo = m; else hi = m - 1; }
    return lo;
  }
  const mainKey = i => B.video[i].file + '|m' + (i % 2);
  const audAt = t => B.audio.main.find(a => t >= a.at - 1e-4 && t < a.at + (a.b - a.a));

  /** 主画面的声音：进入这一段时淡入，到段尾前淡出（按播放速度算好时间提前排上） */
  function schedMain(o, i, t) {
    if (!o.gain) return;
    const a = audAt(t), s = B.video[i];
    const p = o.gain.gain, n = ac.currentTime;
    p.cancelScheduledValues(n);
    const gv = a ? a.gain : 0;
    if (!(gv > 0) || rate <= 0) { p.setValueAtTime(0, n); return; }
    const end = Math.min(s.t0 + s.dur, a.at + (a.b - a.a));
    const left = (end - t) / rate;
    p.setValueAtTime(0, n);
    p.linearRampToValueAtTime(gv, n + Math.min(FADE, Math.max(0.001, left / 2)));
    if (left > FADE * 2) p.setValueAtTime(gv, n + left - FADE);
    p.linearRampToValueAtTime(0, n + Math.max(0.002, left));
  }

  // ---------- 正放：每一帧 ----------
  function tick() {
    if (!alive || rate <= 0) return;
    requestAnimationFrame(tick);
    // 1. 现在播到哪：主画面在播就跟着它走，在缓冲就等它，没有主画面（图片、空隙）就按时钟走
    let t;
    if (master && masterSeg >= 0) {
      const v = master.v, s = B.video[masterSeg];
      const w = wallT();
      if (master.pend == null && !v.paused && !v.seeking && v.readyState >= 3) {
        const d = s.t0 + (v.currentTime - s.src0);
        // 视频的位置和时钟差太多（还没跳到位）就先等它，不拿它当准
        if (Math.abs(d - w) <= 0.5) { t = d; anchor(t); } else { t = anchorT; anchor(t); }
      }
      else if (!v.ended) { t = anchorT; anchor(t); }
      else t = w;
    } else t = wallT();
    // 2. 循环 / 播完
    if (loop && t >= loop[1]) { seekTo(loop[0]); return; }
    if (t >= B.duration - 0.001) {
      if (loop) { seekTo(loop[0]); return; }
      curT = B.duration; finish('end', B.duration); return;
    }
    curT = Math.max(0, t);
    // 3. 主画面：当前这一段播起来，下一段提前跳好位置
    const i = segIndex(curT), s = B.video[i];
    const want = new Set();
    if (s.kind === 'video') {
      const o = el(mainKey(i), s.file, true); want.add(o);
      if (o !== master || masterSeg !== i) {
        if (master && master !== o) hold(master);
        master = o; masterSeg = i;
        sync(o, s.src0 + (curT - s.t0), 0.12);
        needResched = true;
      } else sync(o, s.src0 + (curT - s.t0), 0.4);
      const a = audAt(curT);
      if (needResched || a !== masterAud) { schedMain(o, i, curT); masterAud = a; needResched = false; }
    } else {
      if (master) hold(master);
      master = null; masterSeg = -1; masterAud = null;
      if (s.kind === 'image') image(s.file);
    }
    const nx = B.video[i + 1];
    if (nx && nx.kind === 'video' && nx.t0 - curT < 1.5) {
      const o = el(mainKey(i + 1), nx.file, true);
      if (o !== master) { want.add(o); if (!o.v.paused) o.v.pause(); if (!o.v.seeking && Math.abs(pos(o) - nx.src0) > 0.03) setTime(o, nx.src0); }
    }
    // 4. 背景、叠加层（不出声）、额外的声音
    const frameMap = new Map();
    if (s.kind === 'video' && master) frameMap.set(s.file, master.v);
    B.bg.forEach((b, k) => {
      if (!(curT >= b.t0 && curT < b.t1 && b.dur > 0.1)) return;
      const o = el(b.file + '|bg' + k, b.file, false); o.v.loop = true; want.add(o);
      const w = (curT - b.t0) % b.dur, c = pos(o);
      if (!o.v.seeking && Math.min(Math.abs(c - w), b.dur - Math.abs(c - w)) > 0.3) setTime(o, w);
      sync(o, pos(o), Infinity);
      if (!frameMap.has(b.file)) frameMap.set(b.file, o.v);
    });
    B.layers.forEach((l, k) => {
      if (!(curT >= l.item.start - 0.001 && curT < l.end)) return;
      if (l.kind === 'image') { image(l.file); return; }
      const o = el(l.file + '|L' + k, l.file, false); want.add(o);
      sync(o, Math.max(0, l.item.from + (curT - l.item.start)), 0.3);
      if (!frameMap.has(l.file)) frameMap.set(l.file, o.v);
    });
    B.audio.extra.forEach((x, k) => {
      if (!(curT >= x.at && curT < x.at + x.len)) return;
      const o = el(x.file + '|A' + k, x.file, true); want.add(o);
      sync(o, x.from + (curT - x.at), 0.3);
      if (o.gain && Math.abs(o.gain.gain.value - x.vol) > 1e-3) setGain(o, x.vol);
    });
    for (const o of els.values()) if (!want.has(o)) hold(o);
    // 5. 画：主画面还没准备好就先保留上一帧，免得闪黑
    if (s.kind === 'video' && !(master && ready(master.v))) { report(); return; }
    const fps = B.job.fps || 30;
    const key = Math.floor(curT * fps) + '|' + i;
    if (key !== lastFrameKey) {
      lastFrameKey = key;
      draw(curT, file => {
        const v = frameMap.get(file);
        if (v) return ready(v) ? v : null;
        const im = imgs.get(file);
        return im && im.ok ? im.im : null;
      });
      if (!started) { started = true; send('playing', true); }
    }
    report();
  }
  function draw(t, frame) {
    try { D.drawFrame(g, B, S, t, frame); } catch (e) { console.error(e); }
  }
  function report() {
    const n = now();
    if (n - lastSent >= 0.05) { lastSent = n; send('time', curT); }
  }

  function seekTo(t) {
    t = Math.max(0, Math.min(t, B.duration - 0.01));
    curT = t; anchor(t);
    if (master) hold(master);
    master = null; masterSeg = -1; masterAud = null; lastFrameKey = '';
    if (rate < 0) revStep(0);
  }
  function finish(type, v) {
    if (!alive) return;
    alive = false;
    stopRev();
    for (const o of els.values()) hold(o);
    send(type, v);
  }

  // ---------- 倒放：一帧一帧往回跳，不出声 ----------
  function stopRev() { if (revTimer) { clearInterval(revTimer); revTimer = null; } }
  async function revStep(dt) {
    if (revBusy) return;
    revBusy = true;
    try {
      const t = Math.max(0, curT - dt);
      curT = t;
      if (!revMedia) revMedia = AQRMedia.create(async f => urls[f] || null);
      const frame = await revMedia.gather(D.needs(B, t));
      if (!alive) return;
      draw(t, frame);
      if (!started) { started = true; send('playing', true); }
      send('time', t);
      if (t <= 0) finish('end', 0);
    } catch (e) { console.error(e); }
    finally { revBusy = false; }
  }
  function startRev() {
    stopRev();
    for (const o of els.values()) hold(o);
    master = null; masterSeg = -1; masterAud = null;
    const step = 0.04 * Math.min(16, -rate);
    revTimer = setInterval(() => { if (alive) revStep(step); }, 40);
  }

  function setRate(r) {
    r = +r || 1;
    const was = rate;
    rate = Math.max(-16, Math.min(16, r));
    if (rate < 0) { startRev(); return; }
    stopRev();
    anchor(curT);
    needResched = true;
    for (const o of els.values()) if (!o.v.paused) o.v.playbackRate = Math.max(0.0625, rate);
    if (was <= 0) requestAnimationFrame(tick);
  }

  // ---------- 开始 ----------
  pl.onStart(async o => {
    B = o.B; urls = B.urls || {};
    loop = Array.isArray(o.loop) ? o.loop : null;
    const W = B.job.size.w, H = B.job.size.h;
    cv.width = W; cv.height = H;
    // 字体、水印图片要先准备好
    try {
      await AQRSub.loadFonts({ ...B.job, layers: B.texts.map(x => ({ type: 't', font: x.item.font, size: x.item.size })) });
    } catch {}
    const images = new Map();
    for (const w of B.job.watermark || []) if (w.imageFile) images.set(w.imageFile, await image(w.imageFile).p);
    S = D.shared(B, images);
    try { ac = new AudioContext({ latencyHint: 'interactive' }); ac.resume().catch(() => {}); } catch { ac = null; }
    alive = true;
    curT = Math.max(0, Math.min(+o.t || 0, B.duration - 0.01));
    anchor(curT);
    rate = 1;
    setRate(o.rate == null ? 1 : o.rate);
    if (rate > 0 && !revTimer) requestAnimationFrame(tick);
  });
  pl.onRect(r => {
    cv.style.left = r.x + 'px'; cv.style.top = r.y + 'px';
    cv.style.width = r.w + 'px'; cv.style.height = r.h + 'px';
    window.__ox = +r.ox || 0; window.__oy = +r.oy || 0;
  });
  pl.onSeek(t => { if (alive && B) seekTo(+t || 0); });
  pl.onRate(r => { if (alive && B) setRate(r); });

  // 点一下 = 停；滚轮交回网页（放大缩小预览）
  addEventListener('mousedown', e => { if (e.button === 0) send('click', true); });
  addEventListener('wheel', e => {
    e.preventDefault();
    const mods = [];
    if (e.ctrlKey) mods.push('control'); if (e.shiftKey) mods.push('shift'); if (e.altKey) mods.push('alt'); if (e.metaKey) mods.push('meta');
    send('wheel', { x: (window.__ox || 0) + e.clientX, y: (window.__oy || 0) + e.clientY, dx: e.deltaX, dy: e.deltaY, mods });
  }, { passive: false });
})();
