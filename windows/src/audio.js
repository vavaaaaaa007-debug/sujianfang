// 声音分析：自动标气口、音波、音量（对应 Mac 版 Make.swift 里的 HabitCut / AudioScan）
const fs = require('fs');
const { run, probe } = require('./media');

/** 读成 16k 单声道浮点 PCM */
async function pcm(file) {
  const r = await run(['-i', file, '-vn', '-ac', '1', '-ar', '16000', '-f', 'f32le', '-']);
  if (r.code !== 0 || !r.stdout.length) return null;
  const b = r.stdout;
  const ab = b.buffer.slice(b.byteOffset, b.byteOffset + (b.length & ~3));
  return new Float32Array(ab);
}

function windows(f, win) {
  const out = [];
  for (let i = 0; i + win <= f.length; i += win) {
    let acc = 0; for (let j = i; j < i + win; j++) acc += f[j] * f[j];
    out.push(Math.sqrt(acc / win));
  }
  return out;
}
const maxOf = a => { let m = -Infinity; for (const v of a) if (v > m) m = v; return m; };
const toDB = v => 20 * Math.log10(Math.max(v, 1e-6));

// 按用户自己的剪辑习惯自动剪（从 2026-11-29 那批 200 条手剪的视频里统计出来的）
const H = { startDB: 22, endDB: 24, lead: 0.14, tail: 0.11, pause: 0.40, blip: 2, keepAfter: 0.08, keepBefore: 0.12, reach: 0.20, headReach: 0.15, step: 0.01,
  // 气音（s、sh、f）：声音小但几乎全是高频，紧跟着说话的一串气音也算这个字
  sibRatio: 1.0, sibDB: 34, sibFloor: 10, sibPad: 0.04,
  // 吸气：0.3 秒以上的短停顿里有一口明显的吸气声（连续 0.1 秒以上），也算气口切开
  shortPause: 0.30, inhaleRatio: 0.7, inhaleDB: 50, inhaleLen: 0.10 };

function habitRanges(f, dur) {
  const db = windows(f, 160).map(toDB);   // 10ms
  if (!db.length) return null;
  const pk = maxOf(db), n = db.length;
  const onS = db.map(v => v > pk - H.startDB), onE = db.map(v => v > pk - H.endDB);
  const hf = new Float32Array(n);
  for (let w = 0; w < n; w++) { let a2 = 0, d2 = 0; for (let j = w * 160; j < w * 160 + 160; j++) { const v = f[j], d = v - (j ? f[j - 1] : 0); a2 += v * v; d2 += d * d; } hf[w] = d2 / Math.max(a2, 1e-12); }
  const floor = db.slice().sort((x, y) => x - y)[Math.floor(n / 10)];
  const sib = db.map((v, w) => hf[w] >= H.sibRatio && v > pk - H.sibDB && v > floor + H.sibFloor);
  const inh = db.map((v, w) => hf[w] >= H.inhaleRatio && v > pk - H.inhaleDB && !onS[w]);
  const hasInhale = (i, z) => { let run = 0; for (let q = i; q < z; q++) { run = inh[q] ? run + 1 : 0; if (run * H.step >= H.inhaleLen - 1e-9) return true; } return false; };
  const reachN = Math.round(H.reach / H.step);
  const sibAfter = i => { let k = -1; for (let q = i; q < Math.min(n, i + reachN); q++) if (sib[q]) { k = q; break; } if (k < 0) return null; while (k < n && sib[k]) k++; return k; };
  const sibBefore = i => { let k = -1; for (let q = i - 1; q >= Math.max(0, i - reachN); q--) if (sib[q]) { k = q; break; } if (k < 0) return null; while (k > 0 && sib[k - 1]) k--; return k; };
  const firstRun = on => {
    if (on.length < 10) return null;
    let c = 0; for (let k = 0; k < 10; k++) if (on[k]) c++;
    for (let i = 0; i <= on.length - 10; i++) {
      if (i > 0) c += (on[i + 9] ? 1 : 0) - (on[i - 1] ? 1 : 0);
      if (c >= 6) { let k = i; while (k < on.length - 1 && !on[k]) k++; return k; }
    }
    return null;
  };
  let a = firstRun(onS); const rb = firstRun(onE.slice().reverse());
  if (a == null || rb == null) return null;
  let e = n - rb;
  // 尾音 / 起音：说完后 0.2 秒内还有一小段声音（词尾辅音），算这个字的一部分；开头同理
  const reach = Math.round(H.reach / H.step);
  for (;;) { let j = -1; for (let k = e; k < Math.min(n, e + reach); k++) if (onE[k]) j = k; if (j < 0) break; e = j + 1; }
  // 开头往前接最多 0.15 秒（开口前一长段低沉气声里偶尔冒高的帧不能一跳一跳接到最前面）
  const a0 = a, headCap = Math.round(H.headReach / H.step);
  for (;;) { let j = -1; for (let k = Math.max(0, a - reach, a0 - headCap); k < a; k++) if (onS[k]) { j = k; break; } if (j < 0) break; a = j; }
  if (e <= a) return null;
  // 气音只会让保留的范围变长，不会变短
  let s0 = Math.max(0, a * H.step - H.lead), e0 = Math.min(dur, e * H.step + H.tail);
  { const k = sibBefore(a); if (k != null) s0 = Math.max(0, Math.min(s0, k * H.step - H.sibPad)); }
  { const k = sibAfter(e); if (k != null) e0 = Math.min(dur, Math.max(e0, k * H.step + H.sibPad)); }
  // 停顿满 0.4 秒就切；停顿里冒高的 1～2 帧（底噪、气声）不算说话，不把停顿拆开
  const on = onS.slice();
  for (let i = a; i < e;) {
    if (!on[i]) { i++; continue; }
    let z = i; while (z < e && on[z]) z++;
    if (z - i <= H.blip && i > a && z < e) for (let q = i; q < z; q++) on[q] = false;
    i = z;
  }
  const out = [];
  let cur = s0, i = a;
  while (i < e) {
    if (on[i]) { i++; continue; }
    let z = i; while (z < e && !on[z]) z++;
    const gap = (z - i) * H.step;
    if (gap >= H.pause || (gap >= H.shortPause && hasInhale(i, z))) {
      let x0 = i * H.step + H.keepAfter, x1 = z * H.step - H.keepBefore;
      const k1 = sibAfter(i), k0 = sibBefore(z);
      if (k1 != null) x0 = Math.max(x0, k1 * H.step + H.sibPad);
      if (k0 != null) x1 = Math.min(x1, k0 * H.step - H.sibPad);
      if (x1 - x0 < 0.05) { x0 = i * H.step + H.keepAfter; x1 = z * H.step - H.keepBefore; }
      out.push([cur, x0]); cur = x1;
    }
    i = z;
  }
  out.push([cur, e0]);
  const r = out.filter(x => x[1] - x[0] >= 0.08).map(x => [Math.round(x[0] * 1000) / 1000, Math.round(x[1] * 1000) / 1000]);
  return r.length ? r : null;
}

const cache = new Map();

/** 有声范围、中间气口、音波（每 40ms 一个点 0…1）、音量 */
async function scan(file) {
  let st; try { st = fs.statSync(file); } catch { return { start: 0, end: 0, rms: 0, duration: 0, peaks: [], gaps: [] }; }
  const key = file + '|' + st.mtimeMs;
  if (cache.has(key)) return cache.get(key);
  const info = await probe(file);
  const dur = info ? info.dur : 0;
  let result = { start: 0, end: dur, rms: 0, duration: dur, peaks: [], gaps: [] };
  const f = info && info.audio ? await pcm(file) : null;
  if (f && f.length) {
    const levels = windows(f, 320);   // 20ms
    const db = levels.map(toDB);
    const pk = [];
    for (let i = 0; i < db.length; i += 2) { const m = Math.max(db[i], i + 1 < db.length ? db[i + 1] : -60); pk.push(Math.max(0, Math.min(1, (m + 54) / 54))); }
    result.peaks = pk;
    const peak = maxOf(db);
    const thr = Math.max(peak - 32, -48);
    const first = db.findIndex(v => v > thr);
    let last = -1; for (let i = db.length - 1; i >= 0; i--) if (db[i] > thr) { last = i; break; }
    if (first >= 0) {
      const pad = 0.15;
      const s = Math.max(0, first * 0.02 - pad), e = Math.min(dur, (last + 1) * 0.02 + pad);
      const gaps = [];
      let q = first;
      while (q <= last) {
        if (db[q] > thr) { q++; continue; }
        let z = q; while (z <= last && db[z] <= thr) z++;
        const a = q * 0.02, b = z * 0.02;
        if (b - a >= 0.60) gaps.push([a + pad, b - pad]);
        q = z;
      }
      let tot = 0, tn = 0;
      for (let i = first; i <= last; i++) if (db[i] > thr) { tot += levels[i] * levels[i]; tn++; }
      const rms = tn ? Math.sqrt(tot / tn) : 0;
      result = e - s > 0.5 ? { start: s, end: e, rms, duration: dur, peaks: pk, gaps } : { start: 0, end: dur, rms, duration: dur, peaks: pk, gaps: [] };
    }
    // 气口按用户自己的剪辑习惯来标（开头、结尾、中间长停顿的位置）
    const r = habitRanges(f, dur);
    if (r && r[r.length - 1][1] - r[0][0] > 0.5) {
      const gaps = []; for (let i = 1; i < r.length; i++) gaps.push([r[i - 1][1], r[i][0]]);
      result = { start: r[0][0], end: r[r.length - 1][1], rms: result.rms, duration: dur, peaks: result.peaks, gaps };
    }
  }
  cache.set(key, result);
  return result;
}

async function habitCut(file) {
  const info = await probe(file);
  if (!info || !info.audio) return null;
  const f = await pcm(file);
  return f ? habitRanges(f, info.dur) : null;
}

module.exports = { scan, habitCut, clear: () => cache.clear() };
