// ffmpeg：查视频信息、取画面、读声音（对应 Mac 版里 AVFoundation 做的事）
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

function ffmpegPath() {
  // 装好的软件：用安装包里自带的 ffmpeg（打包时下载官方 FFmpeg 并核对过指纹，见 scripts/get-ffmpeg.js）。
  // 只认这一个位置，不去系统里找，免得用到别人放的同名程序
  const { app } = require('electron');
  if (app && app.isPackaged) return path.join(process.resourcesPath, process.platform === 'win32' ? 'ffmpeg.exe' : 'ffmpeg');
  // 开发时：用 ffmpeg-static（只装在开发环境），没有就用系统里的 ffmpeg
  let p = null;
  try { p = require('ffmpeg-static'); } catch {}
  if (p && fs.existsSync(p)) return p;
  return 'ffmpeg';
}
const FF = ffmpegPath();

/** 跑 ffmpeg，收集输出（stdout 是 Buffer） */
function run(args, { input, maxBuffer = 1 << 30, signal } = {}) {
  return new Promise((resolve, reject) => {
    const p = spawn(FF, ['-hide_banner', '-nostdin', ...args], { windowsHide: true });
    const out = [], err = []; let n = 0;
    p.stdout.on('data', d => { n += d.length; if (n <= maxBuffer) out.push(d); });
    p.stderr.on('data', d => { err.push(d); });
    p.on('error', reject);
    if (signal) signal.addEventListener('abort', () => p.kill('SIGKILL'), { once: true });
    p.on('close', code => resolve({ code, stdout: Buffer.concat(out), stderr: Buffer.concat(err).toString('utf8') }));
    if (input) { p.stdin.end(input); } else p.stdin.end();
  });
}

const probeCache = new Map();
/** 时长、宽高、帧率、有没有声音（ffmpeg -i 的输出里读） */
async function probe(file) {
  let st; try { st = fs.statSync(file); } catch { return null; }
  const k = file + '|' + st.size + '|' + st.mtimeMs;
  if (probeCache.has(k)) return probeCache.get(k);
  const r = await run(['-i', file]);
  const s = r.stderr;
  const info = { dur: 0, w: 0, h: 0, fps: 0, audio: false, video: false, rot: 0 };
  const d = /Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)/.exec(s);
  if (d) info.dur = +d[1] * 3600 + +d[2] * 60 + +d[3];
  const v = /Stream #\d+:\d+[^\n]*?: Video: [^\n]*?(\d{2,5})x(\d{2,5})[^\n]*/.exec(s);
  if (v) {
    info.video = true; info.w = +v[1]; info.h = +v[2];
    const f = /([\d.]+) fps/.exec(v[0]) || /([\d.]+) tbr/.exec(v[0]);
    if (f) info.fps = +f[1];
  }
  const rot = /rotation of (-?[\d.]+) degrees/.exec(s) || /rotate\s*:\s*(-?\d+)/.exec(s);
  if (rot) { info.rot = ((Math.round(+rot[1]) % 360) + 360) % 360; if (info.rot === 90 || info.rot === 270) [info.w, info.h] = [info.h, info.w]; }
  info.audio = /Stream #\d+:\d+[^\n]*: Audio:/.test(s);
  if (!info.dur && !info.video && !info.audio) return null;
  probeCache.set(k, info);
  return info;
}

module.exports = { FF, run, probe };
