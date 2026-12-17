// 字体：软件自带的字体 + 系统字体，换成画布能用的 CSS 字体写法
// （对应 Mac 版的 Fonts / VKSub.font）
(function () {
  const IS_WIN = /Windows/i.test(navigator.userAgent);
  // 旧样式 / 文字图层用的字体名（PostScript 名）→ [CSS 字体, 粗细]
  const PS = {
    'RobotoCondensed-ExtraBold': ['"Roboto Condensed"', 800],
    'RobotoCondensed-Black': ['"Roboto Condensed"', 900],
    'RobotoCondensed-Bold': ['"Roboto Condensed"', 700],
    'Helvetica-Bold': ['"Helvetica Neue", Helvetica, Arial, Arimo', 700],
    'Arial-BoldMT': ['Arial, Arimo', 700],
    'Impact': ['Impact, Anton', 400],
  };
  function psFont(name, size) {
    const f = PS[name] || ['"' + String(name).replace(/["\\]/g, '') + '", Arimo', 700];
    return `${f[1]} ${size}px ${f[0]}, sans-serif`;
  }
  // VideoKit 样式的字体（family）
  const FAM = {
    'Segoe UI': '"Segoe UI", Arimo',            // Windows 自带；没有就用长得像的 Arimo
    'Helvetica Neue': '"Helvetica Neue", Helvetica, Arial, Arimo',
    'PingFang SC': '"PingFang SC", "Microsoft YaHei", Arimo',
    'Comic Sans MS': '"Comic Sans MS", Arimo',
    'Impact': 'Impact, Anton',
  };
  function vkFamily(fam) {
    fam = String(fam || 'Arimo');
    return (FAM[fam] || '"' + fam.replace(/["\\]/g, '') + '", Arimo') + ', sans-serif';
  }
  window.AQRFonts = { psFont, vkFamily, IS_WIN };
})();
