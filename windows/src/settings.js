// 软件自己的设置（相当于 Mac 版的 UserDefaults），存在用户数据文件夹的 settings.json
const fs = require('fs');
const path = require('path');
const { app, safeStorage } = require('electron');

let file = null, data = null;

function load() {
  if (data) return data;
  file = path.join(app.getPath('userData'), 'settings.json');
  try { data = JSON.parse(fs.readFileSync(file, 'utf8')); if (!data || typeof data !== 'object' || Array.isArray(data)) data = {}; }
  catch { data = {}; }
  return data;
}

function save() {
  const tmp = file + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(data, null, 1));
  fs.renameSync(tmp, file);
}

const S = {
  get(k, def) { const v = load()[k]; return v === undefined ? def : v; },
  set(k, v) { load(); if (v === undefined || v === null) delete data[k]; else data[k] = v; save(); },
  strings(k) { const v = S.get(k, []); return Array.isArray(v) ? v.filter(x => typeof x === 'string') : []; },
};

// Gladia 密钥：用系统加密（Windows 是 DPAPI）存，不存明文
const Keys = {
  file() { return path.join(app.getPath('userData'), 'gladia-keys.bin'); },
  list() {
    try {
      const buf = fs.readFileSync(Keys.file());
      if (!safeStorage.isEncryptionAvailable()) return [];
      const a = JSON.parse(safeStorage.decryptString(buf));
      return Array.isArray(a) ? a.filter(x => typeof x === 'string' && x) : [];
    } catch { return []; }
  },
  setList(a) {
    if (!a.length) { try { fs.unlinkSync(Keys.file()); } catch {} return; }
    if (!safeStorage.isEncryptionAvailable()) throw new Error('系统加密不可用，没法安全保存密钥');
    fs.writeFileSync(Keys.file(), safeStorage.encryptString(JSON.stringify(a)));
  },
  get current() { return S.get('gladiaKeyIdx', 0) | 0; },
  set current(v) { S.set('gladiaKeyIdx', v | 0); },
};

module.exports = { S, Keys };
