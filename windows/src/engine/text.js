// 文案配对、标点、大小写（主程序和合成窗口共用；对应 Mac 版 Subs.swift 的 ScriptAlign 和 VKSub.swift 的 Proper）
(function (root) {
  // ---------- 文案配对 ----------
  const CJK_CH = '\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}\\p{Script=Hangul}';
  const cjkRun = new RegExp(`[（(【\\[「『《]?[${CJK_CH}](?:[${CJK_CH}\\u3000-\\u303F\\uFF00-\\uFFEF·…—0-9 \\t]*[${CJK_CH}\\u3000-\\u303F\\uFF00-\\uFFEF])?[）)】\\]」』》]?`, 'gu');
  const isCJKcp = c => (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF) || (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF);
  const hasCJK = s => { for (const ch of s) if (isCJKcp(ch.codePointAt(0))) return true; return false; };
  const isLN = ch => /[\p{L}\p{N}]/u.test(ch);
  const hasCore = s => /[\p{L}\p{N}]/u.test(s);

  /** 贴进来的文案去掉中文（翻译、备注、标题这类），只用外文配对、做字幕 */
  function stripCJK(text) {
    if (text === '__NONE__' || !hasCJK(text)) return text;
    const out = text.replace(cjkRun, ' ');
    return out.split('\n').map(line => {
      const t = line.split(' ').filter(Boolean).join(' ').replace(/ ([,.!?;:])/g, '$1');
      return hasCore(t) ? t.trim() : '';
    }).filter(Boolean).join('\n');
  }

  /** 拆成词：有空格的语言按空格拆；中文、日文这类按字拆（标点跟着前一个字） */
  function tokens(text) {
    const out = [];
    for (const raw of text.split(/\s+/)) {
      if (!raw) continue;
      if (hasCJK(raw)) {
        let cur = '';
        for (const ch of raw) {
          const cjk = isCJKcp(ch.codePointAt(0));
          if (cjk) { if (cur && hasCore(cur)) { out.push(cur); cur = ''; } cur += ch; out.push(cur); cur = ''; }
          else if (isLN(ch)) cur += ch;
          else if (!cur && out.length) out[out.length - 1] += ch; else cur += ch;
        }
        if (cur) { if (hasCore(cur) || !out.length) out.push(cur); else out[out.length - 1] += cur; }
      } else if (hasCore(raw) || !out.length) out.push(raw);
      else out[out.length - 1] += ' ' + raw;   // 单独的标点 / 破折号并到前一个词
    }
    return out;
  }

  const norm = s => [...s.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase()].filter(isLN);
  const NUM_WORDS = {
    zero: '0', um: '1', uma: '1', dois: '2', duas: '2', tres: '3', quatro: '4', cinco: '5', seis: '6', sete: '7', oito: '8', nove: '9',
    dez: '10', onze: '11', doze: '12', treze: '13', catorze: '14', quatorze: '14', quinze: '15', dezesseis: '16', dezasseis: '16',
    dezessete: '17', dezassete: '17', dezoito: '18', dezenove: '19', dezanove: '19', vinte: '20', trinta: '30', quarenta: '40',
    cinquenta: '50', sessenta: '60', setenta: '70', oitenta: '80', noventa: '90', cem: '100', cento: '100',
    one: '1', two: '2', three: '3', four: '4', five: '5', six: '6', seven: '7', eight: '8', nine: '9', ten: '10',
    eleven: '11', twelve: '12', thirteen: '13', fourteen: '14', fifteen: '15', sixteen: '16', seventeen: '17', eighteen: '18',
    nineteen: '19', twenty: '20', thirty: '30', forty: '40', fifty: '50', sixty: '60', seventy: '70', eighty: '80', ninety: '90',
  };
  const normWord = s => { const n = norm(s).join(''); return [...(Object.prototype.hasOwnProperty.call(NUM_WORDS, n) ? NUM_WORDS[n] : n)]; };

  function sim(a, b) {
    if (!a.length || !b.length) return 0;
    if (a.join('') === b.join('')) return 1;
    let prev = Array.from({ length: b.length + 1 }, (_, i) => i), cur = new Array(b.length + 1).fill(0);
    for (let i = 1; i <= a.length; i++) {
      cur[0] = i;
      for (let j = 1; j <= b.length; j++) cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
      [prev, cur] = [cur, prev];
    }
    return 1 - prev[b.length] / Math.max(a.length, b.length);
  }

  function grams(words) {
    const t = words.map(w => normWord(w).join('')).join(' ');
    const c = [...t]; const g = new Map();
    if (c.length < 3) { if (t) g.set(t, 1); return g; }
    for (let i = 0; i <= c.length - 3; i++) { const k = c[i] + c[i + 1] + c[i + 2]; g.set(k, (g.get(k) || 0) + 1); }
    return g;
  }
  function textSim(a, b) {
    let inter = 0, ta = 0, tb = 0;
    for (const [k, v] of a) { ta += v; const w = b.get(k); if (w) inter += Math.min(v, w); }
    for (const v of b.values()) tb += v;
    return ta + tb === 0 ? 0 : 2 * inter / (ta + tb);
  }

  const pickCache = new Map();
  /** 自动配对：识别出的字跟每段文案比，挑最像的；太不像、或前两名差不多分不出来就不配 */
  function pick(words, scripts) {
    const key = words.map(w => w.word).join(' ') + '\u0001' + scripts.join('\u0002');
    if (pickCache.has(key)) return pickCache.get(key);
    const g = grams(words.map(w => w.word));
    const seen = new Set(), scored = [];
    scripts.forEach((s, i) => {
      const n = tokens(s).map(t => normWord(t).join('')).join(' ');
      if (!n || seen.has(n)) return;
      seen.add(n);
      scored.push([i, textSim(g, grams(tokens(s)))]);
    });
    scored.sort((a, b) => b[1] - a[1]);
    let r = null;
    const b = scored[0];
    if (b && b[1] >= 0.35 && (scored.length < 2 || b[1] - scored[1][1] >= 0.08 || b[1] >= 0.8)) r = [b[0], b[1]];
    pickCache.set(key, r);
    return r;
  }

  function align(script, words) {
    const T = tokens(script);
    if (!T.length || !words.length) return words;
    const A = T.map(normWord), B = words.map(w => normWord(w.word));
    const n = A.length, m = B.length;
    const S = Array.from({ length: n + 1 }, () => new Int32Array(m + 1));
    const P = Array.from({ length: n + 1 }, () => new Uint8Array(m + 1));   // 1 = 对上, 2 = 文案多出来, 3 = 识别多出来
    for (let i = 1; i <= n; i++) { S[i][0] = -i; P[i][0] = 2; }
    for (let j = 1; j <= m; j++) { S[0][j] = -j; P[0][j] = 3; }
    for (let i = 1; i <= n; i++) for (let j = 1; j <= m; j++) {
      const s = sim(A[i - 1], B[j - 1]);
      const d = S[i - 1][j - 1] + (s >= 0.999 ? 3 : s >= 0.6 ? 1 : -2), u = S[i - 1][j] - 1, l = S[i][j - 1] - 1;
      if (d >= u && d >= l) { S[i][j] = d; P[i][j] = 1; } else if (u >= l) { S[i][j] = u; P[i][j] = 2; } else { S[i][j] = l; P[i][j] = 3; }
    }
    const at = new Array(n).fill(null);
    let i = n, j = m;
    while (i > 0 || j > 0) {
      const p = i > 0 && j > 0 ? P[i][j] : (i > 0 ? 2 : 3);
      if (p === 1) { at[i - 1] = j - 1; i--; j--; } else if (p === 2) i--; else j--;
    }
    let lastRec = -1;
    const out = T.map((t, k) => {
      const w = at[k];
      if (w != null) {
        const st = (k > 0 && at[k - 1] != null && lastRec + 1 < w) ? words[lastRec + 1].start : words[w].start;
        lastRec = w;
        return { word: t, start: st, end: words[w].end };
      }
      return { word: t, start: -1, end: -1 };
    });
    const first = words[0].start, last = words[words.length - 1].end;
    let k = 0;
    while (k < n) {
      if (out[k].start >= 0) { k++; continue; }
      let e = k; while (e < n && out[e].start < 0) e++;
      const a = k > 0 ? out[k - 1].end : first, b = e < n ? out[e].start : last;
      const lens = []; for (let q = k; q < e; q++) lens.push(Math.max(1, A[q].length));
      const tot = lens.reduce((x, y) => x + y, 0);
      const span = Math.max(0.04 * (e - k), b - a);
      let t = a;
      for (let q = k; q < e; q++) { const d = span * lens[q - k] / tot; out[q].start = t; out[q].end = t + d; t += d; }
      k = e;
    }
    for (let q = 1; q < out.length; q++) if (out[q].start < out[q - 1].start) { out[q].start = out[q - 1].start; out[q].end = Math.max(out[q].end, out[q].start + 0.02); }
    return out;
  }

  /** 对齐，并数一下文案里有多少词和念的对上了 */
  function alignStats(script, words) {
    const T = tokens(script);
    let out;
    if (T.length >= 3 && T.length < words.length * 0.7) {
      // 文案比念的内容短很多：先找出念这段文案的那一截，文案只对到那一截上
      const n = Math.min(words.length, Math.floor(T.length * 1.15) + 5);
      const gT = grams(T);
      const gw = (a, b) => grams(words.slice(a, b).map(w => w.word));
      let best = { i: 0, sim: -1 };
      const step = Math.max(1, Math.floor(n / 12));
      for (let i = 0; i + n <= words.length; i += step) { const sc = textSim(gw(i, i + n), gT); if (sc > best.sim) best = { i, sim: sc }; }
      if (best.sim < 0.35) return { words, matched: 0, total: T.length };
      let b2 = best;
      for (let j = Math.max(0, best.i - step); j <= Math.min(words.length - n, best.i + step); j++) { const sc = textSim(gw(j, j + n), gT); if (sc > b2.sim) b2 = { i: j, sim: sc }; }
      const lo = Math.max(0, b2.i - 3), hi = Math.min(words.length, b2.i + n + 3);
      const mid = align(script, words.slice(lo, hi));
      const a = mid.length ? mid[0].start : words[lo].start, z = mid.length ? mid[mid.length - 1].end : words[hi - 1].end;
      out = [...words.filter(w => w.end <= a + 0.01), ...mid, ...words.filter(w => w.start >= z - 0.01)];
    } else out = align(script, words);
    const Bs = new Set(words.map(w => normWord(w.word).join('')));
    const matched = T.filter(t => Bs.has(normWord(t).join(''))).length;
    return { words: out, matched, total: T.length };
  }

  // 一定要首字母大写的词（Amém、Deus、Senhor、Jesus）：小写的改成大写开头，前后的标点不动（对应 VKSub.swift 的 Proper）
  const PROPER = new Set(['amem', 'deus', 'senhor', 'jesus']);
  function properFix(w) {
    const cs = [...w];
    const a = cs.findIndex(c => /\p{L}/u.test(c));
    if (a < 0) return w;
    let z = cs.length - 1; while (!/\p{L}/u.test(cs[z])) z--;
    const core = cs.slice(a, z + 1);
    const key = core.join('').normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase();
    if (!PROPER.has(key)) return w;
    const pre = cs.slice(0, a).join(''), post = cs.slice(z + 1).join('');
    const isUp = c => c !== c.toLowerCase() && c === c.toUpperCase();
    const isLo = c => c !== c.toUpperCase() && c === c.toLowerCase();
    // 没带重音的也写成 Amém（全大写的不动）
    if (key === 'amem' && !core.some(c => isUp(c) && c !== core[0])) return pre + 'Amém' + post;
    if (!isLo(core[0])) return w;
    return pre + core[0].toUpperCase() + core.slice(1).join('') + post;
  }

  /** 去掉所有标点；单词中间的连字符、撇号保留（dê-lhe、d'água），10%、& 这类留着 */
  function noPunct(w) {
    const cs = [...w]; let out = '';
    cs.forEach((c, i) => {
      if (!/\p{P}/u.test(c) || '%&@#'.includes(c)) { out += c; return; }
      if ("-'’".includes(c) && i > 0 && i < cs.length - 1 && /\p{L}/u.test(cs[i - 1]) && /\p{L}/u.test(cs[i + 1])) out += c;
    });
    return out;
  }


  const api = { stripCJK, tokens, pick, align, alignStats, properFix, noPunct };
  if (typeof module !== 'undefined' && module.exports) module.exports = api; else root.AQRText = api;
})(typeof window !== 'undefined' ? window : globalThis);
