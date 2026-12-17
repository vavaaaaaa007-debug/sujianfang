import AppKit
import AVFoundation
import CoreImage
import CoreText

// 成片引擎：按系列把通过的视频接起来（自动剪掉首尾气口、统一音量、逐条调色），
// 可选「人物全屏」或「风景背景 + 人物小窗」，叠加水印和字幕，导出 1080×1920 视频。
// 全部用系统自带的 AVFoundation + Core Image 完成，不依赖外部软件。

// MARK: 参数

struct ColorAdj: Codable, Equatable {
    var exposure = 0.0      // 曝光 EV（-2…2）
    var brightness = 0.0    // 亮度（-0.3…0.3）
    var contrast = 1.0      // 对比度（0.5…1.5）
    var saturation = 1.0    // 饱和度（0…2）
    var temperature = 0.0   // 色温偏移（-2000…2000，正 = 更暖）
    var tint = 0.0          // 色调（-50…50，正 = 偏品红）
    var isIdentity: Bool { self == ColorAdj() }
}

struct PipCfg: Codable {
    var shape = "ellipse"    // round（圆角矩形）/ rect / ellipse / circle / heart
    var cx = 0.70            // 小窗中心（占画面宽高的比例，从左上算）
    var cy = 0.26
    var width = 0.72         // 小窗宽度（占画面宽）
    var aspect = 1.0         // 高 / 宽；0 = 跟视频一样
    var radius = 0.12        // 圆角（占小窗短边）
    var feather = 0.10       // 边缘羽化（占小窗短边）
    var opacity = 1.0
    var zoom = 1.0           // 小窗里人物放大
    var offsetY = 0.0        // 小窗里人物上下移动（-0.5…0.5）
}

struct WMItem: Codable {
    var text = ""
    var pos = "tl"           // tl / tr / bl / br / top-bar / bottom-bar
    var size = 26.0
    var color = "#ffffff"
    var textOpacity = 1.0
    var bg = "#006894"
    var bgOpacity = 0.85
    var margin = 28.0
    var enabled = true
    var image: String? = nil     // 图片水印（PNG 等）：文件地址；有就画图片，不画文字
    var width: Double? = nil     // 图片宽度（1080 宽画面里的像素）
    var opacity: Double? = nil   // 图片不透明度
}

struct SubStyle: Codable {
    var name = "黄字紫框"
    var font = "RobotoCondensed-ExtraBold"
    var size = 104.0
    var color = "#ffea00"
    var strokeColor = "#000000"
    var strokeWidth = 5.0
    var boxEnabled = true
    var boxColor = "#5a00a3"
    var boxOpacity = 1.0
    var boxRadius = 25.0
    var padX = 11.0
    var padY = 20.0
    var posY = 0.71          // 字幕中心位置（从上往下占画面高）
    var wrapPercent = 0.82
    var maxLines = 2
    var lineSpacing = 24.0
    var uppercase = false
    var anim = "wipe"        // wipe（底框擦入）/ fade / none
    var animDur = 0.3
}

struct SubSeg: Codable { var start: Double; var end: Double; var text: String; var words: [SubWord] = []; var key: String? = nil; var part: String? = nil }

/// 额外轨道上的一个东西：叠加的视频 / 图片（type v）、音乐音效（type a）、文字（type t）
struct LayerItem: Codable {
    var type = "v"
    var kind = "video"        // video / image（type v 时）
    var url: String? = nil
    var track = 0             // 第几条轨道（越大越在上面）
    var start = 0.0           // 在成片里的开始时间
    var from = 0.0            // 从素材的第几秒开始用
    var len = 3.0             // 用多长
    var x = 0.5, y = 0.5      // 中心位置（占画面宽高，从左上算）
    var scale = 1.0           // 1 = 刚好铺满画面
    var opacity = 1.0
    var vol = 1.0
    var text = ""
    var font = "RobotoCondensed-ExtraBold"
    var size = 90.0
    var color = "#ffffff"
    var strokeColor = "#000000"
    var strokeWidth = 4.0
    var box = false
    var boxColor = "#000000"
    var boxOpacity = 0.6

    init() {}
    // 网页传来的可能缺字段，缺的用默认值
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? def }
        type = v(.type, type); kind = v(.kind, kind); url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil
        track = v(.track, track); start = v(.start, start); from = v(.from, from); len = v(.len, len)
        x = v(.x, x); y = v(.y, y); scale = v(.scale, scale); opacity = v(.opacity, opacity); vol = v(.vol, vol)
        text = v(.text, text); font = v(.font, font); size = v(.size, size); color = v(.color, color)
        strokeColor = v(.strokeColor, strokeColor); strokeWidth = v(.strokeWidth, strokeWidth)
        box = v(.box, box); boxColor = v(.boxColor, boxColor); boxOpacity = v(.boxOpacity, boxOpacity)
    }
}

/// 画面分区布局里的一个区：放哪条视频轨、形状、位置、取景、描边
struct LayoutRegion: Codable {
    var track = -1                 // -1 = 视频 V1（主轨）；其它 = 额外轨道的编号；-2 = 空着
    var shape = "rect"             // rect / square / round / circle / ellipse / triangle / diamond / pentagon / hexagon / star / trapezoid
    var x = 0.5, y = 0.5           // 画中画：中心（占画面宽高，从左上算）
    var size = 0.4                 // 画中画：宽度（占画面宽）
    var aspect = 1.0               // 画中画：高 / 宽
    var zoom = 1.0                 // 区里的画面放大
    var offX = 0.0, offY = 0.0     // 区里的画面左右 / 上下移动（-0.5…0.5）
    var stroke = 0.0               // 描边宽度（1080 宽画面里的像素）
    var strokeColor = "#ffffff"
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? def }
        track = v(.track, track); shape = v(.shape, shape); x = v(.x, x); y = v(.y, y); size = v(.size, size); aspect = v(.aspect, aspect)
        zoom = v(.zoom, zoom); offX = v(.offX, offX); offY = v(.offY, offY); stroke = v(.stroke, stroke); strokeColor = v(.strokeColor, strokeColor)
    }
}
/// 画面分区布局：上下分区 / 上二下一 / 上一下二 / 四等分 / 斜切分区 / 画中画（只用在全屏版）
struct LayoutCfg: Codable {
    var mode = "none"              // none / tb / t2b1 / t1b2 / quad / diag / pip
    var ratio = 0.5                // 分区比例（上面那块占多少）
    var angle = 0.0                // 斜切角度（度）
    var regions: [LayoutRegion] = []
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil ?? def }
        mode = v(.mode, mode); ratio = v(.ratio, ratio); angle = v(.angle, angle); regions = v(.regions, regions)
    }

    /// 每个区的形状（左上角为原点的坐标）
    func paths(_ W: CGFloat, _ H: CGFloat) -> [CGPath] {
        let r = CGFloat(min(0.9, max(0.1, ratio)))
        func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath { CGPath(rect: CGRect(x: x, y: y, width: w, height: h), transform: nil) }
        switch mode {
        case "tb": return [R(0, 0, W, H * r), R(0, H * r, W, H * (1 - r))]
        case "t2b1": return [R(0, 0, W / 2, H * r), R(W / 2, 0, W / 2, H * r), R(0, H * r, W, H * (1 - r))]
        case "t1b2": return [R(0, 0, W, H * r), R(0, H * r, W / 2, H * (1 - r)), R(W / 2, H * r, W / 2, H * (1 - r))]
        case "quad": return [R(0, 0, W / 2, H * r), R(W / 2, 0, W / 2, H * r), R(0, H * r, W / 2, H * (1 - r)), R(W / 2, H * r, W / 2, H * (1 - r))]
        case "diag":
            // 分割线过 (W/2, H·比例)，按角度倾斜；上面一块 / 下面一块
            let a = CGFloat(max(-60, min(60, angle))) * .pi / 180, cy = H * r, dy = tan(a) * W / 2
            let yl = cy + dy, yr = cy - dy
            let top = CGMutablePath(); top.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: W, y: 0), CGPoint(x: W, y: yr), CGPoint(x: 0, y: yl)]); top.closeSubpath()
            let bot = CGMutablePath(); bot.addLines(between: [CGPoint(x: 0, y: yl), CGPoint(x: W, y: yr), CGPoint(x: W, y: H), CGPoint(x: 0, y: H)]); bot.closeSubpath()
            return [top, bot]
        case "pip":
            var out: [CGPath] = [R(0, 0, W, H)]
            for g in regions.dropFirst() {
                let w = W * CGFloat(max(0.05, min(1.5, g.size)))
                let h = ["square", "circle"].contains(g.shape) ? w : w * CGFloat(max(0.2, min(4, g.aspect)))
                out.append(Self.shapePath(g.shape, CGRect(x: W * CGFloat(g.x) - w / 2, y: H * CGFloat(g.y) - h / 2, width: w, height: h)))
            }
            return out
        default: return []
        }
    }

    static func shapePath(_ shape: String, _ r: CGRect) -> CGPath {
        let p = CGMutablePath()
        func poly(_ n: Int, star: Bool = false) {
            let cnt = star ? n * 2 : n
            let pts: [CGPoint] = (0..<cnt).map { i in
                let ang = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(cnt), k: CGFloat = star && i % 2 == 1 ? 0.45 : 1
                return CGPoint(x: r.midX + cos(ang) * r.width / 2 * k, y: r.midY + sin(ang) * r.height / 2 * k)
            }
            p.addLines(between: pts); p.closeSubpath()
        }
        switch shape {
        case "round": let rad = min(r.width, r.height) * 0.14; p.addRoundedRect(in: r, cornerWidth: rad, cornerHeight: rad)
        case "circle", "ellipse": p.addEllipse(in: r)
        case "triangle": p.addLines(between: [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]); p.closeSubpath()
        case "diamond": p.addLines(between: [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]); p.closeSubpath()
        case "pentagon": poly(5)
        case "hexagon": poly(6)
        case "star": poly(5, star: true)
        case "trapezoid": p.addLines(between: [CGPoint(x: r.minX + r.width * 0.2, y: r.minY), CGPoint(x: r.maxX - r.width * 0.2, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]); p.closeSubpath()
        default: p.addRect(r)
        }
        return p
    }
}

struct MakeClip {
    let url: URL
    var start: Double
    var end: Double
    var color: ColorAdj
    var gain: Float = 1
    var manual: [(Double, Double)]? = nil  // 手动剪过的段落（刀片 / 拖动 / 波纹删除），优先于自动剪气口
    var ranges: [(Double, Double)] = []     // 最终保留的段落（原视频里的时间）
    var auto: (Double, Double) = (0, 0)
    var duration: Double = 0
    var peaks: [Float] = []
    var isImage = false                    // 主轨里插的图片
    var isGap = false                      // 删除后留下的空隙（黑屏）
    var series = ""                        // 属于哪个系列（所有系列放在一条时间线上时用）
    var pipShape: String? = nil            // 这条视频单独的小窗样式：用设置内容当名字（没单独设就用统一的）
    var pipRaw: [String: Any]? = nil       // 单独改过的那些小窗设置（其余跟统一的一样）
    var breaths: [(Double, Double)] = []   // 检查界面里标的气口（原视频时间），在这些地方切开
    var autoGaps: [(Double, Double)] = []  // 自动识别的说话中间的气口（只用来在时间线上标出来）
    var aadj: [(Double, Double, Double)] = []   // 取消链接后声音单独拉过的段：(这段画面的开头秒数, 声音开头差多少, 声音结尾差多少)
    func audioAdj(_ r0: Double) -> (Double, Double) { if let x = aadj.first(where: { abs($0.0 - r0) < 0.011 }) { return (x.1, x.2) }; return (0, 0) }
    var vol: Float = 1                     // 这条视频的音量（手动调的）
    var xf = ClipXF()                      // 缩放 / 位置，可以打关键帧
    var vm: String? = nil                  // 这个片段做成全屏还是小窗（full / pip）；没设就跟整条的 mode
}

/// 视频画面的缩放和位置：s = 缩放倍数，x / y = 往右 / 往下挪（占画面宽 / 高的比例）
/// 有关键帧就按关键帧算（时间是原视频里的秒数，剪掉前后不会错位），关键帧之间平滑过渡
struct ClipXF {
    var s = 1.0, x = 0.0, y = 0.0
    var kf: [(t: Double, s: Double, x: Double, y: Double)] = []
    var isIdentity: Bool { kf.isEmpty && abs(s - 1) < 0.0001 && abs(x) < 0.0001 && abs(y) < 0.0001 }
    func at(_ t: Double) -> (s: Double, x: Double, y: Double) {
        guard let f = kf.first, let l = kf.last else { return (s, x, y) }
        if t <= f.t { return (f.s, f.x, f.y) }
        if t >= l.t { return (l.s, l.x, l.y) }
        for i in 1..<kf.count where t < kf[i].t {
            let a = kf[i - 1], b = kf[i]
            var p = (t - a.t) / max(0.0001, b.t - a.t)
            p = p * p * (3 - 2 * p)   // 缓入缓出
            return (a.s + (b.s - a.s) * p, a.x + (b.x - a.x) * p, a.y + (b.y - a.y) * p)
        }
        return (l.s, l.x, l.y)
    }
    static func parse(_ v: Any?) -> ClipXF {
        var o = ClipXF()
        guard let d = v as? [String: Any] else { return o }
        func n(_ a: Any?, _ def: Double) -> Double { (a as? NSNumber)?.doubleValue ?? def }
        o.s = min(10, max(0.05, n(d["s"], 1))); o.x = n(d["x"], 0); o.y = n(d["y"], 0)
        o.kf = (d["kf"] as? [[String: Any]] ?? []).map { (n($0["t"], 0), min(10, max(0.05, n($0["s"], 1))), n($0["x"], 0), n($0["y"], 0)) }.sorted { $0.t < $1.t }
        return o
    }
}

final class MakeJob {
    var clips: [MakeClip] = []
    var mode = "full"                 // full / pip
    var bg: URL?
    var pip = PipCfg()
    var watermark: [WMItem] = []
    var subs: [SubSeg] = []
    var style: SubStyle?
    var size = CGSize(width: 1080, height: 1920)
    var mute = false                  // 音频轨隐藏 = 静音
    var order: [(Int, Double)]? = nil // 手动排过的片段顺序：[(第几条视频, 段落开始秒数)]，没排过就按文件名顺序
    var subEdits: [String: String] = [:]   // 手动改过的字幕：key = 开始时间（两位小数），"" = 删掉这屏
    var layers: [LayerItem] = []      // 额外轨道（叠加视频 / 图片、音乐音效、文字）
    var layout: LayoutCfg? = nil      // 画面分区布局（只用在全屏版）
    var combined = false              // 所有系列接在一条时间线上（导出时按系列拆开）
    var bgBy: [String: URL] = [:]     // 每个系列的背景视频
    var bgColor = ColorAdj()          // 背景视频的调色
    var bgColorBy: [String: ColorAdj] = [:]   // 每个系列背景的调色
    var bgFit: [Double] = [1, 0, 0]          // 背景的放大、左右、上下
    var bgFitBy: [String: [Double]] = [:]
    var subEditsBy: [String: [String: String]] = [:]   // 每个系列手动改过的字幕
    var subX: [String: Any] = [:]                       // 手动改过的字幕时间 / 新加的字幕：{times:{key:[开始,结束]}, adds:[{s,e,text}]}
    var subXBy: [String: [String: Any]] = [:]
    var script = ""                   // 用户贴的文案：有就用它的字，时间对到识别结果上
    var scriptBy: [String: String] = [:]   // 每个系列的文案
    var scripts: [String] = []        // 自动配对用：贴进来的所有文案，按内容挑最像的那段
    var scriptInfo: [String: Any]? = nil   // 这个系列配到了哪段文案、匹配度
    var scriptInfoBy: [String: [String: Any]] = [:]
    var vk: [String: Any]? = nil      // VideoKit 风格的字幕样式（有就用它画字幕）
    var fps: Int32 = 24
    var subsFull = true               // 全屏的片段加字幕
    var subsPip = true                // 溶图拼接的片段加字幕
    /// 这个片段是不是小窗（同一条时间线上可以有的片段小窗、有的全屏）
    func isPip(_ c: MakeClip) -> Bool { (c.vm ?? mode) == "pip" }
    var anyPip: Bool { clips.contains { !$0.isGap && isPip($0) } }
    var anyFull: Bool { clips.contains { !$0.isGap && !isPip($0) } }
}

// MARK: 工具

func hexColor(_ s: String, _ alpha: Double = 1) -> CGColor {
    var h = s.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("#") { h.removeFirst() }
    if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
    let v = UInt32(h.prefix(6), radix: 16) ?? 0xffffff
    return CGColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                   blue: CGFloat(v & 255) / 255, alpha: CGFloat(alpha))
}

enum Fonts {
    static var registered = false
    static func register() {
        guard !registered else { return }
        registered = true
        for u in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [] {
            CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil)
        }
    }
    static func font(_ name: String, _ size: CGFloat) -> CTFont {
        register()
        return CTFontCreateWithName(name as CFString, size, nil)
    }
}

// MARK: 气口检测 & 音量

/// 按用户自己的剪辑习惯自动剪（2026-11-29 那批 200 条起步，2026-12-05 用 630 条手剪的视频重新校准）：
/// 1. 「说话」= 比这条最响处小不到 22 分贝（找结尾时放宽到 24 分贝），并且 0.1 秒里至少 0.06 秒都这么响；
///    更小的呼吸声、底噪、句尾拖出来的轻声、开头结尾零点几秒的「咔哒」杂音都不算说话，会一起剪掉
/// 2. 开头：第一句话前留 0.14 秒
/// 3. 结尾：最后一个字后留 0.11 秒
/// 4. 中间停顿 ≥ 0.6 秒：切开，前一个字后留 0.08 秒、后一个字前留 0.12 秒；不到 0.6 秒的停顿不动
///    （剪不剪由用户定：校准时发现停顿剪不剪和长短、句号逗号、响度都关系不大，各批习惯也不一样）
/// 5. 词尾辅音：最后一个字后面 0.2 秒内还冒出来的一小段声音（比如 t、s 的尾音）算这个字的，结尾留到它后面；开头同理（2026-12-05 13-3 结尾被切掉尾音后加的）
/// 6. 说错 / 重复的字不会自动剪（校准的 630 条里几乎没有，对照文案也没找到）
enum HabitCut {
    static let startDB: Float = 22, endDB: Float = 24
    static let lead = 0.14, tail = 0.11
    // 停顿满 0.4 秒就切（2026-12-05 起用户剪得更紧：9-2、10-1 里 0.44～0.51 秒的停顿都手动切了）
    static let pause = 0.40, keepAfter = 0.08, keepBefore = 0.12
    static let blip = 2   // 停顿中间冒高的 1～2 帧（底噪、气声）不算说话，不把停顿拆开
    static let reach = 0.20   // 说完后这么短的时间里还有声音，算同一个字（词尾辅音），结尾留到它后面
    static let headReach = 0.15   // 开头往前接的总长度上限
    // 气音（s、sh、f 这类）：声音小但几乎全是高频，按音量会被当成没声音。紧跟着说话的一串气音也算这个字
    static let sibRatio: Float = 1.0, sibDB: Float = 34, sibFloor: Float = 10, sibPad = 0.04
    // 吸气：0.3 秒以上的短停顿里有一口明显的吸气声（偏高频的气声，连续 0.1 秒以上），也算气口切开
    static let shortPause = 0.30, inhaleRatio: Float = 0.7, inhaleDB: Float = 50, inhaleLen = 0.10
    static let step = 0.01

    static func levels(_ url: URL) -> (db: [Float], hf: [Float], dur: Double)? {
        let asset = AVURLAsset(url: url)
        let dur = CMTimeGetSeconds(asset.duration)
        guard dur.isFinite, let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 16000])
        reader.add(out); reader.startReading()
        let win = 160   // 10ms
        var db: [Float] = [], hf: [Float] = []; var acc: Float = 0, dacc: Float = 0, prev: Float = 0, n = 0
        while let sb = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
            var len = 0; var ptr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
            guard let p = ptr else { continue }
            p.withMemoryRebound(to: Float.self, capacity: len / 4) { f in
                for i in 0..<(len / 4) { let v = f[i], d = v - prev; prev = v; acc += v * v; dacc += d * d; n += 1
                    if n == win { db.append(20 * log10(max(sqrt(acc / Float(win)), 1e-6))); hf.append(dacc / max(acc, 1e-12)); acc = 0; dacc = 0; n = 0 } }
            }
        }
        return db.isEmpty ? nil : (db, hf, dur)
    }

    /// 返回要保留的段落（原视频里的秒数）；没声音 / 读不到就返回 nil（不动）
    static func ranges(_ url: URL) -> [(Double, Double)]? {
        guard let (db, hf, dur) = levels(url), let pk = db.max() else { return nil }
        let n = db.count
        let onS = db.map { $0 > pk - startDB }, onE = db.map { $0 > pk - endDB }
        let floor = db.sorted()[n / 10]
        let sib = (0..<n).map { hf[$0] >= sibRatio && db[$0] > pk - sibDB && db[$0] > floor + sibFloor }
        let inh = (0..<n).map { hf[$0] >= inhaleRatio && db[$0] > pk - inhaleDB && !onS[$0] }
        func hasInhale(_ i: Int, _ z: Int) -> Bool {
            var run = 0
            for q in i..<z { run = inh[q] ? run + 1 : 0; if Double(run) * step >= inhaleLen { return true } }
            return false
        }
        let reachN = Int(HabitCut.reach / step)
        /// 从第 i 帧往后：reach 内开始的一串气音，返回气音结束的帧；没有就 nil
        func sibAfter(_ i: Int) -> Int? {
            guard var k = (i..<min(n, i + reachN)).first(where: { sib[$0] }) else { return nil }
            while k < n && sib[k] { k += 1 }; return k
        }
        /// 从第 i 帧往前：reach 内结束的一串气音，返回气音开始的帧；没有就 nil
        func sibBefore(_ i: Int) -> Int? {
            guard var k = stride(from: i - 1, through: max(0, i - reachN), by: -1).first(where: { sib[$0] }) else { return nil }
            while k > 0 && sib[k - 1] { k -= 1 }; return k
        }
        func firstRun(_ on: [Bool]) -> Int? {
            guard on.count >= 10 else { return nil }
            var c = on[0..<10].filter { $0 }.count
            for i in 0...(on.count - 10) {
                if i > 0 { c += (on[i + 9] ? 1 : 0) - (on[i - 1] ? 1 : 0) }
                if c >= 6 { var k = i; while k < on.count - 1 && !on[k] { k += 1 }; return k }
            }
            return nil
        }
        guard var a = firstRun(onS), let rb = firstRun(Array(onE.reversed())) else { return nil }
        var e = n - rb
        // 尾音 / 起音：说完后 0.2 秒内还有一小段声音（词尾的辅音、拖出的气声），算这个字的一部分，不能剪掉；开头同理
        let reach = Int(HabitCut.reach / step)
        while let j = (e..<min(n, e + reach)).last(where: { onE[$0] }) { e = j + 1 }
        // 开头往前接最多 0.15 秒：开口前一长段低沉的气声里偶尔冒高一两帧，不能一跳一跳接到最前面（9-2 开头的吸气）
        let a0 = a, headCap = Int(HabitCut.headReach / step)
        while let j = (max(0, a - reach, a0 - headCap)..<a).first(where: { onS[$0] }) { a = j }
        guard e > a else { return nil }
        // 气音只会让保留的范围变长，不会变短
        var s0 = max(0, Double(a) * step - lead), e0 = min(dur, Double(e) * step + tail)
        if let k = sibBefore(a) { s0 = max(0, min(s0, Double(k) * step - sibPad)) }
        if let k = sibAfter(e) { e0 = min(dur, max(e0, Double(k) * step + sibPad)) }
        // 停顿里冒高的 1～2 帧当没声音（只在开口和收尾之间）
        var on = onS
        do { var i = a
            while i < e {
                if !on[i] { i += 1; continue }
                var z = i; while z < e && on[z] { z += 1 }
                if z - i <= blip && i > a && z < e { for q in i..<z { on[q] = false } }
                i = z } }
        var out: [(Double, Double)] = []
        var cur = s0, i = a
        while i < e {
            if on[i] { i += 1; continue }
            var z = i; while z < e && !on[z] { z += 1 }
            let gap = Double(z - i) * step
            if gap >= pause || (gap >= shortPause && hasInhale(i, z)) {
                var x0 = Double(i) * step + keepAfter, x1 = Double(z) * step - keepBefore
                let k1 = sibAfter(i), k0 = sibBefore(z)
                if let k = k1 { x0 = max(x0, Double(k) * step + sibPad) }
                if let k = k0 { x1 = min(x1, Double(k) * step - sibPad) }
                if x1 - x0 < 0.05 { x0 = Double(i) * step + keepAfter; x1 = Double(z) * step - keepBefore }
                out.append((cur, x0)); cur = x1
            }
            i = z
        }
        out.append((cur, e0))
        // 开头、结尾的黑帧剪掉（有的视频第 0～1 帧或最后几帧是黑的）
        let bk = BlackEdge.find(url)
        if let f = out.first, f.0 < bk.head { out[0].0 = bk.head }
        if let t = bk.tail, let l = out.last, l.1 > t { out[out.count - 1].1 = t }
        let r = out.filter { $0.1 - $0.0 >= 0.08 }
        return r.isEmpty ? nil : r.map { ((($0.0) * 1000).rounded() / 1000, (($0.1) * 1000).rounded() / 1000) }
    }
}

/// 视频开头、结尾的黑帧：开头连续黑到第几秒（没有就是 0），结尾从第几秒开始一直黑到最后（没有就是 nil）
enum BlackEdge {
    static let window = 0.6      // 只看开头、结尾这么长
    static var cache: [String: (head: Double, tail: Double?)] = [:]
    static let lock = NSLock()

    static func find(_ url: URL) -> (head: Double, tail: Double?) {
        let mt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        let key = url.path + "|\(mt)"
        lock.lock(); if let r = cache[key] { lock.unlock(); return r }; lock.unlock()
        let asset = AVURLAsset(url: url)
        let dur = CMTimeGetSeconds(asset.duration)
        var res: (head: Double, tail: Double?) = (0, nil)
        if dur.isFinite, dur > window * 3, let vt = asset.tracks(withMediaType: .video).first {
            let fd = vt.minFrameDuration.seconds > 0 ? vt.minFrameDuration.seconds : 1 / 30
            let head = frames(asset, vt, from: 0, to: window)
            // 开头：从第一帧起连续是黑的，剪到第一帧不黑的地方
            if let i = head.firstIndex(where: { !$0.black }), i > 0 { res.head = head[i].t }
            let tail = frames(asset, vt, from: dur - window, to: dur)
            // 结尾：最后一帧是黑的，从最后一帧不黑的后面开始剪
            if let last = tail.last, last.black, let j = tail.lastIndex(where: { !$0.black }) { res.tail = min(dur, tail[j].t + fd) }
        }
        lock.lock(); cache[key] = res; lock.unlock()
        return res
    }

    /// 读一段时间里的每一帧，判断是不是黑的：抽样的像素 98% 以上都很暗（亮度 < 24/255）
    static func frames(_ asset: AVAsset, _ vt: AVAssetTrack, from: Double, to: Double) -> [(t: Double, black: Bool)] {
        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from), preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: vt, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return [] }
        reader.add(out); reader.startReading()
        var r: [(t: Double, black: Bool)] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pb) else { continue }
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
            let p = base.assumingMemoryBound(to: UInt8.self)
            var dark = 0, tot = 0
            for y in stride(from: 0, to: h, by: 8) {
                for x in stride(from: 0, to: w, by: 8) {
                    let o = y * bpr + x * 4
                    let l = (Int(p[o + 2]) * 54 + Int(p[o + 1]) * 183 + Int(p[o]) * 19) >> 8
                    if l < 24 { dark += 1 }; tot += 1
                }
            }
            r.append((t, tot > 0 && dark * 100 >= tot * 98))
        }
        return r
    }
}

enum AudioScan {
    struct Result { let start: Double; let end: Double; let rms: Float; let duration: Double; var peaks: [Float] = []; var gaps: [(Double, Double)] = [] }
    static let pause = 0.60   // 说话中间停顿超过这么久才算气口
    static let pad = 0.15     // 每处气口前后各留这么多，保留自然呼吸、不吞字
    static var cache: [String: Result] = [:]
    static let lock = NSLock()

    /// 找出有声音的范围：开头第一次出声前、结尾最后一次出声后的静音剪掉（保留一点余量）
    static func scan(_ url: URL) -> Result {
        let mt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        let key = url.path + "|\(mt)"
        lock.lock(); if let r = cache[key] { lock.unlock(); return r }; lock.unlock()
        let asset = AVURLAsset(url: url)
        let dur = CMTimeGetSeconds(asset.duration)
        var result = Result(start: 0, end: dur.isFinite ? dur : 0, rms: 0, duration: dur.isFinite ? dur : 0)
        if let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) {
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 16000])
            reader.add(out)
            reader.startReading()
            let win = 320   // 20ms @16k
            var levels: [Float] = []
            var acc: Float = 0, n = 0
            var total: Double = 0, totalN = 0
            while let sb = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(sb) {
                var len = 0; var ptr: UnsafeMutablePointer<Int8>?
                CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
                guard let p = ptr else { continue }
                let count = len / 4
                p.withMemoryRebound(to: Float.self, capacity: count) { f in
                    for i in 0..<count {
                        let s = f[i]; acc += s * s; n += 1
                        if n == win { levels.append(sqrt(acc / Float(win))); acc = 0; n = 0 }
                    }
                }
            }
            if !levels.isEmpty {
                let db = levels.map { 20 * log10(max($0, 1e-6)) }
                // 波形：每 40ms 一个点，按分贝换成 0…1
                var pk: [Float] = []
                var i = 0
                while i < db.count { let m = db[i..<min(i + 2, db.count)].max() ?? -60; pk.append(max(0, min(1, (m + 54) / 54))); i += 2 }
                result.peaks = pk
                let peak = db.max() ?? -60
                let thr = max(peak - 32, -48)
                if let first = db.firstIndex(where: { $0 > thr }), let last = db.lastIndex(where: { $0 > thr }) {
                    let s = max(0, Double(first) * 0.02 - pad)
                    let e = min(result.duration, Double(last + 1) * 0.02 + pad)
                    // 中间的停顿：连续安静超过 0.60 秒，前后各留 0.15 秒，剩下的就是气口
                    var gaps: [(Double, Double)] = []
                    var q = first
                    while q <= last {
                        if db[q] > thr { q += 1; continue }
                        var z = q; while z <= last && db[z] <= thr { z += 1 }
                        let a = Double(q) * 0.02, b = Double(z) * 0.02
                        if b - a >= pause { gaps.append((a + pad, b - pad)) }
                        q = z
                    }
                    for i in first...last where db[i] > thr { total += Double(levels[i] * levels[i]); totalN += 1 }
                    let rms = totalN > 0 ? Float(sqrt(total / Double(totalN))) : 0
                    if e - s > 0.5 { result = Result(start: s, end: e, rms: rms, duration: result.duration, peaks: result.peaks, gaps: gaps) }
                    else { result = Result(start: 0, end: result.duration, rms: rms, duration: result.duration, peaks: result.peaks) }
                }
            }
        }
        // 气口按用户自己的剪辑习惯来标（开头、结尾、中间长停顿的位置，见 HabitCut）
        if let r = HabitCut.ranges(url), let f = r.first, let l = r.last, l.1 - f.0 > 0.5 {
            result = Result(start: f.0, end: l.1, rms: result.rms, duration: result.duration, peaks: result.peaks,
                            gaps: zip(r, r.dropFirst()).map { ($0.1, $1.0) })
        } else {
            // 没按习惯剪（比如没声音）：开头、结尾的黑帧也剪掉
            let bk = BlackEdge.find(url)
            if bk.head > result.start || (bk.tail ?? .infinity) < result.end {
                result = Result(start: max(result.start, bk.head), end: min(result.end, bk.tail ?? result.end), rms: result.rms, duration: result.duration, peaks: result.peaks, gaps: result.gaps)
            }
        }
        lock.lock(); cache[key] = result; lock.unlock()
        return result
    }
}

// MARK: 叠加层（水印、字幕）预先画成图片

enum Overlay {
    static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func line(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
        return CTLineCreateWithAttributedString(attr)
    }

    static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

    /// 水印：整张画面大小的透明图
    static func watermark(_ items: [WMItem], size: CGSize) -> CIImage? {
        let on = items.filter { $0.enabled && ($0.image != nil || !$0.text.trimmingCharacters(in: .whitespaces).isEmpty) }
        guard !on.isEmpty, let ctx = context(Int(size.width), Int(size.height)) else { return nil }
        let W = size.width, H = size.height
        for it in on {
            // 图片水印：按宽度等比缩放，放在选的位置
            if let s = it.image {
                guard let u = URL(string: s), let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                      let img = CGImageSourceCreateImageAtIndex(src, 0, nil), img.width > 0 else { continue }
                let w = CGFloat(it.width ?? 200) * W / 1080, h = w * CGFloat(img.height) / CGFloat(img.width)
                let m = CGFloat(it.margin)
                var r: CGRect
                switch it.pos {
                case "top-bar": r = CGRect(x: (W - w) / 2, y: H - h - m, width: w, height: h)
                case "bottom-bar": r = CGRect(x: (W - w) / 2, y: m, width: w, height: h)
                case "tr": r = CGRect(x: W - w - m, y: H - h - m, width: w, height: h)
                case "bl": r = CGRect(x: m, y: m, width: w, height: h)
                case "br": r = CGRect(x: W - w - m, y: m, width: w, height: h)
                case "center": r = CGRect(x: (W - w) / 2, y: (H - h) / 2, width: w, height: h)
                default: r = CGRect(x: m, y: H - h - m, width: w, height: h)
                }
                ctx.saveGState(); ctx.setAlpha(CGFloat(it.opacity ?? 1)); ctx.interpolationQuality = .high
                ctx.draw(img, in: r); ctx.restoreGState()
                continue
            }
            let font = Fonts.font("Helvetica-Bold", CGFloat(it.size))
            let l = line(it.text, font: font, color: hexColor(it.color, it.textOpacity))
            var asc: CGFloat = 0, desc: CGFloat = 0
            let tw = CGFloat(CTLineGetTypographicBounds(l, &asc, &desc, nil))
            let th = asc + desc
            let padX = CGFloat(it.size) * 0.55, padY = CGFloat(it.size) * 0.38
            let m = CGFloat(it.margin)
            var box: CGRect
            switch it.pos {
            case "top-bar": box = CGRect(x: 0, y: H - th - padY * 2 - m, width: W, height: th + padY * 2)
            case "bottom-bar": box = CGRect(x: 0, y: m, width: W, height: th + padY * 2)
            case "tr": box = CGRect(x: W - tw - padX * 2 - m, y: H - th - padY * 2 - m, width: tw + padX * 2, height: th + padY * 2)
            case "bl": box = CGRect(x: m, y: m, width: tw + padX * 2, height: th + padY * 2)
            case "br": box = CGRect(x: W - tw - padX * 2 - m, y: m, width: tw + padX * 2, height: th + padY * 2)
            default: box = CGRect(x: m, y: H - th - padY * 2 - m, width: tw + padX * 2, height: th + padY * 2)
            }
            if it.bgOpacity > 0 {
                ctx.setFillColor(hexColor(it.bg, it.bgOpacity))
                let r = it.pos.hasSuffix("bar") ? 0 : min(box.height * 0.35, 14)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.fillPath()
            }
            let tx = it.pos.hasSuffix("bar") ? (W - tw) / 2 : box.minX + padX
            ctx.textPosition = CGPoint(x: tx, y: box.minY + padY + desc)
            CTLineDraw(l, ctx)
        }
        guard let img = ctx.makeImage() else { return nil }
        return CIImage(cgImage: img)
    }

    /// 按字幕宽度把一句话折成最多 maxLines 行；放不下就拆成几屏
    static func layout(_ text: String, style: SubStyle, width: CGFloat) -> [[String]] {
        let font = Fonts.font(style.font, CGFloat(style.size))
        let words = (style.uppercase ? text.uppercased() : text).split(separator: " ").map(String.init)
        var lines: [String] = []
        var cur = ""
        for w in words {
            let t = cur.isEmpty ? w : cur + " " + w
            if !cur.isEmpty && self.width(line(t, font: font, color: hexColor("#fff"))) + CGFloat(style.padX * 2) > width {
                lines.append(cur); cur = w
            } else { cur = t }
        }
        if !cur.isEmpty { lines.append(cur) }
        var pages: [[String]] = []
        var i = 0
        while i < lines.count { pages.append(Array(lines[i..<min(i + max(1, style.maxLines), lines.count)])); i += max(1, style.maxLines) }
        return pages
    }

    /// 一屏字幕画成图片（只含文字区域，位置由合成时决定）
    static func subtitle(_ lines: [String], style: SubStyle) -> CGImage? {
        let font = Fonts.font(style.font, CGFloat(style.size))
        let fill = hexColor(style.color)
        let ls = lines.map { line(style.uppercase ? $0.uppercased() : $0, font: font, color: fill) }
        var asc: CGFloat = 0, desc: CGFloat = 0
        _ = CTLineGetTypographicBounds(ls.first ?? line(" ", font: font, color: fill), &asc, &desc, nil)
        let th = asc + desc
        let padX = CGFloat(style.padX), padY = CGFloat(style.padY)
        let boxH = th + padY * 2
        let gap = CGFloat(style.lineSpacing) - padY * 2 < 0 ? CGFloat(style.lineSpacing) * 0.3 : CGFloat(style.lineSpacing) - padY
        let widths = ls.map { width($0) }
        let stroke = CGFloat(style.strokeWidth)
        let W = Int((widths.max() ?? 0) + padX * 2 + stroke * 2 + 4)
        let H = Int(CGFloat(ls.count) * boxH + CGFloat(max(0, ls.count - 1)) * gap + stroke * 2 + 4)
        guard W > 4, H > 4, let ctx = context(W, H) else { return nil }
        for (i, l) in ls.enumerated() {
            let lw = widths[i]
            let y = CGFloat(H) - CGFloat(i + 1) * boxH - CGFloat(i) * gap - stroke - 2
            let box = CGRect(x: (CGFloat(W) - lw - padX * 2) / 2, y: y, width: lw + padX * 2, height: boxH)
            if style.boxEnabled {
                ctx.setFillColor(hexColor(style.boxColor, style.boxOpacity))
                let r = min(CGFloat(style.boxRadius), boxH / 2)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.fillPath()
            }
            let pos = CGPoint(x: box.minX + padX, y: box.minY + padY + desc)
            if stroke > 0 {
                ctx.saveGState()
                ctx.setTextDrawingMode(.stroke)
                ctx.setLineWidth(stroke * 2)
                ctx.setLineJoin(.round)
                ctx.setStrokeColor(hexColor(style.strokeColor))
                let sl = line(style.uppercase ? lines[i].uppercased() : lines[i], font: font, color: hexColor(style.strokeColor))
                ctx.textPosition = pos
                CTLineDraw(sl, ctx)
                ctx.restoreGState()
            }
            ctx.setTextDrawingMode(.fill)
            ctx.textPosition = pos
            CTLineDraw(l, ctx)
        }
        return ctx.makeImage()
    }

    /// 小窗形状遮罩（白 = 显示），带羽化
    static func pipMask(_ cfg: PipCfg, rect: CGRect, canvas: CGSize) -> CIImage {
        let short = min(rect.width, rect.height)
        let feather = CGFloat(cfg.feather) * short
        let inset = rect.insetBy(dx: feather * 0.9, dy: feather * 0.9)
        guard let ctx = context(Int(canvas.width), Int(canvas.height)) else { return CIImage.empty() }
        ctx.setFillColor(CGColor(gray: 1, alpha: CGFloat(cfg.opacity)))
        let path: CGPath
        switch cfg.shape {
        case "rect": path = CGPath(rect: inset, transform: nil)
        case "ellipse": path = CGPath(ellipseIn: inset, transform: nil)
        case "circle":
            let s = min(inset.width, inset.height)
            path = CGPath(ellipseIn: CGRect(x: inset.midX - s / 2, y: inset.midY - s / 2, width: s, height: s), transform: nil)
        case "heart":
            let p = CGMutablePath(), r = inset
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addCurve(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.68),
                       control1: CGPoint(x: r.midX - r.width * 0.12, y: r.minY + r.height * 0.18),
                       control2: CGPoint(x: r.minX, y: r.minY + r.height * 0.40))
            p.addCurve(to: CGPoint(x: r.midX, y: r.minY + r.height * 0.80),
                       control1: CGPoint(x: r.minX, y: r.maxY + r.height * 0.02),
                       control2: CGPoint(x: r.midX - r.width * 0.05, y: r.maxY))
            p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.68),
                       control1: CGPoint(x: r.midX + r.width * 0.05, y: r.maxY),
                       control2: CGPoint(x: r.maxX, y: r.maxY + r.height * 0.02))
            p.addCurve(to: CGPoint(x: r.midX, y: r.minY),
                       control1: CGPoint(x: r.maxX, y: r.minY + r.height * 0.40),
                       control2: CGPoint(x: r.midX + r.width * 0.12, y: r.minY + r.height * 0.18))
            path = p
        default:
            let rr = min(CGFloat(cfg.radius) * short, min(inset.width, inset.height) / 2)
            path = CGPath(roundedRect: inset, cornerWidth: rr, cornerHeight: rr, transform: nil)
        }
        ctx.addPath(path); ctx.fillPath()
        guard let img = ctx.makeImage() else { return CIImage.empty() }
        var m = CIImage(cgImage: img)
        if feather > 0.5 {
            m = m.clampedToExtent().applyingGaussianBlur(sigma: Double(feather / 2.2))
                .cropped(to: CGRect(origin: .zero, size: canvas))
        }
        return m
    }
}

// MARK: 合成器（每一帧怎么画）

final class MakeInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let fgTrack: CMPersistentTrackID
    let bgTrack: CMPersistentTrackID
    let fgTransform: CGAffineTransform
    let bgTransform: CGAffineTransform
    let color: ColorAdj
    var bgColor = ColorAdj()   // 背景视频的调色
    var bgFit: [Double] = [1, 0, 0]
    var pipShape: String? = nil   // 这一段单独的小窗形状
    var pip = false               // 这一段是小窗（后面衬背景）还是全屏
    var xf = ClipXF()             // 这一段的缩放 / 位置
    var srcOff = 0.0              // 成片时间 + srcOff = 原视频时间（算关键帧用）
    let shared: MakeShared
    let fgImage: CIImage?     // 主轨这一段是图片

    init(range: CMTimeRange, fg: CMPersistentTrackID, bg: CMPersistentTrackID, fgT: CGAffineTransform, bgT: CGAffineTransform,
         color: ColorAdj, shared: MakeShared, image: CIImage? = nil, extra: [CMPersistentTrackID] = []) {
        timeRange = range; fgTrack = image == nil ? fg : kCMPersistentTrackID_Invalid; bgTrack = bg; fgTransform = fgT; bgTransform = bgT
        self.color = color; self.shared = shared; fgImage = image
        var ids: [NSNumber] = []
        if image == nil { ids.append(NSNumber(value: fg)) }
        if bg != kCMPersistentTrackID_Invalid { ids.append(NSNumber(value: bg)) }
        ids += extra.map { NSNumber(value: $0) }
        requiredSourceTrackIDs = ids
    }
}

/// 一次合成里所有帧共用的东西
final class MakeShared {
    let job: MakeJob
    var watermark: CIImage?
    var subImages: [(start: Double, end: Double, image: CIImage)] = []
    var pipMask: CIImage?
    var pipRect: CGRect = .zero
    var pipByShape: [String: (rect: CGRect, mask: CIImage, cfg: PipCfg)] = [:]   // 单条视频单独设的小窗样式
    var vk: VKRenderer?
    /// 叠加层：视频（trackID）/ 图片（image）/ 文字（image，已画好）
    struct Layer { let item: LayerItem; let end: Double; var trackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid; var transform: CGAffineTransform = .identity; var image: CIImage? = nil }
    var layers: [Layer] = []
    var texts: [Layer] = []
    /// 分区布局：每个区的范围（Core Image 坐标）、蒙版、描边图
    struct Region { let cfg: LayoutRegion; let rect: CGRect; let mask: CIImage; let stroke: CIImage? }
    var regions: [Region] = []
    var regionTracks = Set<Int>()
    static func loadImage(_ u: URL) -> CIImage? { CIImage(contentsOf: u, options: [.applyOrientationProperty: true]) }
    init(job: MakeJob) {
        self.job = job
        let size = job.size
        watermark = Overlay.watermark(job.watermark, size: size)
        if job.style != nil, let v = job.vk { vk = VKRenderer(style: v, size: size) }
        else if let st = job.style {
            for s in job.subs {
                if let cg = Overlay.subtitle(s.text.components(separatedBy: "\n"), style: st) {
                    subImages.append((s.start, s.end, CIImage(cgImage: cg)))
                }
            }
        }
        if job.anyFull, let L = job.layout, L.mode != "none" {
            let W = size.width, H = size.height, k = W / 1080
            for (i, path) in L.paths(W, H).enumerated() {
                let cfg = i < L.regions.count ? L.regions[i] : { var g = LayoutRegion(); g.track = i == 0 ? -1 : -2; return g }()
                guard let ctx = Overlay.context(Int(W), Int(H)) else { continue }
                ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)   // 左上角为原点
                ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.addPath(path); ctx.fillPath()
                guard let mcg = ctx.makeImage() else { continue }
                var stroke: CIImage? = nil
                if cfg.stroke > 0.1, let sc = Overlay.context(Int(W), Int(H)) {
                    sc.translateBy(x: 0, y: H); sc.scaleBy(x: 1, y: -1)
                    sc.addPath(path); sc.clip()                           // 描边画在区的里面，不会盖到旁边
                    sc.addPath(path); sc.setStrokeColor(hexColor(cfg.strokeColor)); sc.setLineWidth(CGFloat(cfg.stroke) * k * 2); sc.setLineJoin(.round); sc.strokePath()
                    if let scg = sc.makeImage() { stroke = CIImage(cgImage: scg) }
                }
                let b = path.boundingBox
                regions.append(Region(cfg: cfg, rect: CGRect(x: b.minX, y: H - b.maxY, width: b.width, height: b.height), mask: CIImage(cgImage: mcg), stroke: stroke))
                if cfg.track >= 0 { regionTracks.insert(cfg.track) }
            }
        }
        if job.anyPip {
            func geo(_ cfg: PipCfg) -> (CGRect, CIImage) {
                let shape = cfg.shape
                let w = size.width * CGFloat(cfg.width)
                let aspect = cfg.aspect > 0 ? CGFloat(cfg.aspect) : 16.0 / 9.0
                let h = shape == "circle" ? w : w * aspect
                // Core Image 坐标从左下算
                let r = CGRect(x: size.width * CGFloat(cfg.cx) - w / 2, y: size.height * (1 - CGFloat(cfg.cy)) - h / 2, width: w, height: h)
                return (r, Overlay.pipMask(cfg, rect: r, canvas: size))
            }
            let g = geo(job.pip); pipRect = g.0; pipMask = g.1
            // 单独设过小窗样式的视频：统一设置 + 它改过的那几项
            var base: [String: Any] = [:]
            if let d = try? JSONEncoder().encode(job.pip), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { base = o }
            for c in job.clips {
                guard let k = c.pipShape, pipByShape[k] == nil, let raw = c.pipRaw else { continue }
                let m = base.merging(raw) { _, b in b }
                guard let d = try? JSONSerialization.data(withJSONObject: m), let cfg = try? JSONDecoder().decode(PipCfg.self, from: d) else { continue }
                let x = geo(cfg); pipByShape[k] = (x.0, x.1, cfg)
            }
        }
    }
}

final class MakeCompositor: NSObject, AVVideoCompositing {
    static let ciContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               .cacheIntermediates: false])
    let sourcePixelBufferAttributes: [String: Any]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                       kCVPixelBufferMetalCompatibilityKey as String: true]
    let requiredPixelBufferAttributesForRenderContext: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                        kCVPixelBufferMetalCompatibilityKey as String: true]
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ req: AVAsynchronousVideoCompositionRequest) {
        guard let ins = req.videoCompositionInstruction as? MakeInstruction,
              let out = req.renderContext.newPixelBuffer() else {
            req.finish(with: NSError(domain: "make", code: 1)); return
        }
        let job = ins.shared.job
        let canvas = CGRect(origin: .zero, size: job.size)
        let t = CMTimeGetSeconds(req.compositionTime)
        var image = CIImage(color: .black).cropped(to: canvas)

        var fgFrame: CIImage? = ins.fgImage
        if fgFrame == nil, ins.fgTrack != kCMPersistentTrackID_Invalid, let pb = req.sourceFrame(byTrackID: ins.fgTrack) {
            fgFrame = Self.oriented(CIImage(cvPixelBuffer: pb), ins.fgTransform)
        }
        let xv: (s: Double, x: Double, y: Double) = ins.xf.isIdentity ? (1, 0, 0) : ins.xf.at(t + ins.srcOff)
        let xfOn = abs(xv.s - 1) > 0.0001 || abs(xv.x) > 0.0001 || abs(xv.y) > 0.0001
        if var fg = fgFrame {
            fg = Self.colorize(fg, ins.color)
            if ins.pip {
                if ins.bgTrack != kCMPersistentTrackID_Invalid, let bpb = req.sourceFrame(byTrackID: ins.bgTrack) {
                    var bgi = Self.oriented(CIImage(cvPixelBuffer: bpb), ins.bgTransform)
                    if !ins.bgColor.isIdentity { bgi = Self.colorize(bgi, ins.bgColor) }
                    let f = ins.bgFit.count == 3 ? ins.bgFit : [1, 0, 0]
                    image = Self.fill(bgi, into: canvas, zoom: CGFloat(max(1, f[0])), offsetY: CGFloat(-f[2]), offsetX: CGFloat(f[1])).composited(over: image)
                }
                let alt = ins.pipShape.flatMap { ins.shared.pipByShape[$0] }
                let r = alt?.rect ?? ins.shared.pipRect
                let pc = alt?.cfg ?? job.pip
                var win = Self.fill(fg, into: r, zoom: CGFloat(pc.zoom * xv.s), offsetY: CGFloat(pc.offsetY - xv.y), offsetX: CGFloat(xv.x))
                win = win.cropped(to: r)
                if let mask = alt?.mask ?? ins.shared.pipMask {
                    image = win.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask])
                } else { image = win.composited(over: image) }
            } else if ins.shared.regions.isEmpty {
                var full = Self.fill(fg, into: canvas)
                if xfOn {
                    // 以画面中心缩放，再挪位置；缩小后露出的地方是黑的
                    let s = CGFloat(xv.s), cx = canvas.midX, cy = canvas.midY
                    full = full.transformed(by: CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                                                  tx: cx - cx * s + CGFloat(xv.x) * canvas.width,
                                                                  ty: cy - cy * s - CGFloat(xv.y) * canvas.height)).cropped(to: canvas)
                }
                image = full.composited(over: image)
            }
        }
        // 分区布局：每个区放一条轨道的画面（只用在全屏的片段）
        if !ins.pip && !ins.shared.regions.isEmpty {
            var src: [Int: CIImage] = [:]
            if let fg = fgFrame { src[-1] = Self.colorize(fg, ins.color) }
            for l in ins.shared.layers where ins.shared.regionTracks.contains(l.item.track) && t >= l.item.start - 0.001 && t < l.end {
                if let im = l.image { src[l.item.track] = im }
                else if l.trackID != kCMPersistentTrackID_Invalid, let pb = req.sourceFrame(byTrackID: l.trackID) { src[l.item.track] = Self.oriented(CIImage(cvPixelBuffer: pb), l.transform) }
            }
            for r in ins.shared.regions {
                if let s = src[r.cfg.track] {
                    let main = r.cfg.track == -1   // 主视频的缩放 / 位置也作用在它所在的区里
                    let win = Self.fill(s, into: r.rect, zoom: CGFloat(r.cfg.zoom * (main ? xv.s : 1)), offsetY: CGFloat(-r.cfg.offY - (main ? xv.y : 0)), offsetX: CGFloat(r.cfg.offX + (main ? xv.x : 0)))
                    image = win.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: r.mask])
                }
                if let st = r.stroke { image = st.composited(over: image) }
            }
        }
        // 叠加的视频 / 图片（轨道越高越在上面）
        for l in ins.shared.layers where t >= l.item.start - 0.001 && t < l.end && (ins.pip || ins.shared.regions.isEmpty || !ins.shared.regionTracks.contains(l.item.track)) {
            var src: CIImage? = l.image
            if src == nil, l.trackID != kCMPersistentTrackID_Invalid, let pb = req.sourceFrame(byTrackID: l.trackID) {
                src = Self.oriented(CIImage(cvPixelBuffer: pb), l.transform)
            }
            guard let s = src else { continue }
            image = Self.place(s, l.item, canvas: canvas, cover: true).composited(over: image)
        }
        if let wm = ins.shared.watermark { image = wm.composited(over: image) }
        for l in ins.shared.texts where t >= l.item.start - 0.001 && t < l.end {
            if let s = l.image { image = Self.place(s, l.item, canvas: canvas, cover: false).composited(over: image) }
        }
        let subOK = ins.pip ? job.subsPip : job.subsFull   // 字幕可以只加在全屏的片段、或只加在溶图拼接的片段
        if !subOK {
        } else if let r = ins.shared.vk {
            if let s = job.subs.first(where: { t >= $0.start && t < $0.end }), let im = r.image(s, at: t, canvas: canvas) { image = im.composited(over: image) }
        } else if let st = job.style, let s = ins.shared.subImages.first(where: { t >= $0.start && t < $0.end }) {
            var sub = s.image
            let ext = sub.extent
            let x = (canvas.width - ext.width) / 2
            let y = canvas.height * (1 - CGFloat(st.posY)) - ext.height / 2
            sub = sub.transformed(by: CGAffineTransform(translationX: x, y: y))
            let p = st.animDur > 0 ? min(1, max(0, (t - s.start) / st.animDur)) : 1
            if st.anim == "wipe" && p < 1 {
                let e = 1 - pow(1 - p, 3)
                sub = sub.cropped(to: CGRect(x: x, y: y, width: ext.width * CGFloat(e), height: ext.height))
            } else if st.anim == "fade" && p < 1 {
                sub = sub.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(p))])
            }
            image = sub.composited(over: image)
        }
        Self.ciContext.render(image.cropped(to: canvas), to: out, bounds: canvas, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        req.finish(withComposedVideoFrame: out)
    }

    /// 把叠加层放到画面上：cover = 以「铺满画面」为 100%；否则按原大小
    static func place(_ img: CIImage, _ it: LayerItem, canvas: CGRect, cover: Bool) -> CIImage {
        let e = img.extent
        guard e.width > 0, e.height > 0 else { return img }
        let base = cover ? max(canvas.width / e.width, canvas.height / e.height) : 1
        let s = base * CGFloat(max(0.02, it.scale))
        let cx = canvas.width * CGFloat(it.x), cy = canvas.height * (1 - CGFloat(it.y))
        var o = img.transformed(by: CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: cx - (e.midX * s), ty: cy - (e.midY * s)))
        if it.opacity < 0.999 {
            o = o.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, it.opacity)))])
        }
        return o.cropped(to: canvas)
    }

    static func oriented(_ img: CIImage, _ t: CGAffineTransform) -> CIImage {
        if t.isIdentity { return img }
        let o = img.transformed(by: t)
        return o.transformed(by: CGAffineTransform(translationX: -o.extent.minX, y: -o.extent.minY))
    }

    /// 等比铺满 rect（多出来的裁掉）
    static func fill(_ img: CIImage, into rect: CGRect, zoom: CGFloat = 1, offsetY: CGFloat = 0, offsetX: CGFloat = 0) -> CIImage {
        let e = img.extent
        guard e.width > 0, e.height > 0 else { return img }
        let s = max(rect.width / e.width, rect.height / e.height) * max(zoom, 0.1)
        let w = e.width * s, h = e.height * s
        let tx = rect.midX - w / 2 - e.minX * s + offsetX * w
        let ty = rect.midY - h / 2 - e.minY * s + offsetY * h
        return img.transformed(by: CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)).cropped(to: rect)
    }

    /// 切点淡入淡出：前后两段在原视频里不是接着的（真的切掉了一块），或者中间隔了图片 / 空隙，
    /// 就在切点前淡出、切点后淡入，各 12 毫秒。原样接着的（只是切开没删）不动
    static let cutFade = 0.012
    static func applyCutFades(_ p: AVMutableAudioMixInputParameters, _ a: [(ci: Int, r0: Double, r1: Double, start: CMTime, dur: CMTime, gain: Float)]) {
        let ts: CMTimeScale = 48000
        let f = CMTime(seconds: cutFade, preferredTimescale: ts)
        func joined(_ x: (ci: Int, r0: Double, r1: Double, start: CMTime, dur: CMTime, gain: Float), _ y: (ci: Int, r0: Double, r1: Double, start: CMTime, dur: CMTime, gain: Float)) -> Bool {
            x.ci == y.ci && abs(x.r1 - y.r0) < 0.002 && abs((x.start + x.dur - y.start).seconds) < 0.002
        }
        for (i, s) in a.enumerated() {
            let fadeIn = i == 0 || !joined(a[i - 1], s)
            let fadeOut = i == a.count - 1 || !joined(s, a[i + 1])
            let room = s.dur.seconds > cutFade * 3
            if fadeIn && room && s.gain > 0 {
                p.setVolumeRamp(fromStartVolume: 0, toEndVolume: s.gain, timeRange: CMTimeRange(start: s.start, duration: f))
            } else {
                p.setVolume(s.gain, at: s.start)
            }
            if fadeOut && room && s.gain > 0 {
                p.setVolumeRamp(fromStartVolume: s.gain, toEndVolume: 0, timeRange: CMTimeRange(start: s.start + s.dur - f, duration: f))
            }
        }
    }
    static func colorize(_ img: CIImage, _ c: ColorAdj) -> CIImage {
        if c.isIdentity { return img }
        var o = img
        if c.exposure != 0 { o = o.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: c.exposure]) }
        if c.temperature != 0 || c.tint != 0 {
            o = o.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - CGFloat(c.temperature), y: CGFloat(c.tint))])
        }
        if c.brightness != 0 || c.contrast != 1 || c.saturation != 1 {
            o = o.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: c.brightness,
                                                                 kCIInputContrastKey: c.contrast,
                                                                 kCIInputSaturationKey: c.saturation])
        }
        return o
    }
}

// MARK: 组装时间线

enum Maker {
    /// 最终拼接顺序：默认按视频顺序、每条视频里按时间；排过顺序的按排的来，新出现的片段插在它原来前一个片段后面
    static func sequence(_ job: MakeJob) -> [(Int, (Double, Double))] {
        var def: [(Int, (Double, Double))] = []
        for (ci, c) in job.clips.enumerated() { for r in c.ranges { def.append((ci, r)) } }
        guard let ord = job.order, !ord.isEmpty else { return def }
        func match(_ o: (Int, Double)) -> Int? { def.firstIndex { $0.0 == o.0 && (o.1 < 0 || abs($0.1.0 - o.1) < 0.011) } }   // 开始秒数 < 0 = 这条视频的第一段（刚插进来，还不知道剪气口后从哪开始）
        var placed: [Int] = []
        for o in ord { if let i = match(o), !placed.contains(i) { placed.append(i) } }
        for i in def.indices where !placed.contains(i) {
            // 插在默认顺序里它前一个片段的后面
            var pos = 0
            if i > 0, let prev = (0..<i).reversed().first(where: { placed.contains($0) }), let at = placed.firstIndex(of: prev) { pos = at + 1 }
            placed.insert(i, at: pos)
        }
        return placed.map { def[$0] }
    }

    struct Part { let name: String; let start: Double; let end: Double; let job: MakeJob }

    /// 一条时间线上有好几个系列：按系列拆成各自的成片（每个系列一个视频）
    /// 片段属于它视频所在的系列；插进来的素材、空隙算前一个片段的系列
    static func split(_ job: MakeJob) -> [Part] {
        let seq = sequence(job)
        var names: [String] = []
        var segBy: [String: [(Int, (Double, Double))]] = [:]
        var span: [String: (Double, Double)] = [:]
        var t = 0.0
        var cur = job.clips.first(where: { !$0.series.isEmpty })?.series ?? ""
        for (ci, r) in seq {
            let c = job.clips[ci]
            if !c.series.isEmpty { cur = c.series }
            let d = max(0.08, r.1 - r.0)
            if segBy[cur] == nil { names.append(cur); segBy[cur] = [] }
            segBy[cur]!.append((ci, r))
            let sp = span[cur] ?? (t, t + d)
            span[cur] = (min(sp.0, t), t + d)
            t += d
        }
        return names.map { name in
            let segs = segBy[name] ?? []
            let (ps, pe) = span[name] ?? (0, 0)
            let j = MakeJob()
            var map: [Int: Int] = [:]
            var order: [(Int, Double)] = []
            for (ci, r) in segs {
                if map[ci] == nil { var c = job.clips[ci]; c.ranges = []; c.manual = nil; map[ci] = j.clips.count; j.clips.append(c) }
                j.clips[map[ci]!].ranges.append(r)
                order.append((map[ci]!, r.0))
            }
            for i in j.clips.indices { j.clips[i].start = j.clips[i].ranges.map { $0.0 }.min() ?? 0; j.clips[i].end = j.clips[i].ranges.map { $0.1 }.max() ?? 0 }
            j.order = order
            j.mode = job.mode; j.subsFull = job.subsFull; j.subsPip = job.subsPip; j.pip = job.pip; j.watermark = job.watermark; j.style = job.style; j.size = job.size; j.layout = job.layout
            j.mute = job.mute; j.fps = job.fps; j.vk = job.vk
            j.bg = job.bgBy[name] ?? job.bg
            j.bgColor = job.bgColorBy[name] ?? job.bgColor
            j.bgFit = job.bgFitBy[name] ?? job.bgFit
            j.subEdits = job.subEditsBy[name] ?? [:]
            j.subX = job.subXBy[name] ?? [:]
            j.script = job.scriptBy[name] ?? ""
            j.scripts = job.scripts
            // 叠加层：落在这个系列时间段里的部分，挪到从 0 开始
            j.layers = job.layers.compactMap { it in
                let a = max(it.start, ps), b = min(it.start + it.len, pe)
                guard b - a > 0.03 else { return nil }
                var n = it
                n.start = a - ps; n.len = b - a
                if it.type != "t" && it.kind != "image" { n.from = it.from + (a - it.start) }
                return n
            }
            return Part(name: name, start: ps, end: pe, job: j)
        }
    }

    struct Built {
        let comp: AVMutableComposition
        let video: AVMutableVideoComposition
        let audio: AVMutableAudioMix?
        var voice: AVMutableAudioMix? = nil   // 只有人声（识别字幕用，不含音乐音效）
        let duration: Double
        let clipStarts: [Double]
        let segs: [[Double]]   // [第几条视频, 段落开始, 段落结束, 在成片里的开始时间]
    }

    /// 每条视频的有声范围（剪气口）和音量
    static func prepare(_ job: MakeJob, trim: Bool, normalize: Bool) {
        var scans: [AudioScan.Result] = []
        for i in job.clips.indices {
            if job.clips[i].isImage {
                // 图片：默认放 3 秒，最长 60 秒
                scans.append(AudioScan.Result(start: 0, end: 3, rms: 0, duration: 60))
                job.clips[i].duration = 60
                job.clips[i].auto = (0, 3)
                if let m = job.clips[i].manual {
                    job.clips[i].ranges = m.map { (max(0, $0.0), min(60, $0.1)) }.filter { $0.1 - $0.0 >= 0.08 }.sorted { $0.0 < $1.0 }
                } else { job.clips[i].ranges = [(0, 3)] }
                job.clips[i].start = job.clips[i].ranges.first?.0 ?? 0
                job.clips[i].end = job.clips[i].ranges.last?.1 ?? 0
                continue
            }
            let r = AudioScan.scan(job.clips[i].url)
            scans.append(r)
            job.clips[i].duration = r.duration
            job.clips[i].peaks = r.peaks
            job.clips[i].auto = trim ? (r.start, r.end) : (0, r.duration)
            if let m = job.clips[i].manual {
                let d = r.duration > 0 ? r.duration : .greatestFiniteMagnitude
                job.clips[i].ranges = m.map { (max(0, $0.0), min(d, $0.1)) }.filter { $0.1 - $0.0 >= 0.08 }.sorted { $0.0 < $1.0 }
            } else if trim {
                // 气口只切开、不删：开头静音 | 说话 | 结尾静音，用户检查完再删
                var (a0, a1) = job.clips[i].auto
                let d = r.duration
                if a0 < 0.08 { a0 = 0 }
                if d - a1 < 0.08 { a1 = d }
                job.clips[i].auto = (a0, a1)
                job.clips[i].ranges = [(0, a0), (a0, a1), (a1, d)].filter { $0.1 - $0.0 >= 0.04 }
            } else { job.clips[i].ranges = [job.clips[i].auto] }
            // 自动剪气口打开时，说话中间超过 0.60 秒的停顿也算气口。
            // 手动改过切点的视频（拉伸、剪掉、删气口）以手动的为准：自动气口只标出来，不再切开，免得把拉过的切点又切回去
            if trim { job.clips[i].autoGaps = r.gaps; if job.clips[i].manual == nil { job.clips[i].breaths += r.gaps } }
            // 检查界面标过的气口：在它的开头和结尾切开（只切开，删不删用户定）
            if !job.clips[i].breaths.isEmpty {
                let cuts = Set(job.clips[i].breaths.flatMap { [$0.0, $0.1] }).sorted()
                var out: [(Double, Double)] = []
                for r in job.clips[i].ranges {
                    var a = r.0
                    for c in cuts where c > a + 0.08 && c < r.1 - 0.08 { out.append((a, c)); a = c }   // 0.08 秒和手动剪的下限一致，免得切出的小碎片之后被丢掉
                    out.append((a, r.1))
                }
                job.clips[i].ranges = out
            }
            // 开头、结尾的黑帧一律去掉（自动剪、手动剪都一样；比如画面比声音晚 2 帧开始，这 2 帧播出来是黑的）
            let bk = BlackEdge.find(job.clips[i].url)
            if bk.head > 0 || bk.tail != nil {
                let t = bk.tail ?? .greatestFiniteMagnitude
                job.clips[i].ranges = job.clips[i].ranges.compactMap { r -> (Double, Double)? in
                    let a = max(r.0, bk.head), b = min(r.1, t)
                    return b - a >= 0.04 ? (a, b) : nil
                }
            }
            job.clips[i].start = job.clips[i].ranges.first?.0 ?? 0
            job.clips[i].end = job.clips[i].ranges.last?.1 ?? 0
        }
        if normalize {
            let rs = scans.map { $0.rms }.filter { $0 > 0 }.sorted()
            if !rs.isEmpty {
                let target = rs[rs.count / 4]   // 以偏小的那档为准，只把偏大的压下来（不会爆音）
                for i in job.clips.indices where scans[i].rms > 0 {
                    job.clips[i].gain = min(1, max(0.2, target / scans[i].rms))
                }
            }
        }
    }

    static func build(_ job: MakeJob) throws -> Built {
        let comp = AVMutableComposition()
        guard let vt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let at = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw BamError(msg: "没法创建时间线")
        }
        let shared = MakeShared(job: job)
        var cursor = CMTime.zero
        var segs: [(CMTimeRange, CGAffineTransform, ColorAdj)] = []
        let audioParams = AVMutableAudioMixInputParameters(track: at)
        // 每段人声在成片里的位置，最后统一设音量：切点两边各做一点点淡入淡出，防止切开的地方「啪」一声
        var aSegs: [(ci: Int, r0: Double, r1: Double, start: CMTime, dur: CMTime, gain: Float)] = []
        var starts: [Double] = []
        let ts: CMTimeScale = 600
        var segInfo: [[Double]] = []
        var assets: [Int: (AVURLAsset, AVAssetTrack, AVAssetTrack?)] = [:]   // 文件对象要一直留着，否则轨道读不到
        var images: [Int: CIImage] = [:]
        var segImages: [CIImage?] = []
        var segBg: [ColorAdj] = []   // 每一段背景的调色（按它属于哪个系列）
        var segFit: [[Double]] = []
        var segShape: [String?] = []  // 每一段的小窗形状
        var segPip: [Bool] = []       // 每一段是不是小窗
        var segX: [(ClipXF, Double)] = []   // 每一段的缩放关键帧和时间换算
        var aEnd = CMTime.zero   // 声音轨已经放到哪里了（取消链接的声音不能和前一段声音叠在一起）
        var lastSer = job.clips.first(where: { !$0.series.isEmpty })?.series ?? ""
        func bgc(_ c: MakeClip) -> ColorAdj { if !c.series.isEmpty { lastSer = c.series }; return job.bgColorBy[lastSer] ?? job.bgColor }
        starts = Array(repeating: -1, count: job.clips.count)
        for (ci, r) in sequence(job) {
            let c = job.clips[ci]
            if c.isImage {
                if images[ci] == nil { images[ci] = c.isGap ? CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: job.size)) : MakeShared.loadImage(c.url) }
                guard let img = images[ci] else { continue }
                if starts[ci] < 0 { starts[ci] = CMTimeGetSeconds(cursor) }
                let dur = CMTime(seconds: max(0.08, r.1 - r.0), preferredTimescale: ts)
                vt.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: dur))
                segInfo.append([Double(ci), r.0, r.1, CMTimeGetSeconds(cursor)])
                segs.append((CMTimeRange(start: cursor, duration: dur), .identity, c.color)); segBg.append(bgc(c)); segFit.append(job.bgFitBy[lastSer] ?? job.bgFit); segShape.append(c.pipShape); segPip.append(job.isPip(c)); segX.append((c.xf, r.0 - CMTimeGetSeconds(cursor)))
                segImages.append(img)   // 调色在合成时统一做
                cursor = cursor + dur
                continue
            }
            if assets[ci] == nil {
                let a = AVURLAsset(url: c.url)
                guard let v = a.tracks(withMediaType: .video).first else { continue }
                assets[ci] = (a, v, a.tracks(withMediaType: .audio).first)
            }
            guard let (_, sv, sa) = assets[ci] else { continue }
            if starts[ci] < 0 { starts[ci] = CMTimeGetSeconds(cursor) }
            do {
                let start = CMTime(seconds: r.0, preferredTimescale: ts)
                let want = CMTime(seconds: max(0.08, r.1 - r.0), preferredTimescale: ts)
                // 剪到哪里不能超出视频轨本身的长度（音频说到最后一刻时会超一点点，系统会直接报错）
                let range = CMTimeRange(start: start, duration: want).intersection(sv.timeRange)
                guard range.duration.seconds > 0.02 else { continue }
                let dur = range.duration
                try vt.insertTimeRange(range, of: sv, at: cursor)
                if let sa = sa {
                    // 声音默认和画面一样；取消链接拉过的段，声音的开头 / 结尾单独挪。
                    // 全用 CMTime 精确计算（换成秒再换回来会有零点几毫秒的误差，两段声音的淡入淡出叠在一起系统会直接崩）
                    let (da, db) = c.audioAdj(r.0)
                    let daT = CMTime(seconds: da, preferredTimescale: ts), dbT = CMTime(seconds: db, preferredTimescale: ts)
                    var wantStart = range.start + daT
                    let wantEnd = range.end + dbT
                    var place = cursor + daT
                    if place < aEnd { wantStart = wantStart + (aEnd - place); place = aEnd }   // 不和前一段声音叠
                    if place < .zero { wantStart = wantStart - place; place = .zero }
                    if wantEnd > wantStart {
                        let want = CMTimeRange(start: wantStart, end: wantEnd)
                        let ar = want.intersection(sa.timeRange)
                        if ar.duration.seconds > 0.02 {
                            let at0 = place + (ar.start - want.start)
                            try at.insertTimeRange(ar, of: sa, at: at0)
                            aSegs.append((ci, ar.start.seconds, ar.end.seconds, at0, ar.duration, job.mute ? 0 : c.gain * c.vol))
                            aEnd = at0 + ar.duration
                        }
                    }
                }
                segInfo.append([Double(ci), r.0, r.1, CMTimeGetSeconds(cursor)])
                segs.append((CMTimeRange(start: cursor, duration: dur), sv.preferredTransform, c.color)); segBg.append(bgc(c)); segFit.append(job.bgFitBy[lastSer] ?? job.bgFit); segShape.append(c.pipShape); segPip.append(job.isPip(c)); segX.append((c.xf, r.0 - CMTimeGetSeconds(cursor)))
                segImages.append(nil)
                cursor = cursor + dur
            }
        }
        guard !segs.isEmpty else { throw BamError(msg: "没有可用的视频") }
        MakeCompositor.applyCutFades(audioParams, aSegs)

        var bgID = kCMPersistentTrackID_Invalid
        var bgT = CGAffineTransform.identity
        if job.anyPip, job.combined, !job.bgBy.isEmpty {
            // 一条时间线上好几个系列：每个系列用自己的背景，在自己的时间段里循环
            if let bt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                for p in split(job) {
                    guard let u = job.bgBy[p.name] else { continue }
                    let ba = AVURLAsset(url: u)
                    guard let bv = ba.tracks(withMediaType: .video).first, CMTimeGetSeconds(ba.duration) > 0.1 else { continue }
                    var c2 = CMTime(seconds: p.start, preferredTimescale: ts)
                    let end = CMTimeMinimum(cursor, CMTime(seconds: p.end, preferredTimescale: ts))
                    while c2 < end {
                        let len = CMTimeMinimum(bv.timeRange.duration, end - c2)
                        try? bt.insertTimeRange(CMTimeRange(start: bv.timeRange.start, duration: len), of: bv, at: c2)
                        c2 = c2 + len
                    }
                    bgT = bv.preferredTransform
                }
                bgID = bt.trackID
            }
        } else if job.anyPip, let bgURL = job.bg {
            let ba = AVURLAsset(url: bgURL)
            if let bv = ba.tracks(withMediaType: .video).first,
               let bt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let bd = ba.duration
                if CMTimeGetSeconds(bd) > 0.1 {
                    var c2 = CMTime.zero
                    while c2 < cursor {
                        let len = CMTimeMinimum(bd, cursor - c2)
                        try bt.insertTimeRange(CMTimeRange(start: .zero, duration: len), of: bv, at: c2)
                        c2 = c2 + len
                    }
                    bgID = bt.trackID
                    bgT = bv.preferredTransform
                }
            }
        }

        // 额外轨道：叠加视频 / 图片、音乐音效、文字（超出成片长度的部分不要）
        let total = CMTimeGetSeconds(cursor)
        var extraIDs: [CMPersistentTrackID] = []
        var extraAudio: [AVMutableAudioMixInputParameters] = []
        var keep: [AVURLAsset] = []
        for it in job.layers.sorted(by: { $0.track < $1.track }) {
            let st = max(0, it.start)
            let end = min(total, st + max(0.04, it.len))
            guard end - st > 0.03 else { continue }
            var L = MakeShared.Layer(item: it, end: end)
            if it.type == "t" {
                let style = SubStyle(name: "", font: it.font, size: it.size, color: it.color, strokeColor: it.strokeColor, strokeWidth: it.strokeWidth,
                                     boxEnabled: it.box, boxColor: it.boxColor, boxOpacity: it.boxOpacity, boxRadius: it.size * 0.22,
                                     padX: it.size * 0.25, padY: it.size * 0.14, posY: it.y, wrapPercent: 1, maxLines: 99,
                                     lineSpacing: it.size * 0.3, uppercase: false, anim: "none", animDur: 0)
                let lines = it.text.components(separatedBy: "\n").map { $0.isEmpty ? " " : $0 }
                guard !it.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let cg = Overlay.subtitle(lines, style: style) else { continue }
                L.image = CIImage(cgImage: cg)
                shared.texts.append(L)
                continue
            }
            guard let us = it.url, let u = URL(string: us), u.isFileURL else { continue }
            if it.type == "v" && it.kind == "image" {
                guard let img = MakeShared.loadImage(u) else { continue }
                L.image = img
                shared.layers.append(L)
                continue
            }
            let a = AVURLAsset(url: u); keep.append(a)
            let at0 = CMTime(seconds: st, preferredTimescale: ts)
            let want = CMTimeRange(start: CMTime(seconds: max(0, it.from), preferredTimescale: ts), duration: CMTime(seconds: end - st, preferredTimescale: ts))
            if it.type == "v", let sv = a.tracks(withMediaType: .video).first,
               let lt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let r = want.intersection(sv.timeRange)
                if r.duration.seconds > 0.03 {
                    try? lt.insertTimeRange(r, of: sv, at: at0)
                    L.trackID = lt.trackID; L.transform = sv.preferredTransform
                    L = MakeShared.Layer(item: L.item, end: min(end, st + r.duration.seconds), trackID: lt.trackID, transform: sv.preferredTransform)
                    shared.layers.append(L); extraIDs.append(lt.trackID)
                }
            }
            if let sa = a.tracks(withMediaType: .audio).first, it.vol > 0.001,
               let la = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let r = want.intersection(sa.timeRange)
                if r.duration.seconds > 0.03 {
                    try? la.insertTimeRange(r, of: sa, at: at0)
                    let p = AVMutableAudioMixInputParameters(track: la)
                    p.setVolume(Float(min(2, it.vol)), at: .zero)
                    extraAudio.append(p)
                }
            }
        }
        _ = keep

        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = MakeCompositor.self
        vc.renderSize = job.size
        vc.frameDuration = CMTime(value: 1, timescale: job.fps)
        vc.instructions = segs.enumerated().map { i, s in
            let ins = MakeInstruction(range: s.0, fg: vt.trackID, bg: bgID, fgT: s.1, bgT: bgT, color: s.2, shared: shared, image: segImages[i], extra: extraIDs)
            if i < segBg.count { ins.bgColor = segBg[i] }
            if i < segFit.count { ins.bgFit = segFit[i] }
            if i < segShape.count { ins.pipShape = segShape[i] }
            if i < segPip.count { ins.pip = segPip[i] }
            if i < segX.count { ins.xf = segX[i].0; ins.srcOff = segX[i].1 }
            return ins
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [audioParams] + extraAudio
        let voice = AVMutableAudioMix()
        voice.inputParameters = [audioParams] + extraAudio.compactMap { p in
            guard let tr = comp.track(withTrackID: p.trackID) else { return nil }
            let q = AVMutableAudioMixInputParameters(track: tr); q.setVolume(0, at: .zero); return q
        }
        var b = Built(comp: comp, video: vc, audio: mix, duration: total, clipStarts: starts, segs: segInfo)
        b.voice = voice
        return b
    }

    /// 预览一帧（JPEG）
    static var scrubGen: (comp: AVMutableComposition, g: AVAssetImageGenerator)?
    static func frame(_ b: Built, at t: Double, maxWidth: CGFloat = 540, fast: Bool = false) -> Data? {
        let g: AVAssetImageGenerator
        if fast, let c = scrubGen, c.comp === b.comp { g = c.g }   // 拖动时一直用同一个取帧器，省掉每次的准备
        else { g = AVAssetImageGenerator(asset: b.comp); g.videoComposition = b.video; if fast { scrubGen = (b.comp, g) } }
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        g.maximumSize = CGSize(width: maxWidth, height: maxWidth * 16 / 9)
        let time = CMTime(seconds: min(max(0, t), max(0, b.duration - 0.05)), preferredTimescale: 600)
        guard let cg = try? g.copyCGImage(at: time, actualTime: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    /// 导出视频；progress 0…1
    static func export(_ b: Built, to url: URL, progress: @escaping (Double) -> Void, done: @escaping (Error?) -> Void) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mp4")
        guard let ex = AVAssetExportSession(asset: b.comp, presetName: AVAssetExportPresetHighestQuality) else {
            done(BamError(msg: "没法创建导出任务")); return
        }
        ex.videoComposition = b.video
        ex.audioMix = b.audio
        ex.outputURL = tmp
        ex.outputFileType = .mp4
        ex.shouldOptimizeForNetworkUse = true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 0.5)
        timer.setEventHandler { progress(Double(ex.progress)) }
        timer.resume()
        ex.exportAsynchronously {
            DispatchQueue.main.async {
                timer.cancel()
                if ex.status == .completed {
                    try? FileManager.default.removeItem(at: url)
                    do { try FileManager.default.moveItem(at: tmp, to: url); done(nil) }
                    catch { done(error) }
                } else {
                    try? FileManager.default.removeItem(at: tmp)
                    done(ex.error ?? BamError(msg: "导出失败"))
                }
            }
        }
    }

    /// 导出纯音频（给 Gladia 识别用）
    static func exportAudio(_ b: Built, to url: URL, done: @escaping (Error?) -> Void) {
        try? FileManager.default.removeItem(at: url)
        guard let ex = AVAssetExportSession(asset: b.comp, presetName: AVAssetExportPresetAppleM4A) else {
            done(BamError(msg: "没法导出音频")); return
        }
        ex.audioMix = b.voice ?? b.audio
        ex.outputURL = url
        ex.outputFileType = .m4a
        ex.exportAsynchronously { DispatchQueue.main.async { done(ex.status == .completed ? nil : (ex.error ?? BamError(msg: "导出音频失败"))) } }
    }
}
