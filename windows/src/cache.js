// 清理缓存：临时缓存随时能清（会自动重建）；字幕识别结果要单独选（清了要重新识别、会花钱）
// 审片和剪辑记录（state.json）永远不动
const fs = require('fs');
const path = require('path');
const { dialog, session } = require('electron');
const ctx = require('./main');

function dirSize(d) {
  let n = 0;
  const walk = p => { let es; try { es = fs.readdirSync(p, { withFileTypes: true }); } catch { return; } for (const e of es) { const f = path.join(p, e.name); if (e.isDirectory()) walk(f); else { try { n += fs.statSync(f).size; } catch {} } } };
  walk(d); return n;
}
function sizeText(n) {
  if (n < 1024) return n + ' 字节';
  const u = ['KB', 'MB', 'GB']; let i = -1;
  do { n /= 1024; i++; } while (n >= 1024 && i < u.length - 1);
  return n.toFixed(n < 10 ? 1 : 0) + ' ' + u[i];
}

async function clearCache() {
  if (require('./engine-host').exporting()) { ctx.toast('正在导出，导完再清理缓存'); return; }
  const subDir = require('./subs').cacheDir();
  let subN = 0; try { subN = fs.readdirSync(subDir).filter(f => f.endsWith('.json')).length; } catch {}
  const subSize = dirSize(subDir);
  const webSize = await session.defaultSession.getCacheSize().catch(() => 0);
  const r = await dialog.showMessageBox(ctx.win, {
    type: 'question',
    message: '清理缓存',
    detail: `你的审片结果、剪辑、字幕修改、项目列表都不会被清掉。\n\n· 临时缓存（预览画面、音波分析、网页缓存，约 ${sizeText(webSize)}）：清掉后会自动重新生成，第一次打开项目会慢一点。\n· 字幕识别结果（${subN} 个，${sizeText(subSize)}）：⚠️ 清掉后要重新识别字幕，会再花 Gladia 的额度。`,
    buttons: ['只清临时缓存', '临时缓存 + 字幕识别结果', '取消'], defaultId: 0, cancelId: 2, noLink: true,
  });
  if (r.response === 2) return;
  const parts = []; let freed = 0;
  if (r.response === 1) {
    for (const f of fs.readdirSync(subDir)) if (f.endsWith('.json')) { try { fs.unlinkSync(path.join(subDir, f)); } catch {} }
    freed += subSize; parts.push(`字幕识别结果 ${subN} 个`);
  }
  require('./audio').clear();
  require('./engine-host').clearCache();
  await session.defaultSession.clearCache().catch(() => {});
  freed += webSize; parts.push('临时缓存');
  ctx.toast('已清理：' + parts.join('、') + '，腾出约 ' + sizeText(freed));
  ctx.js('window.mkPreview&&MKMODE&&mkPreview(0,true)');
}

module.exports = { clearCache };
