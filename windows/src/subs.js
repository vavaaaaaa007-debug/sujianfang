// 字幕：Gladia 识别 + 文案配对（对应 Mac 版 Subs.swift）
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const ctx = require('./main');

// ---------- 识别结果缓存 ----------
function cacheDir() {
  const d = path.join(ctx.dataDir(), '字幕识别缓存');
  fs.mkdirSync(d, { recursive: true });
  return d;
}

/** seq：[{clip, file, a, b}]，按时间线顺序；merged = 同一条视频首尾相接的几段算一段 */
function cacheKey(seq, merged = true) {
  const s2 = [];
  for (const x of seq) {
    const l = s2[s2.length - 1];
    if (merged && l && l.clip === x.clip && Math.abs(l.b - x.a) < 0.011) l.b = x.b; else s2.push({ ...x });
  }
  const s = s2.map(x => `${x.file}|${x.a.toFixed(2)}-${x.b.toFixed(2)}`).join('\n');
  return crypto.createHash('sha256').update(s, 'utf8').digest('hex').slice(0, 24);
}
function cached(seq) {
  for (const k of [cacheKey(seq), cacheKey(seq, false)]) {
    try { const w = JSON.parse(fs.readFileSync(path.join(cacheDir(), k + '.json'), 'utf8')); if (Array.isArray(w)) return w; } catch {}
  }
  return null;
}
function store(seq, words) { fs.writeFileSync(path.join(cacheDir(), cacheKey(seq) + '.json'), JSON.stringify(words)); }

// ---------- Gladia ----------
const BASE = new URL('https://api.gladia.io');
class KeyError extends Error {}

async function request(p, { method = 'GET', key, json, body, contentType }) {
  const url = new URL(p, BASE);
  // 密钥只发给 Gladia 自己的地址（路径里带的编号来自服务器返回，防止被拼成别的网站）
  if (url.protocol !== 'https:' || url.host !== BASE.host) throw new Error('Gladia 地址不对');
  const ac = new AbortController(); const t = setTimeout(() => ac.abort(), 300000);
  let res, text;
  try {
    res = await fetch(url, {
      method, signal: ac.signal, redirect: 'error',
      headers: { 'x-gladia-key': key, ...(json ? { 'Content-Type': 'application/json' } : contentType ? { 'Content-Type': contentType } : {}) },
      body: json ? JSON.stringify(json) : body,
    });
    text = await res.text();
  } finally { clearTimeout(t); }
  let obj = {}; try { obj = JSON.parse(text); } catch {}
  if (!obj || typeof obj !== 'object') obj = {};
  const c = res.status;
  if (c === 401 || c === 403) throw new KeyError('Gladia 密钥不对或已失效');
  if (c === 402 || c === 429) throw new KeyError(`Gladia 额度不够或请求太频繁（${c}）`);
  if (c >= 400) throw new Error(`Gladia 返回错误 ${c}：${typeof obj.message === 'string' ? obj.message : text.slice(0, 200)}`);
  return obj;
}

const sleep = ms => new Promise(r => setTimeout(r, ms));
const num = v => { const n = typeof v === 'number' ? v : parseFloat(v); return Number.isFinite(n) ? n : 0; };

/** 上传音频 → 发起识别 → 等结果 */
async function transcribe(audioFile, key, language = 'pt') {
  const fd = new FormData();
  fd.append('audio', new Blob([fs.readFileSync(audioFile)], { type: 'audio/mp4' }), 'audio.m4a');
  const up = await request('/v2/upload', { method: 'POST', key, body: fd });
  if (typeof up.audio_url !== 'string') throw new Error('Gladia 上传后没有返回音频地址');
  const job = await request('/v2/pre-recorded', { method: 'POST', key, json: { audio_url: up.audio_url, language_config: { languages: [language], code_switching: false } } });
  if (typeof job.id !== 'string') throw new Error('Gladia 没有返回任务编号');
  for (let i = 0; i < 200; i++) {
    await sleep(2000);
    const r = await request('/v2/pre-recorded/' + encodeURIComponent(job.id), { key });
    if (r.status === 'error') throw new Error(`Gladia 识别失败（${r.error_code ?? ''}）`);
    if (r.status === 'done') {
      const words = [];
      for (const u of r.result?.transcription?.utterances || []) {
        for (const w of u.words || []) {
          const t = String(w.word || '').trim();
          if (t) words.push({ word: t, start: num(w.start), end: num(w.end) });
        }
      }
      return words.sort((a, b) => a.start - b.start);
    }
  }
  throw new Error('Gladia 识别超时');
}

const { stripCJK, tokens, pick, align, alignStats, properFix, noPunct } = require('./engine/text');

module.exports = { cacheKey, cached, store, transcribe, KeyError, stripCJK, tokens, pick, align, alignStats, properFix, noPunct, cacheDir };
