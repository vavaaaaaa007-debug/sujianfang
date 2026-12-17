// 把本机文件交给网页：支持按段读取（Range），视频才能随意跳到任意位置
// （Electron 的 net.fetch 读本机文件时不认 Range，只会整个发过去，视频就没法跳）
const fs = require('fs');
const path = require('path');
const { Readable } = require('stream');

const TYPES = {
  '.mp4': 'video/mp4', '.m4v': 'video/mp4', '.mov': 'video/quicktime', '.webm': 'video/webm', '.mkv': 'video/x-matroska',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif', '.webp': 'image/webp', '.bmp': 'image/bmp',
  '.mp3': 'audio/mpeg', '.wav': 'audio/wav', '.m4a': 'audio/mp4', '.aac': 'audio/aac', '.flac': 'audio/flac', '.ogg': 'audio/ogg',
};

function serveFile(file, range) {
  let size;
  try { const st = fs.statSync(file); if (!st.isFile()) throw 0; size = st.size; } catch { return new Response('not found', { status: 404 }); }
  const headers = { 'Content-Type': TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream', 'Accept-Ranges': 'bytes', 'Access-Control-Allow-Origin': '*' };
  const body = (a, b) => Readable.toWeb(fs.createReadStream(file, { start: a, end: b }));
  const m = /^bytes=(\d*)-(\d*)$/.exec(String(range || '').trim());
  if (!m || (m[1] === '' && m[2] === '')) {
    if (size === 0) return new Response('', { status: 200, headers: { ...headers, 'Content-Length': '0' } });
    return new Response(body(0, size - 1), { status: 200, headers: { ...headers, 'Content-Length': String(size) } });
  }
  let a, b;
  if (m[1] === '') { a = Math.max(0, size - Number(m[2])); b = size - 1; }        // bytes=-500：最后 500 字节
  else { a = Number(m[1]); b = m[2] === '' ? size - 1 : Math.min(Number(m[2]), size - 1); }
  if (size === 0 || a >= size || b < a) return new Response(null, { status: 416, headers: { ...headers, 'Content-Range': `bytes */${size}` } });
  return new Response(body(a, b), { status: 206, headers: { ...headers, 'Content-Length': String(b - a + 1), 'Content-Range': `bytes ${a}-${b}/${size}` } });
}

module.exports = { serveFile };
