import AppKit
import CoreText
import CoreImage

// VideoKit 风格的字幕：逐词跟读高亮、底框（整块 / 每行贴合）、当前词底框、未读变淡、
// 渐变字、描边阴影、出场动画（淡入、弹出、滑入、底条擦除、逐词弹出）。
// 参数名和含义照 VideoKit 的字幕样式预设（字号、留白等都按 1080 宽的画面算）。

struct VKStyle {
    let d: [String: Any]
    func n(_ k: String, _ def: Double) -> Double {
        if let v = d[k] as? NSNumber { return v.doubleValue }
        if let s = d[k] as? String, let v = Double(s) { return v }
        return def
    }
    func b(_ k: String, _ def: Bool) -> Bool {
        if let v = d[k] as? Bool { return v }
        if let v = d[k] as? NSNumber { return v.boolValue }
        return def
    }
    func s(_ k: String, _ def: String) -> String {
        if let v = d[k] as? String, !v.isEmpty { return v }
        return def
    }
    /// VideoKit 的不透明度有 0~1 和 0~255 两种写法
    func alpha(_ k: String, _ def: Double) -> CGFloat {
        let v = n(k, def)
        return CGFloat(v <= 1 ? max(0, v) : min(1, v / 255))
    }
    func colors(_ k: String) -> [CGColor] {
        s(k, "").split(separator: ",").map { hexColor(String($0).trimmingCharacters(in: .whitespaces)) }
    }
    var upper: Bool { b("uppercase", false) || s("text_transform", "none") == "uppercase" }
    /// 大小写：全大写 / 全小写 / 每个词首字母大写
    func tx(_ w: String) -> String {
        if upper { return w.uppercased() }
        switch s("text_transform", "none") {
        case "lowercase": return Proper.fix(w.lowercased())
        case "capitalize": return w.prefix(1).uppercased() + w.dropFirst()
        default: return Proper.fix(w)
        }
    }
}

/// 一定要首字母大写的词（Amém、Deus、Senhor、Jesus）：识别出来是小写也改成大写开头，前后的标点不动
enum Proper {
    static let names: Set<String> = ["amem", "deus", "senhor", "jesus"]
    static func fix(_ w: String) -> String {
        guard let a = w.firstIndex(where: { $0.isLetter }), let z = w.lastIndex(where: { $0.isLetter }) else { return w }
        let core = w[a...z]
        let key = core.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard names.contains(key) else { return w }
        let pre = String(w[..<a]), post = String(w[w.index(after: z)...])
        if key == "amem", !core.contains(where: { $0.isUppercase && core.first != $0 }) { return pre + "Amém" + post }   // 没带重音的也写成 Amém（全大写的不动）
        guard let f = core.first, f.isLowercase else { return w }
        return pre + f.uppercased() + core.dropFirst() + post
    }
}

enum VKSub {
    static let W: CGFloat = 1080

    static func installed(_ family: String) -> Bool {
        (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).contains(family)
    }

    static func font(_ st: VKStyle, scale: CGFloat = 1) -> CTFont {
        Fonts.register()
        var fam = st.s("font_family", "Arimo")
        // Segoe UI 是微软的字体，软件里不能带；电脑上自己装了就用它，没装就用长得像的 Arimo
        if fam == "Segoe UI" && !VKSub.installed("Segoe UI") { fam = "Arimo" }
        let size = CGFloat(st.n("fontsize", 74)) * scale
        let w = st.n("font_weight", st.b("bold", true) ? 700 : 400)
        let italic = st.b("italic", false)
        let wt: CGFloat = w >= 900 ? 0.62 : w >= 800 ? 0.56 : w >= 700 ? 0.4 : w >= 600 ? 0.3 : w >= 500 ? 0.23 : 0
        var traits: [CFString: Any] = [kCTFontWeightTrait: wt]
        if italic { traits[kCTFontSymbolicTrait] = CTFontSymbolicTraits.traitItalic.rawValue }
        let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: fam, kCTFontTraitsAttribute: traits] as CFDictionary)
        var f = CTFontCreateWithFontDescriptor(desc, size, nil)
        // 可变字体（如 Montserrat）：直接设粗细轴
        let wghtTag = 0x77676874
        if let axes = CTFontCopyVariationAxes(f) as? [[CFString: Any]],
           axes.contains(where: { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.intValue == wghtTag }) {
            let d2 = CTFontDescriptorCreateCopyWithVariation(CTFontCopyFontDescriptor(f), wghtTag as CFNumber, CGFloat(w))
            f = CTFontCreateWithFontDescriptor(d2, size, nil)
        }
        if italic && !CTFontGetSymbolicTraits(f).contains(.traitItalic) {
            var m = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
            f = CTFontCreateCopyWithAttributes(f, size, &m, nil)
        }
        return f
    }

    static func line(_ s: String, _ font: CTFont, kern: CGFloat) -> CTLine {
        var a: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                               NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        if kern != 0 { a[NSAttributedString.Key(kCTKernAttributeName as String)] = kern }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: a))
    }
    static func width(_ s: String, _ font: CTFont, kern: CGFloat) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(s, font, kern: kern), nil, nil, nil))
    }

    /// 一屏里的词怎么分行
    static func layout(_ words: [String], st: VKStyle, font: CTFont) -> [[Int]] {
        guard !words.isEmpty else { return [] }
        let maxW = W * CGFloat(st.n("wrap_width_percent", 90)) / 100
        let kern = CGFloat(st.n("letter_spacing", 0))
        let sp = width(" ", font, kern: kern) + CGFloat(st.n("word_spacing", 0))
        let perLine = Int(st.n("max_words_per_line", 0))
        // 短句平均分两行：只在允许两行以上时才这样（选了一行就不拆）
        if st.b("balanced_two_line_wrap", false) && st.n("wrap_lines", 2) >= 2 && words.count >= 2 && words.count <= 5 {
            let h = (words.count + 1) / 2
            return [Array(0..<h), Array(h..<words.count)]
        }
        var lines: [[Int]] = [], cur: [Int] = [], cw: CGFloat = 0
        for (i, w) in words.enumerated() {
            let ww = width(st.tx(w), font, kern: kern)
            if !cur.isEmpty && (cw + sp + ww > maxW || (perLine > 0 && cur.count >= perLine)) { lines.append(cur); cur = []; cw = 0 }
            cw += (cur.isEmpty ? 0 : sp) + ww
            cur.append(i)
        }
        if !cur.isEmpty { lines.append(cur) }
        return lines
    }

    /// 按样式把识别出的词分成一屏一屏（每屏保留每个词的时间，给跟读高亮用）
    static func segments(_ words: [SubWord], st: VKStyle, total: Double) -> [SubSeg] {
        let font = font(st)
        let maxLines = max(1, Int(st.n("wrap_lines", 2)))
        let perSeg = Int(st.n("max_words_per_segment", 0))
        var out: [SubSeg] = [], cur: [SubWord] = []
        func flush() {
            guard let f = cur.first, let l = cur.last else { return }
            out.append(make(cur, start: f.start, end: l.end, st: st, font: font))
            cur = []
        }
        for w in words {
            if let last = cur.last {
                let gap = w.start - last.end
                let sentenceEnd = last.word.last.map { ".!?…".contains($0) } ?? false
                let lines = layout((cur + [w]).map { $0.word }, st: st, font: font)
                if gap > 0.6 || sentenceEnd || lines.count > maxLines || (perSeg > 0 && cur.count >= perSeg) { flush() }
            }
            cur.append(w)
        }
        flush()
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : total
            out[i].end = next - out[i].end < 0.8 ? next : min(total, out[i].end + 0.35)
            if i == 0 { out[i].start = max(0, out[i].start - 0.05) }
        }
        return out
    }

    static func make(_ ws: [SubWord], start: Double, end: Double, st: VKStyle, font: CTFont) -> SubSeg {
        let lines = layout(ws.map { $0.word }, st: st, font: font)
        let text = lines.map { $0.map { ws[$0].word }.joined(separator: " ") }.joined(separator: "\n")
        var s = SubSeg(start: start, end: end, text: text)
        s.words = ws
        return s
    }

    /// 手动改过文字：词的时间按字数平均分到这一屏里
    static func retext(_ seg: SubSeg, text: String, st: VKStyle) -> SubSeg {
        let parts = text.replacingOccurrences(of: "\n", with: " \n ").split(separator: " ").map(String.init).filter { !$0.isEmpty }
        let words = parts.filter { $0 != "\n" }
        guard !words.isEmpty else { return seg }
        let total = words.reduce(0) { $0 + max(1, $1.count) }
        var t = seg.start, ws: [SubWord] = []
        let dur = max(0.2, (seg.words.last?.end ?? seg.end) - seg.start)
        for w in words { let d = dur * Double(max(1, w.count)) / Double(total); ws.append(SubWord(word: w, start: t, end: t + d)); t += d }
        var n = seg
        n.words = ws
        if text.contains("\n") {
            n.text = text.split(separator: "\n").map { $0.split(separator: " ").joined(separator: " ") }.joined(separator: "\n")
        } else {
            n = make(ws, start: seg.start, end: seg.end, st: st, font: font(st))
        }
        return n
    }

    // MARK: 缓动
    static func ease(_ name: String, _ t: Double) -> Double {
        let t = min(1, max(0, t))
        switch name {
        case "linear": return t
        case "ease_in": return t * t * t
        case "ease_in_out": return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        case "ease_out_back", "back": let c1 = 1.70158, c3 = c1 + 1; return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
        default: return 1 - pow(1 - t, 3)
        }
    }
}

/// 按帧画字幕：同一屏、同一个当前词的画面会缓存，动画只在合成时做变换
final class VKRenderer {
    let st: VKStyle
    let size: CGSize
    let font: CTFont
    private var cache: [String: CIImage] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    init(style: [String: Any], size: CGSize) {
        st = VKStyle(d: style); self.size = size; font = VKSub.font(st)
    }

    struct Laid { var lines: [[Int]]; var words: [String]; var widths: [CGFloat]; var lineW: [CGFloat]; var space: CGFloat }

    func lay(_ seg: SubSeg) -> Laid {
        let rows = seg.text.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        var lines: [[Int]] = [], words: [String] = []
        for r in rows { var l: [Int] = []; for w in r { l.append(words.count); words.append(w) }; if !l.isEmpty { lines.append(l) } }
        let kern = CGFloat(st.n("letter_spacing", 0))
        let widths = words.map { VKSub.width(st.tx($0), font, kern: kern) }
        let sp = VKSub.width(" ", font, kern: kern) + CGFloat(st.n("word_spacing", 0))
        let lineW = lines.map { l in l.reduce(0) { $0 + widths[$1] } + sp * CGFloat(max(0, l.count - 1)) }
        return Laid(lines: lines, words: words, widths: widths, lineW: lineW, space: sp)
    }

    /// 当前正在念的词（照 VideoKit：没在任何词里时，取最后一个已经开始的词）
    func active(_ seg: SubSeg, _ t: Double, count: Int) -> Int {
        let ws = seg.words
        guard ws.count == count, count > 0 else { return -1 }
        if let i = ws.indices.first(where: { t >= ws[$0].start && ($0 == count - 1 ? t <= ws[$0].end : t < ws[$0].end) }) { return i }
        return ws.indices.last(where: { t >= ws[$0].start - 1e-6 }) ?? 0
    }

    func image(_ seg: SubSeg, at t: Double, canvas: CGRect) -> CIImage? {
        let L = lay(seg)
        guard !L.words.isEmpty else { return nil }
        let act = active(seg, t, count: L.words.count)
        let inType = st.s("anim_in_type", "fade"), outType = st.s("anim_out_type", "fade")
        let wordPop = inType == "word_pop_random_pulse"
        // 逐词弹出：刚开始念的词有一个弹跳缩放
        var pop: Double = -1
        if wordPop, act >= 0, act < seg.words.count {
            let d = st.n("word_pop_random_pulse_duration", 0.22)
            let p = (t - seg.words[act].start) / max(0.05, d)
            if p < 1 { pop = (p * 20).rounded() / 20 }
        }
        // 底条逐行擦除：红底条跟着这屏字幕的时间从左往右长出来，一行铺满再接下一行；字一直全显示
        let boxWipe = st.b("box_wipe_enabled", false) || inType == "box_wipe"
        let key = "\(seg.start)|\(seg.text.hashValue)|\(act)|\(pop)|\(boxWipe)"
        var base: CIImage?
        lock.lock(); base = cache[key]; lock.unlock()
        if base == nil {
            base = render(seg, L, act: act, pop: pop, wordPop: wordPop, boxWipe: boxWipe)
            lock.lock()
            if let b = base { cache[key] = b; order.append(key); if order.count > 60 { cache[order.removeFirst()] = nil } }
            lock.unlock()
        }
        guard var img = base else { return nil }
        if boxWipe {
            let raw = max(0, min(1, (t - seg.start) / max(0.001, seg.end - seg.start)))
            let frac = CGFloat(0.04 + 0.96 * raw)   // 一出现就先露一小截，不会是空的
            if let box = render(seg, L, act: act, pop: pop, wordPop: wordPop, boxWipe: true, boxFrac: frac) { img = img.composited(over: box) }
        }

        // 整屏的出场 / 退场动画
        let block = img.extent
        let cx = block.midX, cy = block.midY
        var alpha: CGFloat = 1, scale: CGFloat = 1, dx: CGFloat = 0, dy: CGFloat = 0, wipe: CGFloat = 1
        let inD = st.n("anim_in_duration", 0.3), outD = st.n("anim_out_duration", 0.25)
        let pin = inD > 0 ? (t - seg.start) / inD : 1
        let pout = outD > 0 ? (seg.end - t) / outD : 1
        func apply(_ type: String, _ p0: Double, easing: String) {
            guard p0 < 1 else { return }
            let p = VKSub.ease(easing, p0)
            switch type {
            case "fade": alpha *= CGFloat(max(0, p))
            case "pop":
                let s = p0 < 0.7 ? 0.6 + (1.15 - 0.6) * VKSub.ease("ease_out", p0 / 0.7) : 1.15 - 0.15 * VKSub.ease("ease_out", (p0 - 0.7) / 0.3)
                scale *= CGFloat(s); alpha *= CGFloat(min(1, p0 * 2.5))
            case "slide_up": dy -= CGFloat(1 - p) * 80; alpha *= CGFloat(min(1, p0 * 2))
            case "slide_down": dy += CGFloat(1 - p) * 80; alpha *= CGFloat(min(1, p0 * 2))
            case "slide_left": dx += CGFloat(1 - p) * 80; alpha *= CGFloat(min(1, p0 * 2))
            case "slide_right": dx -= CGFloat(1 - p) * 80; alpha *= CGFloat(min(1, p0 * 2))
            case "box_wipe": break   // 底条的擦除在上面单独画
            case "zoom": scale *= CGFloat(0.5 + 0.5 * p); alpha *= CGFloat(p)
            default: break
            }
        }
        if !wordPop { apply(inType, pin, easing: st.s("anim_in_easing", "ease_out")) }
        else if pin < 1 { apply("fade", min(1, pin * 3), easing: "linear") }
        apply(outType == "slide_up" ? "slide_down" : outType == "slide_down" ? "slide_up" : outType, pout, easing: st.s("anim_out_easing", "ease_in_out"))
        if wipe < 1 { img = img.cropped(to: CGRect(x: block.minX, y: block.minY, width: block.width * wipe, height: block.height)) }
        if scale != 1 {
            img = img.transformed(by: CGAffineTransform(translationX: -cx, y: -cy).concatenating(CGAffineTransform(scaleX: scale, y: scale)).concatenating(CGAffineTransform(translationX: cx, y: cy)))
        }
        if dx != 0 || dy != 0 { img = img.transformed(by: CGAffineTransform(translationX: dx, y: dy)) }
        if alpha < 0.999 { img = img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, alpha))]) }
        return img.cropped(to: canvas)
    }

    /// 画出一屏（只画字幕所在的那块，坐标是整个画面）
    /// boxWipe：底条要单独按进度画（这里画字时不画底条）；boxFrac 不为空 = 只画底条，铺到这个进度
    private func render(_ seg: SubSeg, _ L: Laid, act: Int, pop: Double, wordPop: Bool, boxWipe: Bool = false, boxFrac: CGFloat? = nil) -> CIImage? {
        let Wc = size.width, Hc = size.height
        let k = Wc / VKSub.W                          // 预设按 1080 宽设计
        let F = CGFloat(st.n("fontsize", 74)) * k
        let fontK = k == 1 ? font : VKSub.font(st, scale: k)
        let kern = CGFloat(st.n("letter_spacing", 0)) * k
        let lineH = F * 1.2, gap = CGFloat(st.n("line_spacing", 0)) * k
        let widths = L.widths.map { $0 * k }, lineW = L.lineW.map { $0 * k }, sp = L.space * k
        let hl = st.b("highlight_enabled", true) && st.b("karaoke_highlight", true)
        let hScale: CGFloat = st.b("highlight_scale_enabled", false) ? CGFloat(max(0.5, min(3, st.n("highlight_scale", 125) / 100))) : 1
        let push = st.b("highlight_push_apart", true)
        // 当前词放大时把同一行别的词推开
        func wScale(_ i: Int) -> CGFloat {
            var s: CGFloat = 1
            if i == act { s *= hScale }
            if wordPop && i == act && pop >= 0 {
                let lo = st.n("word_pop_random_pulse_min_scale", 0.6), hi = st.n("word_pop_random_pulse_max_scale", 1.18)
                let p = pop
                s *= CGFloat(p < 0.6 ? lo + (hi - lo) * VKSub.ease("ease_out", p / 0.6) : hi - (hi - 1) * VKSub.ease("ease_out", (p - 0.6) / 0.4))
            }
            return s
        }
        let effW: [CGFloat] = L.lines.map { l in l.reduce(0) { $0 + widths[$1] * (push ? wScale($1) : 1) } + sp * CGFloat(max(0, l.count - 1)) }
        let blockW = effW.max() ?? 0
        let blockH = CGFloat(L.lines.count) * lineH + CGFloat(max(0, L.lines.count - 1)) * gap
        let cx = Wc * CGFloat(st.n("pos_x", 0.5)), cyTop = Hc * CGFloat(st.n("pos_y", 0.5))   // 从上往下
        let va = st.s("valign", "middle")
        let top = va == "top" ? cyTop : va == "bottom" ? cyTop - blockH : cyTop - blockH / 2
        let align = st.s("text_align", "center")
        func lineX(_ li: Int) -> CGFloat {
            switch align {
            case "left": return cx - blockW / 2
            case "right": return cx + blockW / 2 - effW[li]
            default: return cx - effW[li] / 2
            }
        }
        // 每个词的位置（左上角坐标系）
        var rects = [CGRect](repeating: .zero, count: L.words.count)
        for (li, l) in L.lines.enumerated() {
            var x = lineX(li)
            let y = top + CGFloat(li) * (lineH + gap)
            for i in l { let w = widths[i] * (push ? wScale(i) : 1); rects[i] = CGRect(x: x, y: y, width: w, height: lineH); x += w + sp }
        }
        let padX = CGFloat(st.n("box_padding_x", 12)) * k, padY = CGFloat(st.n("box_padding_y", 8)) * k
        let bw = st.b("use_stroke", true) ? CGFloat(st.n("border_width", 3)) * k : 0
        let shBlur = CGFloat(st.n("shadow_blur", 4)) * k
        let glowR = CGFloat(st.n("glow_radius", 0)) * k
        let boxDX = CGFloat(st.n("box_offset_x", 0)) * k, boxDY = CGFloat(st.n("box_offset_y", 0)) * k
        let margin = max(padX, padY) + bw * 2 + shBlur * 2 + glowR * 3 + abs(boxDX) + abs(boxDY) + F * 0.6 + 40
        let area = CGRect(x: cx - blockW / 2 - margin, y: top - margin, width: blockW + margin * 2, height: blockH + margin * 2).integral
        guard area.width > 4, area.height > 4,
              let ctx = Overlay.context(Int(area.width), Int(area.height)) else { return nil }
        // 换成「左上角为原点、往下为正」，和网页 / VideoKit 一样好算
        ctx.translateBy(x: -area.minX, y: area.maxY - Hc)   // 先对齐到画面坐标（左下原点）
        func Y(_ yTop: CGFloat) -> CGFloat { Hc - yTop }       // 左上 y → 左下 y
        func R(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: Hc - r.maxY, width: r.width, height: r.height) }

        // 底框
        if let frac = boxFrac {
            // 每行一条底条（不连在一起），所有行的宽度接成一条进度，从第一行左边扫到最后一行右边
            ctx.setFillColor(hexColor(st.s("color_bg", "#000000"), Double(st.alpha("opacity_bg", 150))))
            let rad = CGFloat(st.n("box_radius", 0)) * k
            var slabs: [CGRect] = L.lines.indices.map { li in
                CGRect(x: lineX(li) - padX + boxDX, y: top + CGFloat(li) * (lineH + gap) - padY + boxDY, width: effW[li] + padX * 2, height: lineH + padY * 2)
            }
            // 上下两条挨得太近时各收一点，中间留一道缝
            let minGap = max(4, (F * 0.10).rounded()), minHalf = max(8, F * 0.35)
            if slabs.count > 1 {
                for i in 0..<(slabs.count - 1) where slabs[i + 1].minY - slabs[i].maxY < minGap {
                    let mid = (slabs[i].maxY + slabs[i + 1].minY) / 2
                    let b = max(slabs[i].minY + minHalf, mid - minGap / 2), t2 = min(slabs[i + 1].maxY - minHalf, mid + minGap / 2)
                    slabs[i].size.height = b - slabs[i].minY
                    slabs[i + 1] = CGRect(x: slabs[i + 1].minX, y: t2, width: slabs[i + 1].width, height: slabs[i + 1].maxY - t2)
                }
            }
            let total = slabs.reduce(0) { $0 + $1.width }
            var left = frac * total
            for r0 in slabs {
                let w = min(r0.width, left); left -= r0.width
                guard w > 0.5 else { break }
                let r = CGRect(x: r0.minX, y: r0.minY, width: w, height: r0.height)
                ctx.addPath(CGPath(roundedRect: R(r), cornerWidth: min(rad, r.height / 2, w / 2), cornerHeight: min(rad, r.height / 2, w / 2), transform: nil))
            }
            ctx.fillPath()
            guard let cg = ctx.makeImage() else { return nil }
            return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: area.minX, y: Hc - area.maxY))
        }
        if st.b("use_box", false) && !boxWipe {
            ctx.saveGState()
            ctx.setFillColor(hexColor(st.s("color_bg", "#000000"), Double(st.alpha("opacity_bg", 150))))
            let rad = CGFloat(st.n("box_radius", 8)) * k
            let path = CGMutablePath()
            if st.b("box_adaptive_width", false) || st.s("anim_in_type", "") == "box_wipe" {
                for (li, _) in L.lines.enumerated() {
                    let r = CGRect(x: lineX(li) - padX + boxDX, y: top + CGFloat(li) * (lineH + gap) - padY + boxDY, width: effW[li] + padX * 2, height: lineH + padY * 2)
                    path.addRoundedRect(in: R(r), cornerWidth: min(rad, r.height / 2), cornerHeight: min(rad, r.height / 2))
                }
            } else {
                let r = CGRect(x: cx - blockW / 2 - padX + boxDX, y: top - padY + boxDY, width: blockW + padX * 2, height: blockH + padY * 2)
                path.addRoundedRect(in: R(r), cornerWidth: min(rad, r.height / 2), cornerHeight: min(rad, r.height / 2))
            }
            ctx.addPath(path); ctx.fillPath(using: .winding)   // 多行连在一起时重叠处不会变深
            ctx.restoreGState()
        }
        // 当前词底框
        if st.b("dynamic_box", false), act >= 0, act < rects.count {
            let p = CGFloat(st.n("high_padding", 4)) * k, rad = CGFloat(st.n("dynamic_radius", 6)) * k
            let r = rects[act].insetBy(dx: -p, dy: -p)
            ctx.setFillColor(hexColor(st.s("color_high_bg", "#FFD700"), Double(st.alpha("opacity_high_bg", 0.3))))
            ctx.addPath(CGPath(roundedRect: R(r), cornerWidth: min(rad, r.height / 2), cornerHeight: min(rad, r.height / 2), transform: nil)); ctx.fillPath()
        }

        var asc: CGFloat = 0, desc: CGFloat = 0
        _ = CTLineGetTypographicBounds(VKSub.line("Hg", fontK, kern: kern), &asc, &desc, nil)
        let hide = st.b("hide_until_spoken", false) || wordPop
        let unread = wordPop ? 0 : CGFloat(max(0, min(1, st.n("unread_opacity", 0) / 100)))
        let inclPunct = st.b("highlight_include_punctuation", false)
        let textGrad = st.b("text_gradient_enabled", false) ? st.colors("text_gradient_colors") : []
        let highGrad = st.b("high_gradient_enabled", false) ? st.colors("high_gradient_colors") : []
        let textCol = hexColor(st.s("color_text", "#FFFFFF")), highCol = hexColor(st.s("color_high", "#FFD700"))
        let outline = hexColor(st.s("color_outline", "#000000"), Double(st.alpha("opacity_outline", 255)))
        let shadowCol = hexColor(st.s("color_shadow", "#000000"), Double(st.alpha("opacity_shadow", 150)))
        let shX = CGFloat(st.n("shadow_offset_x", 0)) * k, shY = CGFloat(st.n("shadow_offset_y", 2)) * k
        let hasShadow = shBlur > 0 || shX != 0 || shY != 0

        func wordAlpha(_ i: Int) -> CGFloat { (hide && (act < 0 || i > act)) ? unread : 1 }
        // 画一个词：pass 0 = 描边（带阴影），1 = 填色
        func drawWord(_ i: Int, pass: Int) {
            let a = wordAlpha(i)
            guard a > 0.001 else { return }
            let word = st.tx(L.words[i])
            let s = wScale(i)
            let r = rects[i]
            ctx.saveGState()
            ctx.setAlpha(a)
            // 放大：以词的中心为原点缩放
            let baseline = Y(r.minY + (lineH - (asc + desc)) / 2 + asc)
            let c = CGPoint(x: r.midX, y: baseline + (asc - desc) / 2)
            if s != 1 { ctx.translateBy(x: c.x, y: c.y); ctx.scaleBy(x: s, y: s); ctx.translateBy(x: -c.x, y: -c.y) }
            let ox = c.x - widths[i] / 2, oy = baseline
            let isAct = hl && i == act
            // 词尾标点要不要一起高亮
            var core = word, tail = ""
            if isAct && !inclPunct { while let ch = core.last, ",.!?;:…\"'”’)".contains(ch), core.count > 1 { tail = String(ch) + tail; core.removeLast() } }
            let pieces: [(String, Bool)] = tail.isEmpty ? [(word, isAct)] : [(core, true), (tail, false)]
            var x = ox
            for (txt, high) in pieces {
                let l = VKSub.line(txt, fontK, kern: kern)
                let pw = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
                if pass == 0 {
                    if bw > 0 {
                        ctx.setTextDrawingMode(.stroke); ctx.setLineWidth(bw * 2); ctx.setLineJoin(.round)
                        ctx.setStrokeColor(outline)
                        ctx.textPosition = CGPoint(x: x, y: oy); CTLineDraw(l, ctx)
                    }
                } else {
                    let grad = high ? highGrad : textGrad
                    if grad.count >= 2 {
                        ctx.saveGState()
                        ctx.setTextDrawingMode(.clip); ctx.textPosition = CGPoint(x: x, y: oy); CTLineDraw(l, ctx)
                        let lineScope = !high && st.s("text_gradient_scope", "line") == "line"
                        let gr: CGRect
                        if lineScope, let li = L.lines.firstIndex(where: { $0.contains(i) }) {
                            gr = R(CGRect(x: lineX(li), y: r.minY, width: effW[li], height: lineH))
                        } else { gr = CGRect(x: x, y: oy - desc, width: pw, height: asc + desc) }
                        let vertical = (high ? st.s("high_gradient_direction", "horizontal") : st.s("text_gradient_direction", "horizontal")) == "vertical"
                        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: grad as CFArray, locations: nil) {
                            ctx.drawLinearGradient(g, start: vertical ? CGPoint(x: gr.midX, y: gr.maxY) : CGPoint(x: gr.minX, y: gr.midY),
                                                   end: vertical ? CGPoint(x: gr.midX, y: gr.minY) : CGPoint(x: gr.maxX, y: gr.midY), options: [])
                        }
                        ctx.restoreGState()
                    } else {
                        ctx.setTextDrawingMode(.fill); ctx.setFillColor(high ? highCol : textCol)
                        ctx.textPosition = CGPoint(x: x, y: oy); CTLineDraw(l, ctx)
                    }
                }
                x += pw
            }
            ctx.restoreGState()
        }
        // 发光：先在字后面画一层模糊的光
        if glowR > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: glowR, color: hexColor(st.s("glow_color", "#FFFFFF"), Double(st.alpha("glow_opacity", 1))))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for i in L.words.indices { drawWord(i, pass: bw > 0 ? 0 : 1) }
            ctx.endTransparencyLayer()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for i in L.words.indices { drawWord(i, pass: bw > 0 ? 0 : 1) }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        // 先画全部描边（带阴影），再画全部填色：描边不会压到别的字上
        ctx.saveGState()
        if hasShadow { ctx.setShadow(offset: CGSize(width: shX, height: -shY), blur: shBlur, color: shadowCol) }
        if bw > 0 || hasShadow {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for i in L.words.indices { drawWord(i, pass: bw > 0 ? 0 : 1) }
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
        for i in L.words.indices { drawWord(i, pass: 1) }
        // 整句下划线（文字颜色）
        if st.b("underline_all", false) {
            ctx.setFillColor(textCol)
            for (li, l) in L.lines.enumerated() {
                guard let a0 = l.first, let a1 = l.last else { continue }
                let r0 = rects[a0], r1 = rects[a1]
                let u = CGRect(x: r0.minX, y: r0.minY + (lineH + asc + desc) / 2 + F * 0.05, width: r1.maxX - r0.minX, height: max(2, F * 0.06))
                _ = li
                ctx.fill(R(u))
            }
        }
        // 当前词下划线
        if st.b("use_underline", false), act >= 0, act < rects.count, wordAlpha(act) > 0 {
            let r = rects[act]
            let u = CGRect(x: r.minX, y: r.minY + (lineH + asc + desc) / 2 + F * 0.06, width: r.width, height: max(3, F * 0.08))
            ctx.setFillColor(hexColor(st.s("color_underline", "#FFD700")))
            ctx.addPath(CGPath(roundedRect: R(u), cornerWidth: u.height / 2, cornerHeight: u.height / 2, transform: nil)); ctx.fillPath()
        }
        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: area.minX, y: Hc - area.maxY))
    }
}
