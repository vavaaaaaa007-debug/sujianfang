// 剪辑引擎 · 时间线（对应 Mac 版 Make.swift 的 MakeJob / Maker 和 MakeBridge.swift 的 makeJob / attachSubs）
// 只做计算：要读文件的事（声音分析、识别缓存）通过 svc 问主程序。
(function () {
  const num = v => { const n = typeof v === 'number' ? v : parseFloat(v); return Number.isFinite(n) ? n : 0; };
  const pairs = a => Array.isArray(a) ? a.filter(x => Array.isArray(x) && x.length === 2).map(x => [num(x[0]), num(x[1])]) : null;
  const obj = v => v && typeof v === 'object' && !Array.isArray(v) ? v : {};
  const COLOR0 = { exposure: 0, brightness: 0, contrast: 1, saturation: 1, temperature: 0, tint: 0 };
  const PIP0 = { shape: 'ellipse', cx: 0.70, cy: 0.26, width: 0.72, aspect: 1.0, radius: 0.12, feather: 0.10, opacity: 1.0, zoom: 1.0, offsetY: 0.0 };
  const STYLE0 = { name: '黄字紫框', font: 'RobotoCondensed-ExtraBold', size: 104, color: '#ffea00', strokeColor: '#000000', strokeWidth: 5, boxEnabled: true, boxColor: '#5a00a3', boxOpacity: 1, boxRadius: 25, padX: 11, padY: 20, posY: 0.71, wrapPercent: 0.82, maxLines: 2, lineSpacing: 24, uppercase: false, anim: 'wipe', animDur: 0.3 };
  const LAYER0 = { type: 'v', kind: 'video', url: null, track: 0, start: 0, from: 0, len: 3, x: 0.5, y: 0.5, scale: 1, opacity: 1, vol: 1, text: '', font: 'RobotoCondensed-ExtraBold', size: 90, color: '#ffffff', strokeColor: '#000000', strokeWidth: 4, box: false, boxColor: '#000000', boxOpacity: 0.6 };
  const REGION0 = { track: -1, shape: 'rect', x: 0.5, y: 0.5, size: 0.4, aspect: 1, zoom: 1, offX: 0, offY: 0, stroke: 0, strokeColor: '#ffffff' };
  const WM0 = { text: '', pos: 'tl', size: 26, color: '#ffffff', textOpacity: 1, bg: '#006894', bgOpacity: 0.85, margin: 28, enabled: true, image: null, width: null, opacity: null };

  /** 缺的字段用默认值；类型不对的也用默认值 */
  function withDefaults(def, v) {
    const o = { ...def }, s = obj(v);
    for (const k of Object.keys(def)) {
      if (!(k in s) || s[k] == null) continue;
      const d = def[k];
      if (d === null || typeof s[k] === typeof d) o[k] = s[k];
    }
    return o;
  }
  const isId = c => Object.keys(COLOR0).every(k => Math.abs(num(c[k]) - COLOR0[k]) < 1e-9);

  function parseXF(v) {
    const d = obj(v), cl = x => Math.min(10, Math.max(0.05, x));
    const n = (a, def) => typeof a === 'number' && Number.isFinite(a) ? a : def;
    return {
      s: cl(n(d.s, 1)), x: n(d.x, 0), y: n(d.y, 0),
      kf: (Array.isArray(d.kf) ? d.kf : []).map(k => ({ t: n(obj(k).t, 0), s: cl(n(obj(k).s, 1)), x: n(obj(k).x, 0), y: n(obj(k).y, 0) })).sort((a, b) => a.t - b.t),
    };
  }
  function xfAt(xf, t) {
    const kf = xf.kf;
    if (!kf.length) return { s: xf.s, x: xf.x, y: xf.y };
    const f = kf[0], l = kf[kf.length - 1];
    if (t <= f.t) return f;
    if (t >= l.t) return l;
    for (let i = 1; i < kf.length; i++) if (t < kf[i].t) {
      const a = kf[i - 1], b = kf[i];
      let p = (t - a.t) / Math.max(0.0001, b.t - a.t);
      p = p * p * (3 - 2 * p);
      return { s: a.s + (b.s - a.s) * p, x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p };
    }
    return l;
  }
  const xfIdentity = xf => !xf.kf.length && Math.abs(xf.s - 1) < 1e-4 && Math.abs(xf.x) < 1e-4 && Math.abs(xf.y) < 1e-4;

  /** 网页传来的设置 → job（只接受软件认识的文件：known = 地址 → 本机路径） */
  function makeJob(o, known, wmImages) {
    const fileOf = u => typeof u === 'string' && known[u] ? known[u] : null;
    const j = {
      clips: [], mode: 'full', bg: null, pip: { ...PIP0 }, watermark: [], subs: [], style: null, size: { w: 1080, h: 1920 }, mute: false,
      order: null, subEdits: {}, layers: [], layout: null, combined: false, bgBy: {}, bgColor: { ...COLOR0 }, bgColorBy: {}, bgFit: [1, 0, 0], bgFitBy: {},
      subEditsBy: {}, subX: {}, subXBy: {}, script: '', scriptBy: {}, scripts: [], scriptInfo: null, scriptInfoBy: {}, vk: null, fps: 24,
    };
    for (const c of Array.isArray(o.clips) ? o.clips : []) {
      if (!c || typeof c !== 'object') continue;
      if (c.kind === 'gap') {
        j.clips.push({ file: null, url: '', isImage: true, isGap: true, color: { ...COLOR0 }, gain: 1, vol: 1, manual: pairs(c.ranges), ranges: [], breaths: [], auto: [0, 0], duration: 0, peaks: [], series: '', xf: parseXF(null) });
        continue;
      }
      const file = fileOf(c.url); if (!file) continue;
      const mc = { file, url: c.url, isImage: c.kind === 'image', isGap: false, color: withDefaults(COLOR0, c.color), gain: 1, vol: 1, manual: pairs(c.ranges), ranges: [], breaths: [], auto: [0, 0], duration: 0, peaks: [], series: typeof c.series === 'string' ? c.series : '', xf: parseXF(c.xf), pipShape: null, pipRaw: null };
      let pr = obj(c.pip); if (!Object.keys(pr).length && typeof c.pipShape === 'string') pr = { shape: c.pipShape };
      const p = {};
      for (const k of ['shape', 'cx', 'cy', 'width', 'aspect', 'radius', 'feather', 'opacity', 'zoom', 'offsetY']) if (k in pr) p[k] = pr[k];
      if (typeof p.shape === 'string' && !['round', 'rect', 'ellipse', 'circle', 'heart'].includes(p.shape)) delete p.shape;
      if (Object.keys(p).length) { mc.pipRaw = p; mc.pipShape = JSON.stringify(Object.keys(p).sort().reduce((a, k) => (a[k] = p[k], a), {})); }
      if (typeof c.vol === 'number') mc.vol = Math.min(2, Math.max(0, c.vol));
      const bs = pairs(c.breaths); if (bs) mc.breaths = bs.filter(b => b[1] - b[0] >= 0.04);
      j.clips.push(mc);
    }
    if (!j.clips.some(c => !c.isGap)) return null;
    j.mode = typeof o.mode === 'string' ? o.mode : 'full';
    j.combined = o.combined === true;
    j.bgColor = withDefaults(COLOR0, o.bgColor);
    for (const [k, v] of Object.entries(obj(o.bgColorBy))) j.bgColorBy[k] = withDefaults(COLOR0, v);
    const fit = v => Array.isArray(v) && v.length === 3 ? v.map(num) : null;
    j.bgFit = fit(o.bgFit) || [1, 0, 0];
    for (const [k, v] of Object.entries(obj(o.bgFitBy))) { const f = fit(v); if (f) j.bgFitBy[k] = f; }
    for (const [k, v] of Object.entries(obj(o.bgBy))) { const f = fileOf(v); if (f) j.bgBy[k] = f; }
    j.subEditsBy = obj(o.subEditsBy);
    j.mute = o.mute === true;
    j.subEdits = obj(o.subEdits);
    j.subX = obj(o.subX);
    j.subXBy = obj(o.subXBy);
    // 文案里的中文（翻译、备注）不要：只用外文配对、做字幕
    const clean = t => AQRText.stripCJK(String(t ?? ''));
    j.script = clean(o.script);
    for (const [k, v] of Object.entries(obj(o.scriptBy))) j.scriptBy[k] = clean(v);
    j.scripts = (Array.isArray(o.scripts) ? o.scripts : []).map(clean).filter(s => s.trim());
    if (Array.isArray(o.order)) j.order = o.order.filter(x => Array.isArray(x) && x.length === 2).map(x => [Math.trunc(num(x[0])), num(x[1])]);
    j.bg = fileOf(o.bg);
    j.pip = withDefaults(PIP0, o.pip);
    if (o.layout && typeof o.layout === 'object') {
      const L = obj(o.layout);
      j.layout = { mode: typeof L.mode === 'string' ? L.mode : 'none', ratio: typeof L.ratio === 'number' ? L.ratio : 0.5, angle: typeof L.angle === 'number' ? L.angle : 0, regions: (Array.isArray(L.regions) ? L.regions : []).map(r => withDefaults(REGION0, r)) };
    }
    // 额外轨道：只接受软件认识的文件
    j.layers = (Array.isArray(o.layers) ? o.layers : []).map(l => withDefaults(LAYER0, l)).filter(l => l.type === 't' || fileOf(l.url)).map(l => ({ ...l, file: l.type === 't' ? null : fileOf(l.url) }));
    j.watermark = (Array.isArray(o.watermark) ? o.watermark : []).map(w => {
      w = withDefaults(WM0, w);
      if (w.image) { const f = wmImages[w.image]; if (f) w.imageFile = f; else { w.image = null; w.enabled = false; } }
      return w;
    });
    if (o.subs === true) { j.style = withDefaults(STYLE0, o.style); j.vk = o.vk && typeof o.vk === 'object' ? o.vk : null; }
    j.trim = typeof o.trim === 'boolean' ? o.trim : true;
    j.normalize = typeof o.normalize === 'boolean' ? o.normalize : true;
    return j;
  }

  /** 每条视频的有声范围（剪气口）和音量 */
  async function prepare(job, svc) {
    const trim = job.trim, normalize = job.normalize;
    const scans = [];
    for (const c of job.clips) {
      if (c.isImage) {
        // 图片：默认放 3 秒，最长 60 秒
        scans.push({ start: 0, end: 3, rms: 0, duration: 60 });
        c.duration = 60; c.auto = [0, 3];
        c.ranges = c.manual ? c.manual.map(r => [Math.max(0, r[0]), Math.min(60, r[1])]).filter(r => r[1] - r[0] >= 0.08).sort((a, b) => a[0] - b[0]) : [[0, 3]];
        c.start = c.ranges.length ? c.ranges[0][0] : 0; c.end = c.ranges.length ? c.ranges[c.ranges.length - 1][1] : 0;
        continue;
      }
      const r = await svc.scan(c.file);
      scans.push(r);
      c.duration = r.duration; c.peaks = r.peaks; c.vdur = r.vdur || r.duration; c.adur = r.adur || 0;
      c.auto = trim ? [r.start, r.end] : [0, r.duration];
      if (c.manual) {
        const d = r.duration > 0 ? r.duration : Infinity;
        c.ranges = c.manual.map(x => [Math.max(0, x[0]), Math.min(d, x[1])]).filter(x => x[1] - x[0] >= 0.08).sort((a, b) => a[0] - b[0]);
      } else if (trim) {
        // 气口只切开、不删：开头静音 | 说话 | 结尾静音，用户检查完再删
        let [a0, a1] = c.auto; const d = r.duration;
        if (a0 < 0.08) a0 = 0;
        if (d - a1 < 0.08) a1 = d;
        c.auto = [a0, a1];
        c.ranges = [[0, a0], [a0, a1], [a1, d]].filter(x => x[1] - x[0] >= 0.04);
      } else c.ranges = [c.auto.slice()];
      // 自动剪气口打开时，说话中间超过 0.60 秒的停顿也算气口
      // 手动改过切点的视频以手动的为准：自动气口只标出来，不再切开
      c.autoGaps = trim ? r.gaps : [];
      if (trim && c.manual == null) c.breaths = c.breaths.concat(r.gaps);
      if (c.breaths.length) {
        const cuts = [...new Set(c.breaths.flat())].sort((a, b) => a - b);
        const out = [];
        for (const x of c.ranges) {
          let a = x[0];
          for (const cut of cuts) if (cut > a + 0.08 && cut < x[1] - 0.08) { out.push([a, cut]); a = cut; }
          out.push([a, x[1]]);
        }
        c.ranges = out;
      }
      c.start = c.ranges.length ? c.ranges[0][0] : 0; c.end = c.ranges.length ? c.ranges[c.ranges.length - 1][1] : 0;
    }
    if (normalize) {
      const rs = scans.map(s => s.rms).filter(v => v > 0).sort((a, b) => a - b);
      if (rs.length) {
        const target = rs[Math.floor(rs.length / 4)];   // 以偏小的那档为准，只把偏大的压下来（不会爆音）
        job.clips.forEach((c, i) => { if (scans[i].rms > 0) c.gain = Math.min(1, Math.max(0.2, target / scans[i].rms)); });
      }
    }
  }

  /** 最终拼接顺序：默认按视频顺序、每条视频里按时间；排过顺序的按排的来 */
  function sequence(job) {
    const def = [];
    job.clips.forEach((c, ci) => c.ranges.forEach(r => def.push([ci, r])));
    const ord = job.order;
    if (!ord || !ord.length) return def;
    const match = o => def.findIndex(d => d[0] === o[0] && (o[1] < 0 || Math.abs(d[1][0] - o[1]) < 0.011));
    const placed = [];
    for (const o of ord) { const i = match(o); if (i >= 0 && !placed.includes(i)) placed.push(i); }
    for (let i = 0; i < def.length; i++) {
      if (placed.includes(i)) continue;
      let pos = 0;
      for (let p = i - 1; p >= 0; p--) { const at = placed.indexOf(p); if (at >= 0) { pos = at + 1; break; } }
      placed.splice(pos, 0, i);
    }
    return placed.map(i => def[i]);
  }

  /** 一条时间线上好几个系列：按系列拆成各自的成片 */
  function split(job) {
    const seq = sequence(job);
    const names = [], segBy = {}, span = {};
    let t = 0;
    let cur = (job.clips.find(c => c.series) || {}).series || '';
    for (const [ci, r] of seq) {
      const c = job.clips[ci];
      if (c.series) cur = c.series;
      const d = Math.max(0.08, r[1] - r[0]);
      if (!segBy[cur]) { names.push(cur); segBy[cur] = []; }
      segBy[cur].push([ci, r]);
      const sp = span[cur] || [t, t + d];
      span[cur] = [Math.min(sp[0], t), t + d];
      t += d;
    }
    return names.map(name => {
      const segs = segBy[name] || [];
      const [ps, pe] = span[name] || [0, 0];
      const j = { ...job, clips: [], order: [], combined: false, subs: [], scriptInfo: null, scriptInfoBy: {} };
      const map = new Map();
      for (const [ci, r] of segs) {
        if (!map.has(ci)) { map.set(ci, j.clips.length); j.clips.push({ ...job.clips[ci], ranges: [], manual: null }); }
        j.clips[map.get(ci)].ranges.push(r);
        j.order.push([map.get(ci), r[0]]);
      }
      for (const c of j.clips) { c.start = Math.min(...c.ranges.map(r => r[0])); c.end = Math.max(...c.ranges.map(r => r[1])); }
      j.bg = job.bgBy[name] || job.bg;
      j.bgColor = job.bgColorBy[name] || job.bgColor;
      j.bgFit = job.bgFitBy[name] || job.bgFit;
      j.subEdits = obj(job.subEditsBy[name]);
      j.subX = obj(job.subXBy[name]);
      j.script = job.scriptBy[name] || '';
      j.layers = job.layers.map(it => {
        const a = Math.max(it.start, ps), b = Math.min(it.start + it.len, pe);
        if (b - a <= 0.03) return null;
        const n = { ...it, start: a - ps, len: b - a };
        if (it.type !== 't' && it.kind !== 'image') n.from = it.from + (a - it.start);
        return n;
      }).filter(Boolean);
      return { name, start: ps, end: pe, job: j };
    });
  }

  /** 识别缓存用的「用了哪些视频、剪在哪里」 */
  function seqKey(job) { return sequence(job).map(([ci, r]) => ({ clip: ci, file: job.clips[ci].file || '', a: r[0], b: r[1] })); }

  /** 搭时间线：每一段画面放在哪、声音怎么接 */
  function build(job) {
    const segs = [], aSegs = [], segInfo = [];
    const starts = new Array(job.clips.length).fill(-1);
    let cursor = 0;
    let lastSer = (job.clips.find(c => c.series) || {}).series || '';
    const bgc = c => { if (c.series) lastSer = c.series; return job.bgColorBy[lastSer] || job.bgColor; };
    for (const [ci, r] of sequence(job)) {
      const c = job.clips[ci];
      if (c.isImage) {
        if (starts[ci] < 0) starts[ci] = cursor;
        const dur = Math.max(0.08, r[1] - r[0]);
        const bgColor = bgc(c);
        segInfo.push([ci, r[0], r[1], cursor]);
        segs.push({ t0: cursor, dur, ci, kind: c.isGap ? 'gap' : 'image', file: c.file, src0: r[0], color: c.color, bgColor, bgFit: job.bgFitBy[lastSer] || job.bgFit, pipShape: c.pipShape, xf: c.xf, srcOff: r[0] - cursor });
        cursor += dur;
        continue;
      }
      if (!(c.vdur > 0)) continue;
      if (starts[ci] < 0) starts[ci] = cursor;
      // 剪到哪里不能超出视频轨本身的长度
      const a = Math.max(0, r[0]), b = Math.min(c.vdur, a + Math.max(0.08, r[1] - r[0]));
      if (b - a <= 0.02) continue;
      const dur = b - a;
      if (c.adur > 0) {
        const aa = Math.max(a, 0), ab = Math.min(b, c.adur);
        if (ab - aa > 0.02) aSegs.push({ ci, file: c.file, a: aa, b: ab, at: cursor + (aa - a), gain: job.mute ? 0 : c.gain * c.vol });
      }
      const bgColor = bgc(c);
      segInfo.push([ci, r[0], r[1], cursor]);
      segs.push({ t0: cursor, dur, ci, kind: 'video', file: c.file, src0: a, color: c.color, bgColor, bgFit: job.bgFitBy[lastSer] || job.bgFit, pipShape: c.pipShape, xf: c.xf, srcOff: r[0] - cursor });
      cursor += dur;
    }
    if (!segs.length) throw new Error('没有可用的视频');
    // 切点淡入淡出：前后两段在原视频里不是接着的，就在切点各淡 12 毫秒，防止「啪」一声
    const joined = (x, y) => x.ci === y.ci && Math.abs(x.b - y.a) < 0.002 && Math.abs(x.at + (x.b - x.a) - y.at) < 0.002;
    aSegs.forEach((s, i) => {
      const room = s.b - s.a > 0.036;
      s.fadeIn = room && s.gain > 0 && (i === 0 || !joined(aSegs[i - 1], s));
      s.fadeOut = room && s.gain > 0 && (i === aSegs.length - 1 || !joined(s, aSegs[i + 1]));
    });
    const total = cursor;
    // 背景：小窗版在背景视频上循环
    const bg = [];
    if (job.mode === 'pip' && job.combined && Object.keys(job.bgBy).length) {
      for (const p of split(job)) { const f = job.bgBy[p.name]; if (f) bg.push({ t0: p.start, t1: Math.min(total, p.end), file: f }); }
    } else if (job.mode === 'pip' && job.bg) bg.push({ t0: 0, t1: total, file: job.bg });
    // 额外轨道（超出成片长度的部分不要）
    const layers = [], texts = [], extraAudio = [];
    for (const it of job.layers.slice().sort((a, b) => a.track - b.track)) {
      const st = Math.max(0, it.start), end = Math.min(total, st + Math.max(0.04, it.len));
      if (end - st <= 0.03) continue;
      if (it.type === 't') { if (String(it.text).trim()) texts.push({ item: it, end }); continue; }
      if (it.type === 'v') layers.push({ item: it, end, file: it.file, kind: it.kind === 'image' ? 'image' : 'video' });
      if (it.kind !== 'image' && it.vol > 0.001) extraAudio.push({ file: it.file, from: Math.max(0, it.from), at: st, len: end - st, vol: Math.min(2, it.vol), type: it.type });
    }
    return { duration: total, clipStarts: starts, segs: segInfo, video: segs, bg, layers, texts, audio: { main: aSegs, extra: extraAudio }, job: renderPart(job) };
  }

  /** 画画面要用到的那部分设置（发给播放窗口 / 导出用） */
  function renderPart(job) {
    return { mode: job.mode, size: job.size, fps: job.fps, pip: job.pip, layout: job.layout, watermark: job.watermark, subs: job.subs, style: job.style, vk: job.vk,
      pipRaw: Object.fromEntries(job.clips.filter(c => c.pipShape).map(c => [c.pipShape, c.pipRaw])) };
  }

  // ---------- 字幕 ----------
  /** 有缓存的识别结果就排好字幕；没识别过返回 false */
  async function attachSubs(j, svc) {
    const st = j.style;
    if (!st) return true;
    if (j.combined) {
      await recoverParts(j, svc);
      let all = [], ok = true;
      for (const p of split(j)) {
        p.job.style = st;
        if (await attachSubs(p.job, svc)) {
          all = all.concat(p.job.subs.map(s => ({ ...s, start: s.start + p.start, end: s.end + p.start, words: s.words.map(w => ({ ...w, start: w.start + p.start, end: w.end + p.start })), part: p.name })));
        } else ok = false;
        if (p.job.scriptInfo) j.scriptInfoBy[p.name] = p.job.scriptInfo;
      }
      j.subs = all;
      return ok;
    }
    const raw = await svc.subsCached(seqKey(j));
    if (!raw) { j.style = null; return false; }
    const T = AQRText;
    const noScript = j.script === '__NONE__';
    let script = noScript || !j.script.trim() ? '' : j.script;
    let pick = null;
    if (!noScript && !script && j.scripts.length) { pick = T.pick(raw, j.scripts); if (pick) script = j.scripts[pick[0]]; }
    let words = raw.map(w => ({ word: T.properFix(w.word), start: w.start, end: w.end }));
    if (script) {
      const r = T.alignStats(script, raw);
      words = r.words.map(w => ({ word: T.properFix(w.word), start: w.start, end: w.end }));
      const info = { matched: r.matched, total: r.total };
      if (pick) { info.pick = pick[0]; info.sim = pick[1]; }
      j.scriptInfo = info;
    } else if (j.scripts.length) j.scriptInfo = noScript ? { off: true } : { none: true };
    const total = j.clips.reduce((s, c) => s + c.ranges.reduce((a, r) => a + (r[1] - r[0]), 0), 0);
    const vk = j.vk ? AQRSub.vkStyle(j.vk) : null;
    let segs = vk ? AQRSub.vkSegments(words, vk, total) : AQRSub.oldSegments(words, st, j.size.w, total);
    segs.forEach(s => { s.key = s.start.toFixed(2); });   // 原来的开始时间 = 这一屏的身份
    const retext = (sg, t) => {
      if (vk) { const n = AQRSub.vkRetext(sg, t, vk); n.key = sg.key; return n; }
      const n = { ...sg };
      n.text = (AQRSub.oldLayout(t.replace(/\n/g, ' '), st, j.size.w * st.wrapPercent)[0] || [t]).join('\n');
      if (t.includes('\n')) n.text = t;
      return n;
    };
    // 套用手动改过的字幕（按开始时间对上），改成空 = 删掉这一屏
    const edits = Object.entries(obj(j.subEdits));
    if (edits.length) {
      segs = segs.map(sg => {
        const e = edits.find(([k]) => Math.abs((parseFloat(k) || -9) - sg.start) < 0.06);
        if (!e) return sg;
        const t = String(e[1]).trim();
        return t ? retext(sg, t) : null;
      }).filter(Boolean);
    }
    // 两屏之间空不到 1.2 秒：上一屏一直留到下一屏出来
    for (let i = 0; i < segs.length - 1; i++) { const gap = segs[i + 1].start - segs[i].end; if (gap > 0 && gap < 1.2) segs[i].end = segs[i + 1].start; }
    // 手动拖过的字幕时间
    const times = obj(obj(j.subX).times);
    for (let i = 0; i < segs.length; i++) {
      const v = times[segs[i].key];
      if (!Array.isArray(v) || v.length !== 2) continue;
      const a = num(v[0]), b = num(v[1]);
      if (b - a >= 0.1) segs[i] = retime(segs[i], a, b);
    }
    // 新加的字幕
    (Array.isArray(obj(j.subX).adds) ? j.subX.adds : []).forEach((ad, n) => {
      const a = num(obj(ad).s), b = num(obj(ad).e), t = String(obj(ad).text ?? '').trim();
      if (b - a < 0.1 || !t) return;
      let sg = { start: a, end: b, text: t, words: [{ word: t, start: a, end: b }] };
      sg = retext(sg, t); sg.start = a; sg.end = b; sg.key = '+' + n;
      segs.push(sg);
    });
    segs.sort((a, b) => a.start - b.start);
    const P = ',.，。、;；';
    if (j.vk && j.vk.strip_end_punct === true) {
      for (const s of segs) {
        while (s.text && P.includes(s.text[s.text.length - 1])) s.text = s.text.slice(0, -1);
        const w = s.words[s.words.length - 1];
        if (w) while (w.word.length > 1 && P.includes(w.word[w.word.length - 1])) w.word = w.word.slice(0, -1);
      }
    }
    if (j.vk && j.vk.strip_all_punct) {
      for (const s of segs) {
        s.text = s.text.split('\n').map(line => line.split(' ').map(T.noPunct).filter(Boolean).join(' ')).filter(Boolean).join('\n');
        s.words = s.words.map(w => ({ ...w, word: T.noPunct(w.word) })).filter(w => w.word);
      }
      segs = segs.filter(s => s.text);
    }
    j.subs = segs;
    return true;
  }
  function retime(s, a, b) {
    const d0 = Math.max(0.01, s.end - s.start), k = (b - a) / d0;
    return { ...s, start: a, end: b, words: s.words.map(w => ({ ...w, start: a + (w.start - s.start) * k, end: a + (w.end - s.start) * k })) };
  }
  /** 整条时间线以前一起识别过：按每个系列的时间段切出来存成这个系列的结果，不用重新识别 */
  async function recoverParts(j, svc) {
    if (!j.combined) return;
    const parts = split(j);
    const miss = [];
    for (const p of parts) if (!(await svc.subsCached(seqKey(p.job)))) miss.push(p);
    if (!miss.length) return;
    const all = await svc.subsCached(seqKey(j));
    if (!all) return;
    for (const p of miss) {
      const ws = all.filter(w => w.start >= p.start - 0.01 && w.start < p.end - 0.01).map(w => ({ word: w.word, start: Math.max(0, w.start - p.start), end: Math.max(0, w.end - p.start) }));
      if (ws.length) await svc.subsStore(seqKey(p.job), ws);
    }
  }

  window.AQRModel = { makeJob, prepare, sequence, split, build, attachSubs, recoverParts, seqKey, xfAt, xfIdentity, isId, COLOR0, PIP0, num };
})();
