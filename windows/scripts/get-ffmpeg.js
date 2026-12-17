// 下载官方 FFmpeg（Windows 64 位，Gyan 编译版），核对指纹后放到 vendor/，打包时装进安装包
// - 版本和指纹写死在下面：升级 FFmpeg 时，三项一起改
// - 指纹对不上就停下并删掉下载的文件，不会用来路不明的程序打包
// 用法：npm run ffmpeg   （npm run dist 会自动先跑这一步）
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawnSync } = require('child_process');
const { Readable } = require('stream');
const { pipeline } = require('stream/promises');

const FFMPEG = {
  version: '9.1',
  url: 'https://github.com/GyanD/codexffmpeg/releases/download/9.1/ffmpeg-9.1-essentials_build.zip',
  // 来源：GitHub 发布页显示的指纹，和 gyan.dev 官网公布的 ffmpeg-9.1-essentials_build.zip.sha256 一致
  sha256: 'b9bbbb3acece000cbeec994f856649354e52c773807841e78908374b24d658fd',
};

const ROOT = path.join(__dirname, '..');
const OUT = path.join(ROOT, 'vendor');
const EXE = path.join(OUT, 'ffmpeg.exe');
const STAMP = path.join(OUT, 'ffmpeg.version');

// 出错就抛出，由最外层统一报错退出（这样 finally 里的清理一定会跑）
function fail(msg) { throw new Error(msg); }

async function main() {
  // 已经下好、而且是这个版本：不用重下
  if (fs.existsSync(EXE) && fs.existsSync(STAMP) && fs.readFileSync(STAMP, 'utf8').trim() === FFMPEG.sha256) {
    console.log(`ffmpeg ${FFMPEG.version} 已经在 vendor/ 里了`);
    return;
  }
  fs.mkdirSync(OUT, { recursive: true });
  const tmp = path.join(os.tmpdir(), 'ffmpeg-' + crypto.randomUUID() + '.zip');
  const dir = tmp + '.d';
  try {
    console.log(`下载 FFmpeg ${FFMPEG.version}：${FFMPEG.url}`);
    const res = await fetch(FFMPEG.url, { redirect: 'follow' });
    if (!res.ok || !res.body) fail(`下载失败：HTTP ${res.status}`);
    const hash = crypto.createHash('sha256');
    const body = Readable.fromWeb(res.body);
    body.on('data', c => hash.update(c));
    await pipeline(body, fs.createWriteStream(tmp));
    const got = hash.digest('hex');
    if (got !== FFMPEG.sha256) fail(`指纹对不上，已停止。\n  应该是：${FFMPEG.sha256}\n  实际是：${got}`);
    console.log('✓ 指纹核对一致');

    // 用系统自带的 tar 解压（Windows 10 起自带，能解 zip），只取 ffmpeg.exe 和许可证
    const tar = process.platform === 'win32' ? path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'tar.exe') : '/usr/bin/tar';
    const list = spawnSync(tar, ['-tf', tmp], { encoding: 'utf8', maxBuffer: 1 << 26 });
    if (list.status !== 0) fail('读不了压缩包：' + (list.stderr || list.stdout));
    const names = list.stdout.split(/\r?\n/).map(n => n.trim()).filter(Boolean);
    const safe = n => !n.split(/[\\/]/).includes('..');   // 不许解压到别的文件夹
    const exe = names.find(n => safe(n) && /^[^\\/]+\/bin\/ffmpeg\.exe$/i.test(n));
    const lic = names.find(n => safe(n) && /^[^\\/]+\/LICENSE$/i.test(n));
    if (!exe) fail('压缩包里没找到 bin/ffmpeg.exe');
    fs.mkdirSync(dir, { recursive: true });
    const x = spawnSync(tar, ['-xf', tmp, '-C', dir, exe, ...(lic ? [lic] : [])], { encoding: 'utf8' });
    if (x.status !== 0) fail('解压失败：' + (x.stderr || x.stdout));
    for (const f of [EXE, path.join(OUT, 'LICENSE'), STAMP]) fs.rmSync(f, { force: true });
    fs.copyFileSync(path.join(dir, exe), EXE);
    if (lic) fs.copyFileSync(path.join(dir, lic), path.join(OUT, 'LICENSE'));
    if (!lic) fs.writeFileSync(path.join(OUT, 'LICENSE'), 'FFmpeg is licensed under the GPL. Source: https://ffmpeg.org/\n');
    fs.writeFileSync(STAMP, FFMPEG.sha256 + '\n');
    console.log(`✓ 已放好：vendor/ffmpeg.exe（${(fs.statSync(EXE).size / 1048576).toFixed(1)} MB）`);
  } finally {
    fs.rmSync(tmp, { force: true });
    fs.rmSync(dir, { recursive: true, force: true });
  }
}
main().catch(e => { console.error('✗ ' + e.message); process.exit(1); });
