// 剪辑引擎 · 每一帧怎么画（对应 Mac 版 Make.swift 的 MakeCompositor / Overlay 和 VKSub.swift 的 VKRenderer）
// 坐标一律左上角为原点、往下为正。
(function () {
  const { hex, vkStyle, vkFont, metrics, measure, ease } = AQRSub;
  const M = AQRModel;
  const canvas = (w, h) => { const c = document.createElement('canvas'); c.width = Math.max(1, Math.ceil(w)); c.height = Math.max(1, Math.ceil(h)); return c; };

  // ---------- 调色（一个 SVG 颜色矩阵滤镜） ----------
  const svgNS = 'http://www.w3.org/2000/svg';
  let svgRoot = null; const filterIds = new Map();
  function mul(a, b) {   // 4×5 颜色矩阵相乘：先 b 后 a
    const o = new Array(20).fill(0);
    for (let r = 0; r < 4; r++) {
      for (let c = 0; c < 4; c++) { let s = 0; for (let k = 0; k < 4; k++) s += a[r * 5 + k] * b[k * 5 + c]; o[r * 5 + c] = s; }
      let s = a[r * 5 + 4]; for (let k = 0; k < 4; k++) s += a[r * 5 + k] * b[k * 5 + 4]; o[r * 5 + 4] = s;
    }
    return o;
  }
  const diag = (r, g, b) => [r, 0, 0, 0, 0, 0, g, 0, 0, 0, 0, 0, b, 0, 0, 0, 0, 0, 1, 0];
  function colorMatrix(c) {
    let m = diag(1, 1, 1);
    if (c.exposure) { const k = Math.pow(2, c.exposure); m = mul(diag(k, k, k), m); }
    if (c.temperature || c.tint) {
      // 色温：正 = 更暖（红多蓝少）；色调：正 = 偏品红（绿少）
      const x = c.temperature / 2000, y = c.tint / 50;
      m = mul(diag(1 + 0.18 * x, 1 - 0.12 * y, 1 - 0.22 * x), m);
    }
    if (c.saturation !== 1) {
      const s = c.saturation, lr = 0.2126, lg = 0.7152, lb = 0.0722;
      m = mul([lr * (1 - s) + s, lg * (1 - s), lb * (1 - s), 0, 0, lr * (1 - s), lg * (1 - s) + s, lb * (1 - s), 0, 0, lr * (1 - s), lg * (1 - s), lb * (1 - s) + s, 0, 0, 0, 0, 0, 1, 0], m);
    }
    if (c.brightness) { const b = c.brightness; m = mul([1, 0, 0, 0, b, 0, 1, 0, 0, b, 0, 0, 1, 0, b, 0, 0, 0, 1, 0], m); }
    if (c.contrast !== 1) { const k = c.contrast, o = 0.5 * (1 - k); m = mul([k, 0, 0, 0, o, 0, k, 0, 0, o, 0, 0, k, 0, o, 0, 0, 0, 1, 0], m); }
    return m;
  }
  function colorFilter(c) {
    if (!c || M.isId(c)) return 'none';
    const key = JSON.stringify([c.exposure, c.brightness, c.contrast, c.saturation, c.temperature, c.tint]);
    if (filterIds.has(key)) return filterIds.get(key);
    if (!svgRoot) { svgRoot = document.createElementNS(svgNS, 'svg'); svgRoot.setAttribute('width', 0); svgRoot.setAttribute('height', 0); svgRoot.style.position = 'absolute'; document.body.appendChild(svgRoot); }
    const id = 'cf' + filterIds.size;
    const f = document.createElementNS(svgNS, 'filter'); f.id = id; f.setAttribute('color-interpolation-filters', 'sRGB');
    const cm = document.createElementNS(svgNS, 'feColorMatrix'); cm.setAttribute('type', 'matrix'); cm.setAttribute('values', colorMatrix(c).map(v => +v.toFixed(5)).join(' '));
    f.appendChild(cm); svgRoot.appendChild(f);
    const v = `url(#${id})`; filterIds.set(key, v); return v;
  }

  // ---------- 形状 ----------
  function shapePath(shape, r) {
    const p = new Path2D(), mx = r.x + r.w / 2, my = r.y + r.h / 2;
    const poly = (n, star) => {
      const cnt = star ? n * 2 : n;
      for (let i = 0; i < cnt; i++) {
        const a = -Math.PI / 2 + i * 2 * Math.PI / cnt, k = star && i % 2 === 1 ? 0.45 : 1;
        const x = mx + Math.cos(a) * r.w / 2 * k, y = my + Math.sin(a) * r.h / 2 * k;
        i ? p.lineTo(x, y) : p.moveTo(x, y);
      }
      p.closePath();
    };
    const lines = pts => { pts.forEach(([x, y], i) => i ? p.lineTo(x, y) : p.moveTo(x, y)); p.closePath(); };
    switch (shape) {
      case 'round': { const rad = Math.min(r.w, r.h) * 0.14; p.roundRect(r.x, r.y, r.w, r.h, rad); break; }
      case 'circle': case 'ellipse': p.ellipse(mx, my, r.w / 2, r.h / 2, 0, 0, Math.PI * 2); break;
      case 'triangle': lines([[mx, r.y], [r.x + r.w, r.y + r.h], [r.x, r.y + r.h]]); break;
      case 'diamond': lines([[mx, r.y], [r.x + r.w, my], [mx, r.y + r.h], [r.x, my]]); break;
      case 'pentagon': poly(5); break;
      case 'hexagon': poly(6); break;
      case 'star': poly(5, true); break;
      case 'trapezoid': lines([[r.x + r.w * 0.2, r.y], [r.x + r.w * 0.8, r.y], [r.x + r.w, r.y + r.h], [r.x, r.y + r.h]]); break;
      default: p.rect(r.x, r.y, r.w, r.h);
    }
    return p;
  }

  /** 分区布局：每个区的形状 */
  function layoutPaths(L, W, H) {
    const r = Math.min(0.9, Math.max(0.1, L.ratio));
    const R = (x, y, w, h) => ({ path: shapePath('rect', { x, y, w, h }), box: { x, y, w, h } });
    switch (L.mode) {
      case 'tb': return [R(0, 0, W, H * r), R(0, H * r, W, H * (1 - r))];
      case 't2b1': return [R(0, 0, W / 2, H * r), R(W / 2, 0, W / 2, H * r), R(0, H * r, W, H * (1 - r))];
      case 't1b2': return [R(0, 0, W, H * r), R(0, H * r, W / 2, H * (1 - r)), R(W / 2, H * r, W / 2, H * (1 - r))];
      case 'quad': return [R(0, 0, W / 2, H * r), R(W / 2, 0, W / 2, H * r), R(0, H * r, W / 2, H * (1 - r)), R(W / 2, H * r, W / 2, H * (1 - r))];
      case 'diag': {
        const a = Math.max(-60, Math.min(60, L.angle)) * Math.PI / 180, cy = H * r, dy = Math.tan(a) * W / 2;
        const yl = cy + dy, yr = cy - dy;
        const top = new Path2D(); top.moveTo(0, 0); top.lineTo(W, 0); top.lineTo(W, yr); top.lineTo(0, yl); top.closePath();
        const bot = new Path2D(); bot.moveTo(0, yl); bot.lineTo(W, yr); bot.lineTo(W, H); bot.lineTo(0, H); bot.closePath();
        return [{ path: top, box: { x: 0, y: 0, w: W, h: Math.max(yl, yr) } }, { path: bot, box: { x: 0, y: Math.min(yl, yr), w: W, h: H - Math.min(yl, yr) } }];
      }
      case 'pip': {
        const out = [R(0, 0, W, H)];
        for (const g of L.regions.slice(1)) {
          const w = W * Math.max(0.05, Math.min(1.5, g.size));
          const h = ['square', 'circle'].includes(g.shape) ? w : w * Math.max(0.2, Math.min(4, g.aspect));
          const box = { x: W * g.x - w / 2, y: H * g.y - h / 2, w, h };
          out.push({ path: shapePath(g.shape, box), box });
        }
        return out;
      }
      default: return [];
    }
  }

  /** 小窗：位置和羽化过的形状遮罩 */
  function pipGeo(cfg, W, H) {
    const w = W * cfg.width, aspect = cfg.aspect > 0 ? cfg.aspect : 16 / 9;
    const h = cfg.shape === 'circle' ? w : w * aspect;
    const r = { x: W * cfg.cx - w / 2, y: H * cfg.cy - h / 2, w, h };
    const short = Math.min(w, h), feather = cfg.feather * short;
    const ins = { x: r.x + feather * 0.9, y: r.y + feather * 0.9, w: r.w - feather * 1.8, h: r.h - feather * 1.8 };
    let path;
    if (cfg.shape === 'rect') path = shapePath('rect', ins);
    else if (cfg.shape === 'ellipse') path = shapePath('ellipse', ins);
    else if (cfg.shape === 'circle') { const s = Math.min(ins.w, ins.h); path = shapePath('ellipse', { x: ins.x + ins.w / 2 - s / 2, y: ins.y + ins.h / 2 - s / 2, w: s, h: s }); }
    else if (cfg.shape === 'heart') {
      // 心形（和 Mac 版同一条曲线，换成左上角坐标）
      const q = ins, X = x => x, Y = yb => q.y + q.h - (yb - q.y);   // Mac 版是左下原点
      const p = new Path2D(), mx = q.x + q.w / 2;
      p.moveTo(mx, Y(q.y));
      p.bezierCurveTo(mx - q.w * 0.12, Y(q.y + q.h * 0.18), q.x, Y(q.y + q.h * 0.40), q.x, Y(q.y + q.h * 0.68));
      p.bezierCurveTo(q.x, Y(q.y + q.h + q.h * 0.02), mx - q.w * 0.05, Y(q.y + q.h), mx, Y(q.y + q.h * 0.80));
      p.bezierCurveTo(mx + q.w * 0.05, Y(q.y + q.h), q.x + q.w, Y(q.y + q.h + q.h * 0.02), q.x + q.w, Y(q.y + q.h * 0.68));
      p.bezierCurveTo(q.x + q.w, Y(q.y + q.h * 0.40), mx + q.w * 0.12, Y(q.y + q.h * 0.18), mx, Y(q.y));
      p.closePath(); void X;
      path = p;
    } else { const rr = Math.min(cfg.radius * short, Math.min(ins.w, ins.h) / 2); path = new Path2D(); path.roundRect(ins.x, ins.y, ins.w, ins.h, Math.max(0, rr)); }
    const m = canvas(W, H), g = m.getContext('2d');
    if (feather > 0.5) g.filter = `blur(${feather / 2.2}px)`;
    g.fillStyle = `rgba(255,255,255,${cfg.opacity})`;
    g.fill(path);
    return { rect: r, mask: m };
  }

  // ---------- 画到画布上的小工具 ----------
  const dims = s => s ? (s.videoWidth ? [s.videoWidth, s.videoHeight] : s.naturalWidth ? [s.naturalWidth, s.naturalHeight] : [s.width || 0, s.height || 0]) : [0, 0];
  /** 等比铺满 rect（多出来的裁掉）；off 是占画面宽高的比例，往右 / 往下为正 */
  function fillInto(ctx, src, r, zoom = 1, offX = 0, offY = 0, filter = 'none') {
    const [sw, sh] = dims(src); if (!sw || !sh) return;
    const s = Math.max(r.w / sw, r.h / sh) * Math.max(zoom, 0.1);
    const w = sw * s, h = sh * s;
    const x = r.x + r.w / 2 - w / 2 + offX * w, y = r.y + r.h / 2 - h / 2 + offY * h;
    ctx.save(); ctx.beginPath(); ctx.rect(r.x, r.y, r.w, r.h); ctx.clip();
    ctx.filter = filter; ctx.drawImage(src, x, y, w, h);
    ctx.restore();
  }

  // ---------- 文字块（旧样式字幕、文字图层） ----------
  function textBlock(lines, st) {
    const font = AQRFonts.psFont(st.font, st.size);
    const { asc, desc } = metrics(font);
    const th = asc + desc, padX = st.padX, padY = st.padY, boxH = th + padY * 2;
    const gap = st.lineSpacing - padY * 2 < 0 ? st.lineSpacing * 0.3 : st.lineSpacing - padY;
    const txt = lines.map(l => st.uppercase ? l.toUpperCase() : l);
    const widths = txt.map(l => measure(l, font));
    const stroke = st.strokeWidth;
    const W = Math.ceil(Math.max(...widths, 0) + padX * 2 + stroke * 2 + 4);
    const H = Math.ceil(txt.length * boxH + Math.max(0, txt.length - 1) * gap + stroke * 2 + 4);
    if (W <= 4 || H <= 4) return null;
    const c = canvas(W, H), g = c.getContext('2d');
    g.font = font; g.textBaseline = 'alphabetic';
    txt.forEach((l, i) => {
      const lw = widths[i];
      const y = stroke + 2 + i * (boxH + gap);
      const bx = (W - lw - padX * 2) / 2;
      if (st.boxEnabled) {
        g.fillStyle = hex(st.boxColor, st.boxOpacity);
        g.beginPath(); g.roundRect(bx, y, lw + padX * 2, boxH, Math.min(st.boxRadius, boxH / 2)); g.fill();
      }
      const bl = y + padY + asc;
      if (stroke > 0) { g.lineWidth = stroke * 2; g.lineJoin = 'round'; g.strokeStyle = hex(st.strokeColor); g.strokeText(l, bx + padX, bl); }
      g.fillStyle = hex(st.color); g.fillText(l, bx + padX, bl);
    });
    return c;
  }

  // ---------- 水印 ----------
  function watermark(items, W, H, images) {
    const on = items.filter(it => it.enabled && (it.imageFile || String(it.text).trim()));
    if (!on.length) return null;
    const c = canvas(W, H), g = c.getContext('2d');
    for (const it of on) {
      const m = it.margin;
      if (it.imageFile) {
        const img = images.get(it.imageFile); const [iw, ih] = dims(img);
        if (!iw) continue;
        const w = (it.width ?? 200) * W / 1080, h = w * ih / iw;
        const pos = { 'top-bar': [(W - w) / 2, m], 'bottom-bar': [(W - w) / 2, H - h - m], tr: [W - w - m, m], bl: [m, H - h - m], br: [W - w - m, H - h - m], center: [(W - w) / 2, (H - h) / 2] }[it.pos] || [m, m];
        g.save(); g.globalAlpha = it.opacity ?? 1; g.imageSmoothingQuality = 'high'; g.drawImage(img, pos[0], pos[1], w, h); g.restore();
        continue;
      }
      const font = AQRFonts.psFont('Helvetica-Bold', it.size);
      const { asc, desc } = metrics(font);
      g.font = font;
      const tw = g.measureText(it.text).width, th = asc + desc;
      const padX = it.size * 0.55, padY = it.size * 0.38, bw = tw + padX * 2, bh = th + padY * 2;
      const box = { 'top-bar': [0, m, W, bh], 'bottom-bar': [0, H - m - bh, W, bh], tr: [W - bw - m, m, bw, bh], bl: [m, H - m - bh, bw, bh], br: [W - bw - m, H - m - bh, bw, bh] }[it.pos] || [m, m, bw, bh];
      const bar = it.pos.endsWith('bar');
      if (it.bgOpacity > 0) {
        g.fillStyle = hex(it.bg, it.bgOpacity);
        g.beginPath(); g.roundRect(box[0], box[1], box[2], box[3], bar ? 0 : Math.min(box[3] * 0.35, 14)); g.fill();
      }
      g.fillStyle = hex(it.color, it.textOpacity);
      g.fillText(it.text, bar ? (W - tw) / 2 : box[0] + padX, box[1] + padY + asc);
    }
    return c;
  }

  // ---------- VideoKit 风格字幕 ----------
  function vkRenderer(styleObj, W, H) {
    const st = vkStyle(styleObj);
    const k = W / 1080;
    const F = st.n('fontsize', 74) * k;
    const font = vkFont(st, k);
    const kern = st.n('letter_spacing', 0) * k;
    const lineH = F * 1.2, gap = st.n('line_spacing', 0) * k;

    function lay(seg) {
      const rows = seg.text.split('\n').map(r => r.split(' ').filter(Boolean));
      const lines = [], words = [];
      for (const r of rows) { const l = []; for (const w of r) { l.push(words.length); words.push(w); } if (l.length) lines.push(l); }
      const widths = words.map(w => measure(st.tx(w), font, kern));
      const sp = measure(' ', font, kern) + st.n('word_spacing', 0) * k;
      return { lines, words, widths, sp };
    }
    function active(seg, t, count) {
      const ws = seg.words || [];
      if (ws.length !== count || !count) return -1;
      for (let i = 0; i < count; i++) if (t >= ws[i].start && (i === count - 1 ? t <= ws[i].end : t < ws[i].end)) return i;
      for (let i = count - 1; i >= 0; i--) if (t >= ws[i].start - 1e-6) return i;
      return 0;
    }

    /** 画出一屏（坐标是整个画面）。boxFrac 不为空 = 只画底条，铺到这个进度 */
    function render(g, seg, L, act, pop, wordPop, boxWipe, boxFrac) {
      const hl = st.b('highlight_enabled', true) && st.b('karaoke_highlight', true);
      const hScale = st.b('highlight_scale_enabled', false) ? Math.max(0.5, Math.min(3, st.n('highlight_scale', 125) / 100)) : 1;
      const push = st.b('highlight_push_apart', true);
      const wScale = i => {
        let s = 1;
        if (i === act) s *= hScale;
        if (wordPop && i === act && pop >= 0) {
          const lo = st.n('word_pop_random_pulse_min_scale', 0.6), hi = st.n('word_pop_random_pulse_max_scale', 1.18);
          s *= pop < 0.6 ? lo + (hi - lo) * ease('ease_out', pop / 0.6) : hi - (hi - 1) * ease('ease_out', (pop - 0.6) / 0.4);
        }
        return s;
      };
      const { widths, sp } = L;
      const effW = L.lines.map(l => l.reduce((a, i) => a + widths[i] * (push ? wScale(i) : 1), 0) + sp * Math.max(0, l.length - 1));
      const blockW = Math.max(0, ...effW);
      const blockH = L.lines.length * lineH + Math.max(0, L.lines.length - 1) * gap;
      const cx = W * st.n('pos_x', 0.5), cyTop = H * st.n('pos_y', 0.5);
      const va = st.s('valign', 'middle');
      const top = va === 'top' ? cyTop : va === 'bottom' ? cyTop - blockH : cyTop - blockH / 2;
      const align = st.s('text_align', 'center');
      const lineX = li => align === 'left' ? cx - blockW / 2 : align === 'right' ? cx + blockW / 2 - effW[li] : cx - effW[li] / 2;
      const rects = new Array(L.words.length);
      L.lines.forEach((l, li) => {
        let x = lineX(li); const y = top + li * (lineH + gap);
        for (const i of l) { const w = widths[i] * (push ? wScale(i) : 1); rects[i] = { x, y, w, h: lineH }; x += w + sp; }
      });
      const padX = st.n('box_padding_x', 12) * k, padY = st.n('box_padding_y', 8) * k;
      const bw = st.b('use_stroke', true) ? st.n('border_width', 3) * k : 0;
      const shBlur = st.n('shadow_blur', 4) * k, glowR = st.n('glow_radius', 0) * k;
      const boxDX = st.n('box_offset_x', 0) * k, boxDY = st.n('box_offset_y', 0) * k;
      const rr = (x, y, w, h, rad) => { g.roundRect(x, y, w, h, Math.max(0, Math.min(rad, h / 2, w / 2))); };

      if (boxFrac != null) {
        // 每行一条底条（不连在一起），所有行的宽度接成一条进度，从第一行左边扫到最后一行右边
        g.fillStyle = hex(st.s('color_bg', '#000000'), st.alpha('opacity_bg', 150));
        const rad = st.n('box_radius', 0) * k;
        const slabs = L.lines.map((_, li) => ({ x: lineX(li) - padX + boxDX, y: top + li * (lineH + gap) - padY + boxDY, w: effW[li] + padX * 2, h: lineH + padY * 2 }));
        const minGap = Math.max(4, Math.round(F * 0.10)), minHalf = Math.max(8, F * 0.35);
        for (let i = 0; i < slabs.length - 1; i++) {
          const a = slabs[i], b = slabs[i + 1];
          if (b.y - (a.y + a.h) < minGap) {
            const mid = (a.y + a.h + b.y) / 2;
            const bot = Math.max(a.y + minHalf, mid - minGap / 2), t2 = Math.min(b.y + b.h - minHalf, mid + minGap / 2);
            a.h = bot - a.y; b.h = b.y + b.h - t2; b.y = t2;
          }
        }
        let left = boxFrac * slabs.reduce((s, r) => s + r.w, 0);
        g.beginPath();
        for (const r of slabs) { const w = Math.min(r.w, left); left -= r.w; if (w <= 0.5) break; rr(r.x, r.y, w, r.h, rad); }
        g.fill();
        return;
      }
      if (st.b('use_box', false) && !boxWipe) {
        g.fillStyle = hex(st.s('color_bg', '#000000'), st.alpha('opacity_bg', 150));
        const rad = st.n('box_radius', 8) * k;
        g.beginPath();
        if (st.b('box_adaptive_width', false) || st.s('anim_in_type', '') === 'box_wipe') {
          L.lines.forEach((_, li) => rr(lineX(li) - padX + boxDX, top + li * (lineH + gap) - padY + boxDY, effW[li] + padX * 2, lineH + padY * 2, rad));
        } else rr(cx - blockW / 2 - padX + boxDX, top - padY + boxDY, blockW + padX * 2, blockH + padY * 2, rad);
        g.fill('nonzero');
      }
      if (st.b('dynamic_box', false) && act >= 0 && act < rects.length) {
        const p = st.n('high_padding', 4) * k, rad = st.n('dynamic_radius', 6) * k, r = rects[act];
        g.fillStyle = hex(st.s('color_high_bg', '#FFD700'), st.alpha('opacity_high_bg', 0.3));
        g.beginPath(); rr(r.x - p, r.y - p, r.w + p * 2, r.h + p * 2, rad); g.fill();
      }
      const { asc, desc } = metrics(font);
      const hide = st.b('hide_until_spoken', false) || wordPop;
      const unread = wordPop ? 0 : Math.max(0, Math.min(1, st.n('unread_opacity', 0) / 100));
      const inclPunct = st.b('highlight_include_punctuation', false);
      const textGrad = st.b('text_gradient_enabled', false) ? st.colors('text_gradient_colors') : [];
      const highGrad = st.b('high_gradient_enabled', false) ? st.colors('high_gradient_colors') : [];
      const textCol = hex(st.s('color_text', '#FFFFFF')), highCol = hex(st.s('color_high', '#FFD700'));
      const outline = hex(st.s('color_outline', '#000000'), st.alpha('opacity_outline', 255));
      const shadowCol = hex(st.s('color_shadow', '#000000'), st.alpha('opacity_shadow', 150));
      const shX = st.n('shadow_offset_x', 0) * k, shY = st.n('shadow_offset_y', 2) * k;
      const hasShadow = shBlur > 0 || shX !== 0 || shY !== 0;
      const wordAlpha = i => (hide && (act < 0 || i > act)) ? unread : 1;

      function drawWord(c, i, pass) {
        const a = wordAlpha(i); if (a <= 0.001) return;
        const word = st.tx(L.words[i]), s = wScale(i), r = rects[i];
        c.save(); c.globalAlpha *= a;
        const baseline = r.y + (lineH - (asc + desc)) / 2 + asc;
        const cxw = r.x + r.w / 2, cyw = baseline - (asc - desc) / 2;
        if (s !== 1) { c.translate(cxw, cyw); c.scale(s, s); c.translate(-cxw, -cyw); }
        const ox = cxw - widths[i] / 2;
        const isAct = hl && i === act;
        let core = word, tail = '';
        if (isAct && !inclPunct) while (core.length > 1 && ',.!?;:…"\'”’)'.includes(core[core.length - 1])) { tail = core[core.length - 1] + tail; core = core.slice(0, -1); }
        const pieces = tail ? [[core, true], [tail, false]] : [[word, isAct]];
        c.font = font; c.letterSpacing = kern + 'px'; c.textBaseline = 'alphabetic';
        let x = ox;
        for (const [txt, high] of pieces) {
          const pw = c.measureText(txt).width;
          if (pass === 0) {
            if (bw > 0) { c.lineWidth = bw * 2; c.lineJoin = 'round'; c.strokeStyle = outline; c.strokeText(txt, x, baseline); }
          } else {
            const grad = high ? highGrad : textGrad;
            if (grad.length >= 2) {
              let gr;
              const li = L.lines.findIndex(l => l.includes(i));
              if (!high && st.s('text_gradient_scope', 'line') === 'line' && li >= 0) gr = { x: lineX(li), y: r.y, w: effW[li], h: lineH };
              else gr = { x, y: baseline - asc, w: pw, h: asc + desc };
              const vertical = (high ? st.s('high_gradient_direction', 'horizontal') : st.s('text_gradient_direction', 'horizontal')) === 'vertical';
              const lg = vertical ? c.createLinearGradient(gr.x + gr.w / 2, gr.y, gr.x + gr.w / 2, gr.y + gr.h) : c.createLinearGradient(gr.x, gr.y, gr.x + gr.w, gr.y);
              grad.forEach((col, gi) => lg.addColorStop(gi / (grad.length - 1), hex(col)));
              c.fillStyle = lg;
            } else c.fillStyle = high ? highCol : textCol;
            c.fillText(txt, x, baseline);
          }
          x += pw;
        }
        c.restore();
      }
      const layer = pass => { const c = canvas(W, H), cg = c.getContext('2d'); for (let i = 0; i < L.words.length; i++) drawWord(cg, i, pass); return c; };
      // 发光：先在字后面画一层模糊的光
      if (glowR > 0) {
        const l = layer(bw > 0 ? 0 : 1);
        g.save(); g.shadowColor = hex(st.s('glow_color', '#FFFFFF'), st.alpha('glow_opacity', 1)); g.shadowBlur = glowR;
        g.drawImage(l, 0, 0); g.drawImage(l, 0, 0); g.restore();
      }
      // 先画全部描边（带阴影），再画全部填色：描边不会压到别的字上
      if (bw > 0 || hasShadow) {
        const l = layer(bw > 0 ? 0 : 1);
        g.save();
        if (hasShadow) { g.shadowColor = shadowCol; g.shadowBlur = shBlur; g.shadowOffsetX = shX; g.shadowOffsetY = shY; }
        g.drawImage(l, 0, 0); g.restore();
      }
      for (let i = 0; i < L.words.length; i++) drawWord(g, i, 1);
      if (st.b('underline_all', false)) {
        g.fillStyle = textCol;
        for (const l of L.lines) {
          if (!l.length) continue;
          const r0 = rects[l[0]], r1 = rects[l[l.length - 1]];
          g.fillRect(r0.x, r0.y + (lineH + asc + desc) / 2 + F * 0.05, r1.x + r1.w - r0.x, Math.max(2, F * 0.06));
        }
      }
      if (st.b('use_underline', false) && act >= 0 && act < rects.length && wordAlpha(act) > 0) {
        const r = rects[act], h = Math.max(3, F * 0.08);
        g.fillStyle = hex(st.s('color_underline', '#FFD700'));
        g.beginPath(); g.roundRect(r.x, r.y + (lineH + asc + desc) / 2 + F * 0.06, r.w, h, h / 2); g.fill();
      }
      return { cx, cy: top + blockH / 2 };
    }

    /** 把 t 时刻这一屏画到 ctx 上 */
    function draw(ctx, seg, t) {
      const L = lay(seg);
      if (!L.words.length) return;
      const act = active(seg, t, L.words.length);
      const inType = st.s('anim_in_type', 'fade'), outType = st.s('anim_out_type', 'fade');
      const wordPop = inType === 'word_pop_random_pulse';
      let pop = -1;
      if (wordPop && act >= 0 && act < seg.words.length) {
        const d = st.n('word_pop_random_pulse_duration', 0.22);
        const p = (t - seg.words[act].start) / Math.max(0.05, d);
        if (p < 1) pop = Math.round(p * 20) / 20;
      }
      const boxWipe = st.b('box_wipe_enabled', false) || inType === 'box_wipe';
      const c = canvas(W, H), g = c.getContext('2d');
      if (boxWipe) {
        const raw = Math.max(0, Math.min(1, (t - seg.start) / Math.max(0.001, seg.end - seg.start)));
        render(g, seg, L, act, pop, wordPop, true, 0.04 + 0.96 * raw);   // 一出现就先露一小截，不会是空的
      }
      const ctr = render(g, seg, L, act, pop, wordPop, boxWipe, null);
      // 整屏的出场 / 退场动画
      let alpha = 1, scale = 1, dx = 0, dy = 0;
      const inD = st.n('anim_in_duration', 0.3), outD = st.n('anim_out_duration', 0.25);
      const pin = inD > 0 ? (t - seg.start) / inD : 1, pout = outD > 0 ? (seg.end - t) / outD : 1;
      const apply = (type, p0, easing) => {
        if (p0 >= 1) return;
        const p = ease(easing, p0);
        switch (type) {
          case 'fade': alpha *= Math.max(0, p); break;
          case 'pop': { const s = p0 < 0.7 ? 0.6 + 0.55 * ease('ease_out', p0 / 0.7) : 1.15 - 0.15 * ease('ease_out', (p0 - 0.7) / 0.3); scale *= s; alpha *= Math.min(1, p0 * 2.5); break; }
          case 'slide_up': dy += (1 - p) * 80; alpha *= Math.min(1, p0 * 2); break;     // 从下往上滑进来
          case 'slide_down': dy -= (1 - p) * 80; alpha *= Math.min(1, p0 * 2); break;
          case 'slide_left': dx += (1 - p) * 80; alpha *= Math.min(1, p0 * 2); break;
          case 'slide_right': dx -= (1 - p) * 80; alpha *= Math.min(1, p0 * 2); break;
          case 'zoom': scale *= 0.5 + 0.5 * p; alpha *= p; break;
          default: break;
        }
      };
      if (!wordPop) apply(inType, pin, st.s('anim_in_easing', 'ease_out'));
      else if (pin < 1) apply('fade', Math.min(1, pin * 3), 'linear');
      apply(outType === 'slide_up' ? 'slide_down' : outType === 'slide_down' ? 'slide_up' : outType, pout, st.s('anim_out_easing', 'ease_in_out'));
      if (alpha <= 0.001) return;
      ctx.save();
      ctx.globalAlpha = Math.max(0, Math.min(1, alpha));
      ctx.translate(dx, dy);
      if (scale !== 1) { ctx.translate(ctr.cx, ctr.cy); ctx.scale(scale, scale); ctx.translate(-ctr.cx, -ctr.cy); }
      ctx.drawImage(c, 0, 0);
      ctx.restore();
    }
    return { draw };
  }

  // ---------- 合成器 ----------
  /** 一次合成里所有帧共用的东西（遮罩、水印、字幕图…） */
  function shared(B, images) {
    const job = B.job, W = job.size.w, H = job.size.h;
    const S = { W, H, regions: [], regionTracks: new Set(), pipBy: {}, texts: [] };
    S.watermark = watermark(job.watermark || [], W, H, images);
    if (job.style && job.vk) S.vk = vkRenderer(job.vk, W, H);
    else if (job.style) S.subImages = (job.subs || []).map(s => ({ start: s.start, end: s.end, img: textBlock(s.text.split('\n'), job.style) }));
    if (job.mode === 'full' && job.layout && job.layout.mode !== 'none') {
      const L = job.layout, k = W / 1080;
      layoutPaths(L, W, H).forEach((p, i) => {
        const cfg = i < L.regions.length ? L.regions[i] : { track: i === 0 ? -1 : -2, shape: 'rect', zoom: 1, offX: 0, offY: 0, stroke: 0, strokeColor: '#ffffff' };
        S.regions.push({ cfg, path: p.path, box: p.box, strokeW: cfg.stroke > 0.1 ? cfg.stroke * k * 2 : 0 });
        if (cfg.track >= 0) S.regionTracks.add(cfg.track);
      });
    }
    if (job.mode === 'pip') {
      S.pip = pipGeo(job.pip, W, H);
      for (const [key, raw] of Object.entries(job.pipRaw || {})) {
        const cfg = { ...job.pip };
        for (const [k2, v] of Object.entries(raw || {})) if (typeof v === typeof AQRModel.PIP0[k2]) cfg[k2] = v;
        S.pipBy[key] = { ...pipGeo(cfg, W, H), cfg };
      }
    }
    for (const T of B.texts) {
      const it = T.item;
      const st = { font: it.font, size: it.size, color: it.color, strokeColor: it.strokeColor, strokeWidth: it.strokeWidth, boxEnabled: it.box, boxColor: it.boxColor, boxOpacity: it.boxOpacity, boxRadius: it.size * 0.22, padX: it.size * 0.25, padY: it.size * 0.14, lineSpacing: it.size * 0.3, uppercase: false };
      const img = textBlock(String(it.text).split('\n').map(l => l || ' '), st);
      if (img) S.texts.push({ item: it, end: T.end, img });
    }
    S.tmp = canvas(W, H);
    return S;
  }

  function segAt(B, t) {
    const v = B.video;
    let lo = 0, hi = v.length - 1;
    if (t >= v[hi].t0) return v[hi];
    while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (v[mid].t0 <= t) lo = mid; else hi = mid - 1; }
    return v[lo];
  }

  /** 这一帧要哪些素材的哪一刻：[{file, t, kind}] */
  function needs(B, t) {
    const out = [];
    const s = segAt(B, t);
    if (s.kind === 'video') out.push({ file: s.file, t: s.src0 + Math.max(0, t - s.t0), kind: 'video' });
    else if (s.kind === 'image') out.push({ file: s.file, kind: 'image' });
    for (const b of B.bg) if (t >= b.t0 && t < b.t1 && b.dur > 0.1) out.push({ file: b.file, t: (t - b.t0) % b.dur, kind: 'video' });
    for (const l of B.layers) if (t >= l.item.start - 0.001 && t < l.end) out.push(l.kind === 'image' ? { file: l.file, kind: 'image' } : { file: l.file, t: Math.max(0, l.item.from + (t - l.item.start)), kind: 'video' });
    return out;
  }

  /** 画 t 时刻的一帧。frame(file, t) 返回能画的东西（视频 / 图片），拿不到返回 null */
  function drawFrame(ctx, B, S, t, frame) {
    const job = B.job, W = S.W, H = S.H, canvasR = { x: 0, y: 0, w: W, h: H };
    ctx.save();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1; ctx.filter = 'none'; ctx.globalCompositeOperation = 'source-over';
    ctx.fillStyle = '#000'; ctx.fillRect(0, 0, W, H);
    const s = segAt(B, t);
    let fg = null;
    if (s.kind === 'video') fg = frame(s.file, s.src0 + Math.max(0, t - s.t0));
    else if (s.kind === 'image') fg = frame(s.file, 0);
    else if (s.kind === 'gap') fg = null;
    const xv = M.xfIdentity(s.xf) ? { s: 1, x: 0, y: 0 } : M.xfAt(s.xf, t + s.srcOff);
    const xfOn = Math.abs(xv.s - 1) > 1e-4 || Math.abs(xv.x) > 1e-4 || Math.abs(xv.y) > 1e-4;
    const fgFilter = colorFilter(s.color);
    if (s.kind === 'gap') { /* 空隙：黑屏 */ }
    else if (fg && job.mode === 'pip') {
      for (const b of B.bg) {
        if (!(t >= b.t0 && t < b.t1 && b.dur > 0.1)) continue;
        const bi = frame(b.file, (t - b.t0) % b.dur);
        if (bi) { const f = s.bgFit && s.bgFit.length === 3 ? s.bgFit : [1, 0, 0]; fillInto(ctx, bi, canvasR, Math.max(1, f[0]), f[1], f[2], colorFilter(s.bgColor)); }
      }
      const alt = s.pipShape && S.pipBy[s.pipShape];
      const r = alt ? alt.rect : S.pip.rect, pc = alt ? alt.cfg : job.pip, mask = alt ? alt.mask : S.pip.mask;
      const tg = S.tmp.getContext('2d');
      tg.globalCompositeOperation = 'source-over'; tg.clearRect(0, 0, W, H);
      fillInto(tg, fg, r, pc.zoom * xv.s, xv.x, xv.y - pc.offsetY, fgFilter);
      tg.globalCompositeOperation = 'destination-in'; tg.drawImage(mask, 0, 0); tg.globalCompositeOperation = 'source-over';
      ctx.drawImage(S.tmp, 0, 0);
    } else if (fg && !S.regions.length) {
      if (xfOn) {
        ctx.save();
        ctx.translate(W / 2 + xv.x * W, H / 2 + xv.y * H); ctx.scale(xv.s, xv.s); ctx.translate(-W / 2, -H / 2);
        fillInto(ctx, fg, canvasR, 1, 0, 0, fgFilter);
        ctx.restore();
      } else fillInto(ctx, fg, canvasR, 1, 0, 0, fgFilter);
    }
    // 分区布局：每个区放一条轨道的画面
    if (S.regions.length) {
      const src = new Map();
      if (fg) src.set(-1, fg);
      for (const l of B.layers) {
        if (!S.regionTracks.has(l.item.track) || !(t >= l.item.start - 0.001 && t < l.end)) continue;
        const im = l.kind === 'image' ? frame(l.file, 0) : frame(l.file, Math.max(0, l.item.from + (t - l.item.start)));
        if (im) src.set(l.item.track, im);
      }
      for (const r of S.regions) {
        const im = src.get(r.cfg.track);
        if (im) {
          const main = r.cfg.track === -1;
          ctx.save(); ctx.clip(r.path);
          fillInto(ctx, im, r.box, r.cfg.zoom * (main ? xv.s : 1), r.cfg.offX + (main ? xv.x : 0), r.cfg.offY + (main ? xv.y : 0), main ? fgFilter : 'none');
          ctx.restore();
        }
        if (r.strokeW) { ctx.save(); ctx.clip(r.path); ctx.lineWidth = r.strokeW; ctx.lineJoin = 'round'; ctx.strokeStyle = hex(r.cfg.strokeColor); ctx.stroke(r.path); ctx.restore(); }
      }
    }
    // 叠加的视频 / 图片（轨道越高越在上面）
    for (const l of B.layers) {
      if (!(t >= l.item.start - 0.001 && t < l.end) || S.regionTracks.has(l.item.track)) continue;
      const im = l.kind === 'image' ? frame(l.file, 0) : frame(l.file, Math.max(0, l.item.from + (t - l.item.start)));
      if (im) place(ctx, im, l.item, W, H, true);
    }
    if (S.watermark) ctx.drawImage(S.watermark, 0, 0);
    for (const x of S.texts) if (t >= x.item.start - 0.001 && t < x.end) place(ctx, x.img, x.item, W, H, false);
    const subs = job.subs || [];
    if (S.vk) { const sg = subs.find(x => t >= x.start && t < x.end); if (sg) S.vk.draw(ctx, sg, t); }
    else if (job.style && S.subImages) {
      const si = S.subImages.find(x => t >= x.start && t < x.end);
      if (si && si.img) {
        const st = job.style, iw = si.img.width, ih = si.img.height;
        const x = (W - iw) / 2, y = H * st.posY - ih / 2;
        const p = st.animDur > 0 ? Math.min(1, Math.max(0, (t - si.start) / st.animDur)) : 1;
        if (st.anim === 'wipe' && p < 1) { const e = 1 - Math.pow(1 - p, 3); if (e > 0) ctx.drawImage(si.img, 0, 0, iw * e, ih, x, y, iw * e, ih); }
        else { ctx.save(); if (st.anim === 'fade' && p < 1) ctx.globalAlpha = p; ctx.drawImage(si.img, x, y); ctx.restore(); }
      }
    }
    ctx.restore();
  }

  /** 叠加层放到画面上：cover = 以「铺满画面」为 100%；否则按原大小 */
  function place(ctx, img, it, W, H, cover) {
    const [iw, ih] = dims(img); if (!iw || !ih) return;
    const base = cover ? Math.max(W / iw, H / ih) : 1;
    const s = base * Math.max(0.02, it.scale);
    const cx = W * it.x, cy = H * it.y;
    ctx.save(); ctx.globalAlpha = Math.max(0, Math.min(1, it.opacity));
    ctx.drawImage(img, cx - iw * s / 2, cy - ih * s / 2, iw * s, ih * s);
    ctx.restore();
  }

  window.AQRDraw = { shared, needs, drawFrame, segAt, colorFilter };
})();
