#!/usr/bin/env python3
"""给 index.html 生成「春夏秋冬」4 个主题 × 明 / 暗 两种模式的配色。

用法：python3 themes.py        （改完主题参数后重跑一次即可，可以反复跑）

做法：
1. 把所有 <style> 里和页面静态 HTML（<script> 以外）的 style="" 里写死的颜色，换成 var(--k-颜色)。
   变量名里记着原来的颜色（原来的配色就是「暗色」的基准），所以这一步可以反复跑。
2. 按下面 THEMES 的参数，为每个主题 × 明暗算出每个变量的值，写进 index.html 里
   「主题配色：自动生成」那段 <style>。
   - 灰色系（底、面板、边框、文字）：染上主题的色调；明亮模式把深浅倒过来。
   - 蓝色系（原来的强调色）：换成主题的强调色。
   - 红绿黄等表示状态的颜色：保持原色相，明亮模式下调深，保证在浅底上看得清。
纯白、纯黑、黑色阴影不改（按钮上的白字、视频的黑底）。脚本里画的颜色（字幕、波形）不改。
"""
import colorsys, re, sys, pathlib

# 主题参数：强调色色相（度）、强调色饱和度倍数、灰色的染色饱和度（暗, 明）、灰色色相
THEMES = {
    'spring': dict(hue=338, sat=0.85, tint=(0.26, 0.55), nhue=330,    # 春：樱花粉
                   lacc=(0.62, 0.68), onacc='#ffffff'),           # 明亮版强调色：柔和的樱花粉，不要深玫红
    'summer': dict(hue=178, sat=0.85, tint=(0.30, 0.45), nhue=190),   # 夏：海水薄荷
    'autumn': dict(hue=22,  sat=0.90, tint=(0.24, 0.50), nhue=30),    # 秋：枫叶橙
    'winter': dict(hue=214, sat=0.80, tint=(0.28, 0.45), nhue=218),   # 冬：冰雪蓝
}
BLUE_REF = 218          # 原来强调色的色相
P = pathlib.Path(__file__).with_name('index.html')
s = P.read_text(encoding='utf-8')

COL = re.compile(r"#[0-9a-fA-F]{6}(?![0-9a-zA-Z])|#[0-9a-fA-F]{3}(?![0-9a-zA-Z])|rgba?\(\s*\d+\s*,\s*\d+\s*,\s*\d+\s*(?:,\s*[\d.]+\s*)?\)")

def parse(c):
    if c.startswith('#'):
        h = c[1:]
        if len(h) == 3: h = ''.join(x * 2 for x in h)
        return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), 1.0
    n = [x.strip() for x in c[c.index('(') + 1:-1].split(',')]
    return int(n[0]), int(n[1]), int(n[2]), float(n[3]) if len(n) > 3 else 1.0

def keep(r, g, b, a):
    if (r, g, b) == (0, 0, 0): return True                 # 黑：视频底、阴影
    if (r, g, b) == (255, 255, 255) and a == 1: return True  # 纯白：彩色按钮上的白字
    return False

def name(r, g, b, a):
    return f"--k-{r:02x}{g:02x}{b:02x}" + ('' if a == 1 else f"-{round(a * 100):02d}")

def to_var(m):
    r, g, b, a = parse(m.group(0))
    return m.group(0) if keep(r, g, b, a) else f"var({name(r, g, b, a)})"

def conv(text):
    # 跳过 url(...)，只换颜色
    out, i = [], 0
    for u in re.finditer(r"url\([^)]*\)", text):
        out.append(COL.sub(to_var, text[i:u.start()])); out.append(u.group(0)); i = u.end()
    out.append(COL.sub(to_var, text[i:]))
    return ''.join(out)

# ---- 第 1 步：换成变量 ----
GEN_START, GEN_END = '<style id="themeGen">', '</style><!--themeGen-->'
if GEN_START in s:
    a0 = s.index(GEN_START); s = s[:a0] + s[s.index(GEN_END) + len(GEN_END):]
# 所有 <style>（自动生成那段已先删掉）整段换；<script> 以外的 HTML 里只换 style="..."
out, i = [], 0
for m in re.finditer(r"<style>(.*?)</style>|<script[^>]*>.*?</script>", s, re.S):
    seg = s[i:m.start()]
    out.append(re.sub(r'style="[^"]*"', lambda x: conv(x.group(0)), seg) if '<body' in s[:m.start()] else seg)
    out.append('<style>' + conv(m.group(1)) + '</style>' if m.group(0).startswith('<style>') else m.group(0))
    i = m.end()
out.append(s[i:]); s = ''.join(out)

# ---- 第 2 步：算每个主题的值 ----
names = sorted(set(re.findall(r"var\((--k-[0-9a-f]{6}(?:-\d+)?)\)", s)))

def hx(r, g, b):
    return '#%02x%02x%02x' % tuple(max(0, min(255, round(x * 255))) for x in (r, g, b))

def light_l(l):
    # 明亮模式的灰色：深底变成很浅的底（面板比底稍深一点），浅字变成深字
    if l < 0.35: return 1 - l * 0.42   # 底和面板接近白色
    if l > 0.5: return 0.06 + (1 - l) * 0.9
    return 0.853 + (l - 0.35) / 0.15 * (0.51 - 0.853)

def wc(rgb):
    # 白字在这个底色上的对比度
    f = lambda v: v / 12.92 if v <= .03928 else ((v + .055) / 1.055) ** 2.4
    L = .2126 * f(rgb[0]) + .7152 * f(rgb[1]) + .0722 * f(rgb[2])
    return 1.05 / (L + .05)

def value(nm, th, light):
    m = re.match(r"--k-([0-9a-f]{6})(?:-(\d+))?", nm)
    c = m.group(1); a = int(m.group(2)) / 100 if m.group(2) else 1.0
    r, g, b = int(c[0:2], 16) / 255, int(c[2:4], 16) / 255, int(c[4:6], 16) / 255
    h, l, sat = colorsys.rgb_to_hls(r, g, b)
    hd = h * 360
    if (r, g, b) == (1, 1, 1):                       # 半透明白：明亮模式换成半透明黑
        return f"rgba(255,255,255,{a:g})" if not light else f"rgba(40,30,50,{a * 0.55:.3g})"
    if sat < 0.2 or (max(r, g, b) - min(r, g, b)) < 0.06:   # 灰色系
        nl = l if not light else light_l(l)
        ns = th['tint'][1 if light else 0] * (1 - abs(nl - 0.5) * 0.6)
        if light and nl < 0.5: ns *= 0.6                     # 明亮模式的深色字少染一点
        col = colorsys.hls_to_rgb(th['nhue'] / 360, nl, ns)
    elif 190 <= hd <= 240:                                   # 蓝色系 = 强调色
        nh = (th['hue'] + (hd - BLUE_REF) * 0.5) % 360
        nl = l if not light else max(0.28, min(0.9, 1 - l + (0.08 if l > 0.5 else 0)))
        if light and l > 0.5: nl = min(nl, 0.56)             # 明亮模式的强调色：不要太深，字色另外按底色自动选
        if light and l > 0.7: nl = min(nl, 0.27)             # 原来是浅色字的，在浅底上再深一点
        ns = min(1, sat * th['sat'])
        if light and 'lacc' in th and 0.5 < l <= 0.7: nl, ns = th['lacc'][0], th['lacc'][1] * sat   # 主题自定的明亮版强调色
        if 0.5 < l <= 0.7:                                    # 当按钮底色用的强调色：一律配白字，底色调到白字看得清为止
            while nl > 0.3 and wc(colorsys.hls_to_rgb(nh / 360, nl, ns)) < 3.0: nl -= 0.01
        col = colorsys.hls_to_rgb(nh / 360, nl, ns)
    else:                                                     # 红绿黄：状态色
        nl = l if not light else max(0.3, min(0.92, 1 - l))
        if light and l > 0.5: nl = min(nl, 0.32)   # 浅底上的状态字要够深
        col = colorsys.hls_to_rgb(h, nl, sat)
    v = hx(*col)
    if a == 1: return v
    return 'rgba(%d,%d,%d,%g)' % (int(v[1:3], 16), int(v[3:5], 16), int(v[5:7], 16), a)

css = [GEN_START, '/* 主题配色：自动生成，别手改。改 themes.py 里的参数后运行 python3 themes.py */']
for tn, th in THEMES.items():
    for md in ('dark', 'light'):
        body = ';'.join(f"{n}:{value(n, th, md == 'light')}" for n in names)
        # 强调色按钮上的字：白字和深字哪个对比更强就用哪个
        acc = value('--k-4c8dff', th, md == 'light')
        lum = lambda c: sum(w * ((v / 255 / 12.92) if v / 255 <= .03928 else ((v / 255 + .055) / 1.055) ** 2.4) for w, v in zip((.2126, .7152, .0722), (int(c[1:3], 16), int(c[3:5], 16), int(c[5:7], 16))))
        la = lum(acc)
        auto = '#ffffff' if (1.05 / (la + .05)) >= 3.0 else '#1a1420'
        body += ';--on-accent:#ffffff'   # 强调色按钮一律白字
        css.append(f'html[data-th="{tn}"][data-md="{md}"]{{color-scheme:{md};{body}}}')
css.append(GEN_END)
s = s.replace('</head>', '\n'.join(css) + '\n</head>', 1)
P.write_text(s, encoding='utf-8')
print(f'已生成：{len(THEMES)} 个主题 × 明暗，{len(names)} 个颜色变量')
