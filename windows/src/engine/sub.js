// 字幕分屏、分行（对应 Mac 版 VKSub.swift 的 VKStyle / VKSub 和 Make.swift 的 Overlay.layout、Gladia.segments）
(function () {
  const mc = document.createElement('canvas').getContext('2d');
  function measure(text, font, kern = 0) {
    mc.font = font; mc.letterSpacing = (kern || 0) + 'px';
    return mc.measureText(text).width;
  }
  function metrics(font) {
    mc.font = font; mc.letterSpacing = '0px';
    const m = mc.measureText('Hg');
    return { asc: m.fontBoundingBoxAscent, desc: m.fontBoundingBoxDescent };
  }

  /** 把颜色 #rgb / #rrggbb 换成 rgba() */
  function hex(s, a = 1) {
    let h = String(s || '').trim().replace(/^#/, '');
    if (h.length === 3) h = h.split('').map(c => c + c).join('');
    let v = parseInt(h.slice(0, 6), 16); if (!Number.isFinite(v)) v = 0xffffff;
    return `rgba(${(v >> 16) & 255},${(v >> 8) & 255},${v & 255},${Math.max(0, Math.min(1, a))})`;
  }

  // ---------- VideoKit 风格 ----------
  function vkStyle(d) {
    const st = {
      d,
      n(k, def) { const v = d[k]; if (typeof v === 'number' && Number.isFinite(v)) return v; if (typeof v === 'boolean') return v ? 1 : 0; if (typeof v === 'string' && v.trim() !== '' && Number.isFinite(+v)) return +v; return def; },
      b(k, def) { const v = d[k]; if (typeof v === 'boolean') return v; if (typeof v === 'number') return v !== 0; return def; },
      s(k, def) { const v = d[k]; return typeof v === 'string' && v ? v : def; },
      /** VideoKit 的不透明度有 0~1 和 0~255 两种写法 */
      alpha(k, def) { const v = st.n(k, def); return v <= 1 ? Math.max(0, v) : Math.min(1, v / 255); },
      colors(k) { return st.s(k, '').split(',').map(x => x.trim()).filter(Boolean); },
      get upper() { return st.b('uppercase', false) || st.s('text_transform', 'none') === 'uppercase'; },
      tx(w) {
        if (st.upper) return w.toUpperCase();
        switch (st.s('text_transform', 'none')) {
          case 'lowercase': return AQRText.properFix(w.toLowerCase());
          case 'capitalize': return w.slice(0, 1).toUpperCase() + w.slice(1);
          default: return AQRText.properFix(w);
        }
      },
    };
    return st;
  }
  function vkFont(st, scale = 1) {
    const size = st.n('fontsize', 74) * scale;
    const w = st.n('font_weight', st.b('bold', true) ? 700 : 400);
    return `${st.b('italic', false) ? 'italic ' : ''}${Math.round(w)} ${size}px ${AQRFonts.vkFamily(st.s('font_family', 'Arimo'))}`;
  }
  const W0 = 1080;

  /** 一屏里的词怎么分行 */
  function vkLayout(words, st, font) {
    if (!words.length) return [];
    const maxW = W0 * st.n('wrap_width_percent', 90) / 100;
    const kern = st.n('letter_spacing', 0);
    const sp = measure(' ', font, kern) + st.n('word_spacing', 0);
    const perLine = Math.trunc(st.n('max_words_per_line', 0));
    if (st.b('balanced_two_line_wrap', false) && st.n('wrap_lines', 2) >= 2 && words.length >= 2 && words.length <= 5) {
      const h = Math.floor((words.length + 1) / 2);
      return [[...Array(h).keys()], [...Array(words.length - h).keys()].map(i => i + h)];
    }
    const lines = []; let cur = [], cw = 0;
    words.forEach((w, i) => {
      const ww = measure(st.tx(w), font, kern);
      if (cur.length && (cw + sp + ww > maxW || (perLine > 0 && cur.length >= perLine))) { lines.push(cur); cur = []; cw = 0; }
      cw += (cur.length ? sp : 0) + ww;
      cur.push(i);
    });
    if (cur.length) lines.push(cur);
    return lines;
  }
  function vkMake(ws, start, end, st, font) {
    const lines = vkLayout(ws.map(w => w.word), st, font);
    return { start, end, text: lines.map(l => l.map(i => ws[i].word).join(' ')).join('\n'), words: ws };
  }
  /** 按样式把识别出的词分成一屏一屏 */
  function vkSegments(words, st, total) {
    const font = vkFont(st);
    const maxLines = Math.max(1, Math.trunc(st.n('wrap_lines', 2)));
    const perSeg = Math.trunc(st.n('max_words_per_segment', 0));
    const out = []; let cur = [];
    const flush = () => { if (cur.length) { out.push(vkMake(cur, cur[0].start, cur[cur.length - 1].end, st, font)); cur = []; } };
    for (const w of words) {
      const last = cur[cur.length - 1];
      if (last) {
        const gap = w.start - last.end;
        const sentenceEnd = /[.!?…]$/.test(last.word);
        const lines = vkLayout(cur.concat([w]).map(x => x.word), st, font);
        if (gap > 0.6 || sentenceEnd || lines.length > maxLines || (perSeg > 0 && cur.length >= perSeg)) flush();
      }
      cur.push(w);
    }
    flush();
    out.forEach((s, i) => {
      const next = i + 1 < out.length ? out[i + 1].start : total;
      s.end = next - s.end < 0.8 ? next : Math.min(total, s.end + 0.35);
      if (i === 0) s.start = Math.max(0, s.start - 0.05);
    });
    return out;
  }
  /** 手动改过文字：词的时间按字数平均分到这一屏里 */
  function vkRetext(seg, text, st) {
    const parts = text.replace(/\n/g, ' \n ').split(' ').filter(Boolean);
    const words = parts.filter(p => p !== '\n');
    if (!words.length) return seg;
    const total = words.reduce((s, w) => s + Math.max(1, [...w].length), 0);
    let t = seg.start; const ws = [];
    const lastEnd = seg.words && seg.words.length ? seg.words[seg.words.length - 1].end : seg.end;
    const dur = Math.max(0.2, lastEnd - seg.start);
    for (const w of words) { const d = dur * Math.max(1, [...w].length) / total; ws.push({ word: w, start: t, end: t + d }); t += d; }
    let n = { ...seg, words: ws };
    if (text.includes('\n')) n.text = text.split('\n').map(l => l.split(' ').filter(Boolean).join(' ')).join('\n');
    else n = { ...vkMake(ws, seg.start, seg.end, st, vkFont(st)), key: seg.key, part: seg.part };
    return n;
  }

  // ---------- 旧样式（整块底框） ----------
  /** 按字幕宽度把一句话折成最多 maxLines 行；放不下就拆成几屏 */
  function oldLayout(text, style, width) {
    const font = AQRFonts.psFont(style.font, style.size);
    const words = (style.uppercase ? text.toUpperCase() : text).split(' ').filter(Boolean);
    const lines = []; let cur = '';
    for (const w of words) {
      const t = cur ? cur + ' ' + w : w;
      if (cur && measure(t, font) + style.padX * 2 > width) { lines.push(cur); cur = w; } else cur = t;
    }
    if (cur) lines.push(cur);
    const pages = [], n = Math.max(1, style.maxLines | 0);
    for (let i = 0; i < lines.length; i += n) pages.push(lines.slice(i, i + n));
    return pages;
  }
  function oldSegments(words, style, canvasWidth, total) {
    const width = canvasWidth * style.wrapPercent;
    const out = []; let cur = [];
    const flush = () => {
      if (!cur.length) return;
      const text = cur.map(w => w.word).join(' ');
      const lines = oldLayout(text, style, width)[0] || [text];
      out.push({ start: cur[0].start, end: cur[cur.length - 1].end, text: lines.join('\n'), words: [] });
      cur = [];
    };
    for (const w of words) {
      const last = cur[cur.length - 1];
      if (last) {
        const gap = w.start - last.end, sentenceEnd = /[.!?…]$/.test(last.word);
        const pages = oldLayout(cur.concat([w]).map(x => x.word).join(' '), style, width);
        if (gap > 0.6 || sentenceEnd || pages.length > 1) flush();
      }
      cur.push(w);
    }
    flush();
    out.forEach((s, i) => {
      const next = i + 1 < out.length ? out[i + 1].start : total;
      s.end = next - s.end < 0.8 ? next : Math.min(total, s.end + 0.35);
      if (i === 0) s.start = Math.max(0, s.start - 0.05);
    });
    return out;
  }

  function ease(name, t) {
    t = Math.min(1, Math.max(0, t));
    switch (name) {
      case 'linear': return t;
      case 'ease_in': return t * t * t;
      case 'ease_in_out': return t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
      case 'ease_out_back': case 'back': { const c1 = 1.70158, c3 = c1 + 1; return 1 + c3 * Math.pow(t - 1, 3) + c1 * Math.pow(t - 1, 2); }
      default: return 1 - Math.pow(1 - t, 3);
    }
  }

  /** 字幕要用的字体先加载好（不然量出来的宽度不对） */
  async function loadFonts(job) {
    const fs = [];
    if (job.vk) fs.push(vkFont(vkStyle(job.vk)));
    if (job.style) fs.push(AQRFonts.psFont(job.style.font, job.style.size));
    for (const l of job.layers || []) if (l.type === 't') fs.push(AQRFonts.psFont(l.font, l.size));
    fs.push(AQRFonts.psFont('Helvetica-Bold', 26));
    await Promise.all(fs.map(f => document.fonts.load(f).catch(() => {})));
  }

  window.AQRSub = { measure, metrics, hex, vkStyle, vkFont, vkLayout, vkSegments, vkRetext, oldLayout, oldSegments, ease, loadFonts };
})();
