import Cocoa

// 「速剪坊」应用图标（梦幻版）：粉紫渐变的玻璃质感底 + 玫瑰金剪刀 + 星光、爱心、星尘
// 用法：swift icon.swift 输出路径.png   （生成 1024x1024）
let out = CommandLine.arguments[1]
let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func grad(_ cols: [CGColor], _ locs: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: locs)! }
func glow(_ c: CGColor, _ blur: CGFloat) { ctx.setShadow(offset: .zero, blur: blur, color: c) }
func shadow(_ y: CGFloat, _ blur: CGFloat, _ c: CGColor) { ctx.setShadow(offset: CGSize(width: 0, height: y), blur: blur, color: c) }
func noShadow() { ctx.setShadow(offset: .zero, blur: 0, color: nil) }
/// 用渐变填充一条路径
func fill(_ p: CGPath, _ g: CGGradient, _ a: CGPoint, _ b: CGPoint) {
    ctx.saveGState(); ctx.addPath(p); ctx.clip(); ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]); ctx.restoreGState()
}
/// 一团晕开的光（径向渐变）
func blob(_ c: CGPoint, _ r: CGFloat, _ col: UInt32, _ a: CGFloat) {
    ctx.drawRadialGradient(grad([rgb(col, a), rgb(col, 0)], [0, 1]), startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
}

// ---------- 底：玻璃质感的圆角方块 ----------
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState(); shadow(-16, 36, rgb(0x8A4E9E, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(0xF2C6E6)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
// 粉 → 薰衣草紫 → 浅蓝
fill(bodyPath, grad([rgb(0xFFD1E3), rgb(0xE7C3F5), rgb(0xC5C2FA), rgb(0xB9DDFB)], [0, 0.38, 0.7, 1]), CGPoint(x: 150, y: 930), CGPoint(x: 900, y: 120))
// 几团晕开的光，像极光 / 梦境
blob(CGPoint(x: 250, y: 330), 380, 0xFFB3C7, 0.55)
blob(CGPoint(x: 820, y: 820), 360, 0xFFFFFF, 0.55)
blob(CGPoint(x: 840, y: 300), 330, 0xA9C7FF, 0.45)
blob(CGPoint(x: 480, y: 600), 300, 0xF3D9FF, 0.5)
// 一道斜着的珠光（虹彩）
ctx.saveGState()
ctx.translateBy(x: 512, y: 512); ctx.rotate(by: -0.75)
let sheen = grad([rgb(0xFFFFFF, 0), rgb(0xFFE6F3, 0.42), rgb(0xE6F0FF, 0.38), rgb(0xFFFFFF, 0)], [0, 0.4, 0.6, 1])
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 60), end: CGPoint(x: 0, y: 320), options: [])
ctx.restoreGState()
// 光斑（柔焦的小圆点）
for (x, y, r, a) in [(220.0, 760.0, 34.0, 0.45), (300, 690, 16, 0.5), (760, 230, 26, 0.4), (860, 470, 14, 0.5), (180, 470, 12, 0.45), (690, 860, 18, 0.45), (420, 200, 20, 0.35)] {
    blob(CGPoint(x: x, y: y), CGFloat(r) * 2.2, 0xFFFFFF, CGFloat(a))
    ctx.setFillColor(rgb(0xFFFFFF, CGFloat(a) * 0.5)); ctx.fillEllipse(in: CGRect(x: x - r * 0.55, y: y - r * 0.55, width: r * 1.1, height: r * 1.1))
}
// 细颗粒，让底更有质感
srand48(7)
for _ in 0..<26000 {
    let x = CGFloat(drand48()) * 824 + 100, y = CGFloat(drand48()) * 824 + 100
    ctx.setFillColor(drand48() < 0.5 ? rgb(0xFFFFFF, 0.10) : rgb(0x7A4C8C, 0.05))
    ctx.fill(CGRect(x: x, y: y, width: 1.6, height: 1.6))
}
ctx.restoreGState()
// 玻璃边：上沿亮、下沿淡
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 5, dy: 5), cornerWidth: 180, cornerHeight: 180, transform: nil))
ctx.setLineWidth(10); ctx.replacePathWithStrokedPath(); ctx.clip()
ctx.drawLinearGradient(grad([rgb(0xFFFFFF, 0.85), rgb(0xFFFFFF, 0.15), rgb(0xFFFFFF, 0.45)], [0, 0.6, 1]), start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
ctx.restoreGState()

// ---------- 星尘轨迹：从左下划向右上，表示「快」 ----------
func sparkle(_ c: CGPoint, _ r: CGFloat, _ col: CGColor, glowCol: CGColor? = nil, thin: CGFloat = 0.18) {
    ctx.saveGState()
    if let gc = glowCol { glow(gc, r * 0.9) }
    ctx.setFillColor(col)
    // 四角星：用四段弧线往中心收
    let w = r * thin
    ctx.move(to: CGPoint(x: c.x, y: c.y + r))
    ctx.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
    ctx.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
    ctx.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
    ctx.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
    ctx.closePath(); ctx.fillPath()
    ctx.restoreGState()
}
// 一串散开的星尘，越往右上越大越亮
for (x, y, r) in [(205.0, 232.0, 6.0), (262, 250, 9), (318, 236, 7), (360, 280, 12), (300, 300, 6), (420, 262, 8), (232, 300, 5)] {
    sparkle(CGPoint(x: x, y: y), CGFloat(r) * 1.6, rgb(0xFFFFFF, 0.95), glowCol: rgb(0xFFFFFF, 0.9))
}

// ---------- 剪刀：玫瑰金，刀尖朝右上 ----------
let pivot = CGPoint(x: 492, y: 470)
let dir: CGFloat = .pi / 4
let open: CGFloat = 0.36
let roseGold = grad([rgb(0xFFEDE6), rgb(0xF2B3AE), rgb(0xD9808F), rgb(0xB45475), rgb(0xE9A9B2)], [0, 0.28, 0.52, 0.8, 1])
let roseGoldDark = grad([rgb(0xF7CFC9), rgb(0xCF7590), rgb(0xA24C6E), rgb(0xE19AAA)], [0, 0.4, 0.75, 1])

func bladePath(_ side: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let w: CGFloat = 56 * side
    p.move(to: CGPoint(x: -30, y: -6 * side))
    p.addCurve(to: CGPoint(x: 360, y: 0), control1: CGPoint(x: 70, y: w * 1.15), control2: CGPoint(x: 300, y: w * 0.55))
    p.addCurve(to: CGPoint(x: -30, y: -6 * side), control1: CGPoint(x: 260, y: -4 * side), control2: CGPoint(x: 60, y: -8 * side))
    p.closeSubpath()
    return p
}
func handlePath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 0, y: 0)); p.addLine(to: CGPoint(x: -118, y: 0))
    let a = p.copy(strokingWithWidth: 40, lineCap: .round, lineJoin: .round, miterLimit: 10)
    let ring = CGPath(ellipseIn: CGRect(x: -266, y: -58, width: 140, height: 116), transform: nil).copy(strokingWithWidth: 40, lineCap: .round, lineJoin: .round, miterLimit: 10)
    let m = CGMutablePath(); m.addPath(a); m.addPath(ring)
    return m
}
ctx.saveGState()
ctx.translateBy(x: pivot.x, y: pivot.y)
ctx.rotate(by: dir)
// 先画整体的柔和投影
for side in [CGFloat(-1), 1] {
    ctx.saveGState(); ctx.rotate(by: open * side)
    shadow(-12, 26, rgb(0x8A3F6E, 0.35))
    ctx.addPath(bladePath(side)); ctx.addPath(handlePath()); ctx.setFillColor(rgb(0xE8A6B4)); ctx.fillPath()
    ctx.restoreGState()
}
for side in [CGFloat(-1), 1] {
    ctx.saveGState(); ctx.rotate(by: open * side)
    // 刀片：金属渐变 + 刀刃上一条亮线
    fill(bladePath(side), roseGold, CGPoint(x: 0, y: 60 * side), CGPoint(x: 0, y: -20 * side))
    ctx.saveGState(); ctx.addPath(bladePath(side)); ctx.clip()
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.85)); ctx.setLineWidth(6); ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: 30, y: 14 * side)); ctx.addQuadCurve(to: CGPoint(x: 330, y: 8 * side), control: CGPoint(x: 180, y: 40 * side)); ctx.strokePath()
    ctx.restoreGState()
    // 手柄：同样的金属渐变，环上加高光
    let hp = handlePath()
    fill(hp, roseGoldDark, CGPoint(x: -200, y: 60), CGPoint(x: -200, y: -60))
    ctx.saveGState(); ctx.addPath(hp); ctx.clip()
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.7)); ctx.setLineWidth(7); ctx.setLineCap(.round)
    ctx.addArc(center: CGPoint(x: -196, y: 0), radius: 66, startAngle: 1.9, endAngle: 2.9, clockwise: false); ctx.strokePath()
    ctx.restoreGState()
    ctx.restoreGState()
}
// 转轴：一颗珍珠
let pearl = CGRect(x: -26, y: -26, width: 52, height: 52)
ctx.saveGState(); shadow(-3, 8, rgb(0x8A3F6E, 0.4)); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillEllipse(in: pearl); ctx.restoreGState()
ctx.saveGState(); ctx.addEllipse(in: pearl); ctx.clip()
ctx.drawRadialGradient(grad([rgb(0xFFFFFF), rgb(0xFBE3F0), rgb(0xD9C3EE)], [0, 0.55, 1]), startCenter: CGPoint(x: -8, y: 9), startRadius: 0, endCenter: .zero, endRadius: 30, options: [])
ctx.restoreGState()
ctx.restoreGState()

// ---------- 星光和爱心：在两片刀刃中间 ----------
let tipC = CGPoint(x: pivot.x + 300 * cos(dir), y: pivot.y + 300 * sin(dir))
sparkle(tipC, 118, rgb(0xFFFFFF), glowCol: rgb(0xFFF3C4, 1), thin: 0.14)
sparkle(tipC, 62, rgb(0xFFF6D8), thin: 0.2)
blob(tipC, 70, 0xFFFFFF, 0.9)
sparkle(CGPoint(x: tipC.x + 120, y: tipC.y + 70), 36, rgb(0xFFFFFF), glowCol: rgb(0xFFFFFF, 0.9))
sparkle(CGPoint(x: tipC.x - 40, y: tipC.y + 150), 22, rgb(0xFFFFFF, 0.95), glowCol: rgb(0xFFFFFF, 0.9))
// 小爱心
func heart(_ c: CGPoint, _ s: CGFloat, _ rot: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: rot); ctx.scaleBy(x: s, y: s)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 0, y: -0.9))
    p.addCurve(to: CGPoint(x: -1, y: 0.35), control1: CGPoint(x: -0.55, y: -0.45), control2: CGPoint(x: -1, y: -0.15))
    p.addCurve(to: CGPoint(x: 0, y: 0.55), control1: CGPoint(x: -1, y: 0.95), control2: CGPoint(x: -0.25, y: 1.0))
    p.addCurve(to: CGPoint(x: 1, y: 0.35), control1: CGPoint(x: 0.25, y: 1.0), control2: CGPoint(x: 1, y: 0.95))
    p.addCurve(to: CGPoint(x: 0, y: -0.9), control1: CGPoint(x: 1, y: -0.15), control2: CGPoint(x: 0.55, y: -0.45))
    p.closeSubpath()
    shadow(-0.06, 0.25 * s, rgb(0xC0587E, 0.35))
    ctx.addPath(p); ctx.setFillColor(rgb(0xFF8FB4)); ctx.fillPath()
    noShadow()
    fill(p, grad([rgb(0xFFC2D6), rgb(0xFF7FA8), rgb(0xF0608F)], [0, 0.55, 1]), CGPoint(x: -0.6, y: 0.9), CGPoint(x: 0.6, y: -0.9))
    ctx.setFillColor(rgb(0xFFFFFF, 0.8)); ctx.fillEllipse(in: CGRect(x: -0.68, y: 0.22, width: 0.32, height: 0.22))
    ctx.restoreGState()
}
heart(CGPoint(x: 790, y: 335), 62, 0.22)

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
