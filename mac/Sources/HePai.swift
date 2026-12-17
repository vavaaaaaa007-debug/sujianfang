import AppKit
import AVFoundation
import CoreImage

// 合拍填框：合拍视频（ProRes 4444 带透明）里有一块透明的框，把素材等比放大铺满这个框（不变形，多出来的裁掉），
// 垫在合拍视频下面导出成 mp4。素材静音，比合拍视频短就循环播放。

struct HPItem {
    var url: URL
    var size = CGSize.zero
    var box = CGRect.zero       // 透明框（左上角为原点，像素）
    var area = CGRect.zero      // 和透明框连在一起的整块透明区域（素材多出来的部分可以露在这里）
    var dur = 0.0
    var fps = 30.0
    var mat: URL?
    var thumb: String?
    var st = ""                 // 状态文字
    var p = -1.0                // 导出进度
    var out: URL?
    // 素材怎么放：大小（1 = 刚好铺满框）、左右上下挪（像素，往右、往下为正）、从素材第几秒开始
    var scale = 1.0
    var dx = 0.0
    var dy = 0.0
    var mstart = 0.0
    var flip = false                       // 水平翻转
    var crop = [0.0, 0.0, 0.0, 0.0]        // 先裁掉素材四边（左、上、右、下，占素材宽高的比例）
}

extension AppDelegate {
    static var hp: [HPItem] = []
    static var hpFolder: URL?
    static var hpBusy = false
    static var hpStop = false
    static var hpSession: AVAssetExportSession?
    static var hpOpen = false              // 合拍填框窗口开着：拖进来的东西交给它
    static var hpPending: [URL] = []
    static let hpQueue = DispatchQueue(label: "hepai", qos: .userInitiated)
    static let hpMediaExts: Set<String> = ["mp4", "mov", "m4v", "jpg", "jpeg", "png", "webp", "heic"]
    static let hpImageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "heic"]

    func hpHandle(_ cmd: String, _ body: [String: Any]) {
        switch cmd {
        case "hpState": hpSend()
        case "hpOpen": AppDelegate.hpOpen = (body["on"] as? Bool) == true
        case "hpDrop":
            let urls = AppDelegate.hpPending; AppDelegate.hpPending = []
            hpDropped(urls, row: body["i"] as? Int ?? -1)
        case "hpFolder": hpPickFolder()
        case "hpMats": hpPickMats()
        case "hpOne": if let i = body["i"] as? Int { hpPickOne(i) }
        case "hpClear": if let i = body["i"] as? Int, AppDelegate.hp.indices.contains(i), !AppDelegate.hpBusy { AppDelegate.hp[i].mat = nil; AppDelegate.hp[i].thumb = nil; hpSend() }
        case "hpExport": hpExport()
        case "hpSet": hpSet(body)
        case "hpFrame": hpFrame(body)
        case "hpStop": AppDelegate.hpStop = true; AppDelegate.hpSession?.cancelExport()
        case "hpReveal": if let i = body["i"] as? Int, AppDelegate.hp.indices.contains(i), let o = AppDelegate.hp[i].out { NSWorkspace.shared.activateFileViewerSelecting([o]) }
        default: break
        }
    }

    func hpSend() {
        let items: [[String: Any]] = AppDelegate.hp.enumerated().map { i, it in
            var o: [String: Any] = ["i": i, "name": it.url.lastPathComponent, "st": it.st, "p": it.p,
                                    "box": [Int(it.box.width), Int(it.box.height)], "done": it.out != nil,
                                    "rect": [it.box.minX, it.box.minY, it.box.width, it.box.height], "size": [it.size.width, it.size.height],
                                    "dur": it.dur, "scale": it.scale, "dx": it.dx, "dy": it.dy, "mstart": it.mstart, "flip": it.flip, "crop": it.crop]
            if let m = it.mat { o["mat"] = m.lastPathComponent; o["mdur"] = AppDelegate.hpMatDur(m) }
            if let t = it.thumb { o["thumb"] = t }
            return o
        }
        mkReply("hpUpdate", ["folder": AppDelegate.hpFolder?.lastPathComponent ?? "", "items": items, "busy": AppDelegate.hpBusy])
    }

    // MARK: 选文件夹 / 素材
    func hpPanel(dirs: Bool, msg: String, _ done: @escaping (URL) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = dirs; p.canChooseFiles = !dirs; p.allowsMultipleSelection = false
        p.message = msg; p.prompt = "选好了"
        if !dirs { p.allowedContentTypes = [.movie, .image] }
        p.beginSheetModal(for: window) { r in
            self.window.makeFirstResponder(self.web)
            if r == .OK, let u = p.url { done(u) }
        }
    }

    func hpPickFolder() {
        guard !AppDelegate.hpBusy else { return }
        hpPanel(dirs: true, msg: "选放合拍视频的文件夹（带透明框的 .mov）") { dir in self.hpLoad(dir: dir) }
    }

    /// 读一个合拍文件夹：找出每条带透明框的视频
    func hpLoad(dir: URL) {
        do {
            AppDelegate.hpFolder = dir
            AppDelegate.hp = []
            self.mkReply("hpUpdate", ["folder": dir.lastPathComponent, "items": [], "busy": false, "scanning": true])
            AppDelegate.hpQueue.async {
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                    .filter { !$0.hasPrefix(".") && ["mov", "mp4", "m4v"].contains(($0 as NSString).pathExtension.lowercased()) }
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                var out: [HPItem] = []
                for n in names {
                    if let it = AppDelegate.hpProbe(dir.appendingPathComponent(n)) { out.append(it) }
                }
                DispatchQueue.main.async {
                    AppDelegate.hp = out
                    if out.isEmpty { self.jsToast("这个文件夹里没有带透明框的视频（要 ProRes 4444 这类带透明通道的 .mov）", ms: 5000) }
                    self.hpSend()
                }
            }
        }
    }

    // MARK: 拖进来
    func hpDrop(_ urls: [URL], at pt: CGPoint) {
        guard !AppDelegate.hpBusy else { jsToast("正在导出，导完再拖"); return }
        AppDelegate.hpPending = urls
        web.run("window.hpDropAt&&hpDropAt(\(Double(pt.x)),\(Double(pt.y)))")
    }

    /// 拖进来的：一个视频/图片拖到某一行 → 给这一行换素材；
    /// 文件夹里有带透明框的视频 → 当合拍文件夹打开；否则当素材文件夹，按编号配；
    /// 一堆文件：带透明框的当合拍视频，其它的当素材按编号配
    func hpDropped(_ urls: [URL], row: Int) {
        let fm = FileManager.default
        func isDir(_ u: URL) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue }
        func media(_ u: URL) -> Bool { AppDelegate.hpMediaExts.contains(u.pathExtension.lowercased()) }
        if urls.count == 1, row >= 0, AppDelegate.hp.indices.contains(row), !isDir(urls[0]), media(urls[0]) {
            AppDelegate.hpQueue.async {
                let tpl = AppDelegate.hpProbe(urls[0]) != nil
                DispatchQueue.main.async {
                    if tpl { self.jsToast("这是带透明框的合拍视频，不能当素材"); return }
                    AppDelegate.hp[row].mat = urls[0]; AppDelegate.hp[row].thumb = nil; AppDelegate.hp[row].out = nil; AppDelegate.hp[row].st = ""
                    self.hpSend(); self.hpThumbs()
                }
            }
            return
        }
        AppDelegate.hpQueue.async {
            var tplDir: URL?, matFiles: [URL] = [], tplFiles: [HPItem] = []
            for u in urls {
                if isDir(u) {
                    let fs = ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).filter { !$0.hasPrefix(".") }.map { u.appendingPathComponent($0) }.filter(media)
                    let vids = fs.filter { ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }
                    if tplDir == nil, vids.contains(where: { AppDelegate.hpProbe($0) != nil }) { tplDir = u } else { matFiles += fs }
                } else if media(u) {
                    if let it = AppDelegate.hpProbe(u) { tplFiles.append(it) } else { matFiles.append(u) }
                }
            }
            DispatchQueue.main.async {
                if let d = tplDir { self.hpLoad(dir: d) }
                else if !tplFiles.isEmpty {
                    AppDelegate.hpFolder = tplFiles[0].url.deletingLastPathComponent()
                    AppDelegate.hp = tplFiles.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
                    self.hpSend()
                }
                if !matFiles.isEmpty {
                    // 合拍文件夹还在找透明框：等它找完再配
                    if tplDir != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.hpWaitThenMatch(matFiles, tries: 60) } }
                    else { self.hpMatch(matFiles) }
                } else if tplDir == nil && tplFiles.isEmpty { self.jsToast("拖进来的里面没有视频或图片") }
            }
        }
    }
    func hpWaitThenMatch(_ files: [URL], tries: Int) {
        if !AppDelegate.hp.isEmpty || tries <= 0 { hpMatch(files); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.hpWaitThenMatch(files, tries: tries - 1) }
    }

    func hpPickMats() {
        guard !AppDelegate.hpBusy else { return }
        hpPanel(dirs: true, msg: "选素材文件夹：按文件名开头的编号自动配（01 配 01）") { dir in
            let fs = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { !$0.hasPrefix(".") && AppDelegate.hpMediaExts.contains(($0 as NSString).pathExtension.lowercased()) }
                .map { dir.appendingPathComponent($0) }
            self.hpMatch(fs)
        }
    }

    /// 素材按文件名开头的编号配给合拍视频（01 配 01）
    func hpMatch(_ files: [URL]) {
        do {
            if AppDelegate.hp.isEmpty { self.jsToast("先打开合拍文件夹（拖进来或点「① 选合拍文件夹」），再放素材", ms: 4500); return }
            var byNum: [Int: URL] = [:]
            for u in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                if let k = AppDelegate.hpNum(u.lastPathComponent), byNum[k] == nil { byNum[k] = u }
            }
            var hit = 0
            for i in AppDelegate.hp.indices {
                guard let k = AppDelegate.hpNum(AppDelegate.hp[i].url.lastPathComponent), let m = byNum[k] else { continue }
                AppDelegate.hp[i].mat = m; AppDelegate.hp[i].thumb = nil; AppDelegate.hp[i].out = nil; AppDelegate.hp[i].st = ""; hit += 1
            }
            self.jsToast(hit == 0 ? "没配上：素材文件名开头要有编号（如 01.mp4、01-xxx.mp4）" : "按编号配上了 \(hit) 条" + (hit < AppDelegate.hp.count ? "，还有 \(AppDelegate.hp.count - hit) 条没配上，可以点「选素材」手动选" : ""), ms: 4500)
            self.hpSend(); self.hpThumbs()
        }
    }

    func hpPickOne(_ i: Int) {
        guard !AppDelegate.hpBusy, AppDelegate.hp.indices.contains(i) else { return }
        hpPanel(dirs: false, msg: "给 \(AppDelegate.hp[i].url.lastPathComponent) 选一个素材（视频或图片）") { u in
            guard AppDelegate.hp.indices.contains(i) else { return }
            AppDelegate.hp[i].mat = u; AppDelegate.hp[i].thumb = nil; AppDelegate.hp[i].out = nil; AppDelegate.hp[i].st = ""
            self.hpSend(); self.hpThumbs()
        }
    }

    /// 文件名开头的编号（「07-中磊…」→ 7）
    static func hpNum(_ name: String) -> Int? {
        let d = name.prefix { $0.isASCII && $0.isNumber }
        return d.isEmpty ? nil : Int(d)
    }

    // MARK: 找透明框
    static func hpProbe(_ u: URL) -> HPItem? {
        let a = AVURLAsset(url: u)
        guard let vt = a.tracks(withMediaType: .video).first else { return nil }
        let sz = vt.naturalSize.applying(vt.preferredTransform)
        let size = CGSize(width: abs(sz.width), height: abs(sz.height))
        let g = AVAssetImageGenerator(asset: a)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let dur = a.duration.seconds
        guard let img = try? g.copyCGImage(at: CMTime(seconds: min(1, dur / 2), preferredTimescale: 600), actualTime: nil),
              img.alphaInfo != .none, img.alphaInfo != .noneSkipFirst, img.alphaInfo != .noneSkipLast else { return nil }
        // 缩到一半大小看透明度（快）
        let w = img.width / 2, h = img.height / 2
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let ptr = ctx.data else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = ptr.bindMemory(to: UInt8.self, capacity: w * h * 4)
        // 画进 CGContext 后第 0 行是最上面一行
        var clear = [Bool](repeating: false, count: w * h)
        var n = 0
        for i in 0..<(w * h) where px[i * 4 + 3] < 10 { clear[i] = true; n += 1 }
        guard n > w * h / 100 else { return nil }   // 透明的不到 1%：不算合拍模板
        // 最大的整块透明矩形 = 透明框
        var hgt = [Int](repeating: 0, count: w)
        var best = (area: 0, x0: 0, y0: 0, x1: 0, y1: 0)
        for y in 0..<h {
            for x in 0..<w { hgt[x] = clear[y * w + x] ? hgt[x] + 1 : 0 }
            var st: [(Int, Int)] = []
            for x in 0...w {
                let cur = x < w ? hgt[x] : 0
                var s = x
                while let last = st.last, last.1 >= cur {
                    st.removeLast(); s = last.0
                    let ar = last.1 * (x - s)
                    if ar > best.area { best = (ar, s, y - last.1 + 1, x, y + 1) }
                }
                st.append((s, cur))
            }
        }
        guard best.area > 0 else { return nil }
        // 和透明框连在一起的整块透明区域
        var seen = [Bool](repeating: false, count: w * h)
        var q = [(best.x0 + best.x1) / 2 + (best.y0 + best.y1) / 2 * w]
        seen[q[0]] = true
        var ax0 = w, ay0 = h, ax1 = 0, ay1 = 0, k = 0
        while k < q.count {
            let i = q[k]; k += 1
            let x = i % w, y = i / w
            ax0 = min(ax0, x); ay0 = min(ay0, y); ax1 = max(ax1, x + 1); ay1 = max(ay1, y + 1)
            for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, y > 0 ? i - w : -1, y < h - 1 ? i + w : -1] where j >= 0 && clear[j] && !seen[j] {
                seen[j] = true; q.append(j)
            }
        }
        let sx = size.width / CGFloat(w), sy = size.height / CGFloat(h)
        var it = HPItem(url: u)
        it.size = size
        it.box = CGRect(x: CGFloat(best.x0) * sx, y: CGFloat(best.y0) * sy, width: CGFloat(best.x1 - best.x0) * sx, height: CGFloat(best.y1 - best.y0) * sy).integral
        it.area = CGRect(x: CGFloat(ax0) * sx, y: CGFloat(ay0) * sy, width: CGFloat(ax1 - ax0) * sx, height: CGFloat(ay1 - ay0) * sy).integral
        // 往外多铺 3 像素：边缘半透明的那一圈也垫上素材，不会露出细黑线（外面不透明的地方会盖住）
        let frame = CGRect(origin: .zero, size: size)
        it.box = it.box.insetBy(dx: -3, dy: -3).intersection(frame)
        it.area = it.area.union(it.box)
        it.dur = dur
        it.fps = Double(vt.nominalFrameRate > 1 ? vt.nominalFrameRate : 30)
        return it
    }

    // MARK: 拼好的时间线
    static func hpBuild(_ it: HPItem) -> (AVMutableComposition, AVMutableVideoComposition)? {
        guard let mu = it.mat else { return nil }
        let ta = AVURLAsset(url: it.url)
        guard let tv = ta.tracks(withMediaType: .video).first else { return nil }
        let comp = AVMutableComposition()
        let full = CMTimeRange(start: .zero, duration: ta.duration)
        guard let ctv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? ctv.insertTimeRange(CMTimeRange(start: .zero, duration: tv.timeRange.duration), of: tv, at: .zero)) != nil else { return nil }
        ctv.preferredTransform = tv.preferredTransform
        for at in ta.tracks(withMediaType: .audio) {
            if let c = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try? c.insertTimeRange(CMTimeRange(start: .zero, duration: min(at.timeRange.duration, full.duration)), of: at, at: .zero)
            }
        }
        let ins = HPInstruction(range: CMTimeRange(start: .zero, duration: comp.duration))
        ins.tpl = ctv.trackID
        ins.tplTransform = tv.preferredTransform
        ins.size = it.size
        ins.box = it.box; ins.area = it.area.union(it.box)
        ins.scale = it.scale; ins.dx = it.dx; ins.dy = it.dy; ins.flip = it.flip; ins.crop = it.crop
        if AppDelegate.hpImageExts.contains(mu.pathExtension.lowercased()) {
            guard let img = CIImage(contentsOf: mu, options: [.applyOrientationProperty: true]) else { return nil }
            ins.still = img
        } else {
            let ma = AVURLAsset(url: mu)
            guard let mv = ma.tracks(withMediaType: .video).first, mv.timeRange.duration.seconds > 0.05,
                  let cmv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            // 素材静音（不放它的声音）；比合拍视频短就从头循环
            // 从素材第 mstart 秒开始放，放到素材结尾后从头循环
            var t = CMTime.zero
            let md = mv.timeRange.duration
            var from = CMTime(seconds: max(0, min(it.mstart, md.seconds - 0.1)), preferredTimescale: 600)
            while t < comp.duration {
                let d = min(md - from, comp.duration - t)
                if d.seconds <= 0.001 { from = .zero; continue }
                if (try? cmv.insertTimeRange(CMTimeRange(start: mv.timeRange.start + from, duration: d), of: mv, at: t)) == nil { break }
                t = t + d; from = .zero
            }
            ins.mat = cmv.trackID
            ins.matTransform = mv.preferredTransform
        }
        ins.requiredSourceTrackIDs = [ins.tpl, ins.mat].compactMap { $0 }.map { NSNumber(value: $0) }
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = HPCompositor.self
        vc.renderSize = it.size
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(it.fps.rounded()))
        vc.instructions = [ins]
        return (comp, vc)
    }

    /// 配好素材的：出一张合成后的小图，看看放得对不对
    func hpThumbs() {
        let list = AppDelegate.hp.enumerated().filter { $0.element.mat != nil && $0.element.thumb == nil }.map { ($0.offset, $0.element) }
        guard !list.isEmpty else { return }
        AppDelegate.hpQueue.async {
            for (i, it) in list {
                guard let (comp, vc) = AppDelegate.hpBuild(it) else {
                    DispatchQueue.main.async { if AppDelegate.hp.indices.contains(i) { AppDelegate.hp[i].st = "素材打不开"; self.hpSend() } }
                    continue
                }
                let g = AVAssetImageGenerator(asset: comp)
                g.videoComposition = vc
                g.maximumSize = CGSize(width: 360, height: 360)
                g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
                var s: String?
                if let img = try? g.copyCGImage(at: CMTime(seconds: min(2, it.dur / 2), preferredTimescale: 600), actualTime: nil) {
                    let rep = NSBitmapImageRep(cgImage: img)
                    if let d = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) { s = "data:image/jpeg;base64," + d.base64EncodedString() }
                }
                DispatchQueue.main.async {
                    guard AppDelegate.hp.indices.contains(i), AppDelegate.hp[i].mat == it.mat else { return }
                    AppDelegate.hp[i].thumb = s ?? ""
                    self.hpSend()
                }
            }
        }
    }

    static var hpDurCache: [URL: Double] = [:]
    static func hpMatDur(_ u: URL) -> Double {
        if let d = hpDurCache[u] { return d }
        let d = hpImageExts.contains(u.pathExtension.lowercased()) ? 0 : AVURLAsset(url: u).duration.seconds
        hpDurCache[u] = d.isFinite ? d : 0
        return hpDurCache[u]!
    }
    static func hpN(_ a: Any?) -> Double? { (a as? NSNumber)?.doubleValue }

    /// 改素材的大小、位置、开始时间；all = 同样的设置用到所有配了素材的
    func hpSet(_ b: [String: Any]) {
        guard !AppDelegate.hpBusy, let i = b["i"] as? Int, AppDelegate.hp.indices.contains(i) else { return }
        var it = AppDelegate.hp[i]
        if let v = AppDelegate.hpN(b["scale"]) { it.scale = min(5, max(0.2, v)) }
        if let v = AppDelegate.hpN(b["dx"]) { it.dx = v }
        if let v = AppDelegate.hpN(b["dy"]) { it.dy = v }
        if let v = AppDelegate.hpN(b["mstart"]) { it.mstart = max(0, v) }
        if let v = b["flip"] as? Bool { it.flip = v }
        if let v = b["crop"] as? [Any], v.count == 4 { it.crop = v.map { min(0.45, max(0, AppDelegate.hpN($0) ?? 0)) } }
        let targets = (b["all"] as? Bool) == true ? Array(AppDelegate.hp.indices) : [i]
        for k in targets {
            AppDelegate.hp[k].scale = it.scale; AppDelegate.hp[k].dx = it.dx; AppDelegate.hp[k].dy = it.dy; AppDelegate.hp[k].flip = it.flip; AppDelegate.hp[k].crop = it.crop
            if k == i { AppDelegate.hp[k].mstart = it.mstart }
            AppDelegate.hp[k].thumb = nil; AppDelegate.hp[k].out = nil
            if AppDelegate.hp[k].st.hasPrefix("已导出") { AppDelegate.hp[k].st = "" }
        }
        hpSend(); hpThumbs()
    }

    /// 编辑时的预览：按网页传来的设置（还没保存的也行）出一帧
    static var hpFrameSeq = 0
    func hpFrame(_ b: [String: Any]) {
        guard let i = b["i"] as? Int, AppDelegate.hp.indices.contains(i) else { return }
        var it = AppDelegate.hp[i]
        if let v = AppDelegate.hpN(b["scale"]) { it.scale = min(5, max(0.2, v)) }
        if let v = AppDelegate.hpN(b["dx"]) { it.dx = v }
        if let v = AppDelegate.hpN(b["dy"]) { it.dy = v }
        if let v = AppDelegate.hpN(b["mstart"]) { it.mstart = max(0, v) }
        if let v = b["flip"] as? Bool { it.flip = v }
        if let v = b["crop"] as? [Any], v.count == 4 { it.crop = v.map { min(0.45, max(0, AppDelegate.hpN($0) ?? 0)) } }
        let t = AppDelegate.hpN(b["t"]) ?? 0, id = b["id"] as? Int ?? 0
        AppDelegate.hpFrameSeq += 1
        let seq = AppDelegate.hpFrameSeq
        AppDelegate.hpQueue.async {
            guard seq == AppDelegate.hpFrameSeq else { return }   // 拖动时只画最新的一帧
            var img: String?
            if it.mat != nil, let (comp, vc) = AppDelegate.hpBuild(it) {
                let g = AVAssetImageGenerator(asset: comp)
                g.videoComposition = vc
                g.maximumSize = CGSize(width: 720, height: 720)
                g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30); g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
                if let cg = try? g.copyCGImage(at: CMTime(seconds: min(max(0, t), max(0, it.dur - 0.05)), preferredTimescale: 600), actualTime: nil),
                   let d = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
                    img = "data:image/jpeg;base64," + d.base64EncodedString()
                }
            } else {
                // 还没配素材：只看合拍视频本身
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: it.url))
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: 720, height: 720)
                if let cg = try? g.copyCGImage(at: CMTime(seconds: max(0, t), preferredTimescale: 600), actualTime: nil),
                   let d = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                    img = "data:image/png;base64," + d.base64EncodedString()
                }
            }
            self.mkReply("hpFrameR", ["i": i, "id": id, "t": t, "img": img ?? ""])
        }
    }

    // MARK: 导出
    func hpExport() {
        guard !AppDelegate.hpBusy else { return }
        let todo = AppDelegate.hp.indices.filter { AppDelegate.hp[$0].mat != nil }
        guard !todo.isEmpty else { jsToast("还没有配素材：先点「选素材文件夹」或每条的「选素材」"); return }
        AppDelegate.hpBusy = true; AppDelegate.hpStop = false
        for i in todo { AppDelegate.hp[i].st = "排队中"; AppDelegate.hp[i].p = 0 }
        hpSend()
        AppDelegate.hpQueue.async {
            var ok = 0, bad: [String] = []
            for i in todo {
                if AppDelegate.hpStop { break }
                let it = AppDelegate.hp[i]
                DispatchQueue.main.async { AppDelegate.hp[i].st = "导出中"; self.hpSend() }
                let r = self.hpExportOne(it) { p in DispatchQueue.main.async { AppDelegate.hp[i].p = p; self.hpSend() } }
                DispatchQueue.main.async {
                    if let o = r.0 { AppDelegate.hp[i].out = o; AppDelegate.hp[i].st = "已导出：" + o.lastPathComponent; AppDelegate.hp[i].p = 1 }
                    else { AppDelegate.hp[i].st = r.1 ?? "失败"; AppDelegate.hp[i].p = -1 }
                    self.hpSend()
                }
                if r.0 != nil { ok += 1 } else if !AppDelegate.hpStop { bad.append(it.url.lastPathComponent) }
            }
            DispatchQueue.main.async {
                AppDelegate.hpBusy = false
                for i in AppDelegate.hp.indices where AppDelegate.hp[i].st == "排队中" { AppDelegate.hp[i].st = ""; AppDelegate.hp[i].p = -1 }
                self.hpSend()
                self.jsToast(AppDelegate.hpStop ? "已停止，导出了 \(ok) 个" : "合拍导出完成 \(ok) 个" + (bad.isEmpty ? "" : "，失败：" + bad.joined(separator: "、")), ms: 5000)
            }
        }
    }

    /// 导出一条：和合拍视频同一个文件夹、同名 .mp4（已有同名文件就先移到废纸篓）
    func hpExportOne(_ it: HPItem, progress: @escaping (Double) -> Void) -> (URL?, String?) {
        guard let (comp, vc) = AppDelegate.hpBuild(it) else { return (nil, "素材打不开") }
        let dir = it.url.deletingLastPathComponent()
        let base = it.url.deletingPathExtension().lastPathComponent
        let out = dir.appendingPathComponent(base + ".mp4")
        let tmp = dir.appendingPathComponent(".\(base).合拍中.mp4")
        try? FileManager.default.removeItem(at: tmp)
        guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { return (nil, "导出失败") }
        ex.outputURL = tmp; ex.outputFileType = .mp4; ex.videoComposition = vc
        ex.shouldOptimizeForNetworkUse = true
        AppDelegate.hpSession = ex
        let sem = DispatchSemaphore(value: 0)
        ex.exportAsynchronously { sem.signal() }
        while sem.wait(timeout: .now() + 0.5) == .timedOut { progress(Double(ex.progress)) }
        AppDelegate.hpSession = nil
        guard ex.status == .completed else {
            try? FileManager.default.removeItem(at: tmp)
            return (nil, ex.status == .cancelled ? "已停止" : "导出失败：" + (ex.error?.localizedDescription ?? ""))
        }
        if FileManager.default.fileExists(atPath: out.path) {
            if (try? FileManager.default.trashItem(at: out, resultingItemURL: nil)) == nil { try? FileManager.default.removeItem(at: out) }
        }
        do { try FileManager.default.moveItem(at: tmp, to: out) } catch { return (nil, "保存失败：" + error.localizedDescription) }
        return (out, nil)
    }
}

// MARK: 合成器：素材铺满透明框，合拍视频盖在上面
final class HPInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    var requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    var tpl: CMPersistentTrackID?
    var mat: CMPersistentTrackID?
    var tplTransform = CGAffineTransform.identity
    var matTransform = CGAffineTransform.identity
    var still: CIImage?
    var size = CGSize.zero
    var box = CGRect.zero
    var area = CGRect.zero
    var scale = 1.0, dx = 0.0, dy = 0.0
    var flip = false, crop = [0.0, 0.0, 0.0, 0.0]
    init(range: CMTimeRange) { timeRange = range }
}

final class HPCompositor: NSObject, AVVideoCompositing {
    let sourcePixelBufferAttributes: [String: Any]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let requiredPixelBufferAttributesForRenderContext: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let ci = CIContext(options: [.cacheIntermediates: false])
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() {}

    static func orient(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a, t.b, t.c, t.d) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        default: return .up
        }
    }

    func startRequest(_ r: AVAsynchronousVideoCompositionRequest) {
        guard let ins = r.videoCompositionInstruction as? HPInstruction, let out = r.renderContext.newPixelBuffer() else {
            r.finish(with: NSError(domain: "hepai", code: 1)); return
        }
        let W = ins.size.width, H = ins.size.height
        // CoreImage 原点在左下角：把「左上角原点」的框翻过来
        func flip(_ rc: CGRect) -> CGRect { CGRect(x: rc.minX, y: H - rc.maxY, width: rc.width, height: rc.height) }
        var img = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
        var m: CIImage?
        if let s = ins.still { m = s }
        else if let id = ins.mat, let pb = r.sourceFrame(byTrackID: id) { m = CIImage(cvPixelBuffer: pb).oriented(HPCompositor.orient(ins.matTransform)) }
        if var m = m {
            m = m.transformed(by: CGAffineTransform(translationX: -m.extent.minX, y: -m.extent.minY))
            // 裁切（左、上、右、下；CoreImage 原点在左下角，上下要对调）
            let c = ins.crop.count == 4 ? ins.crop.map { CGFloat(min(0.45, max(0, $0))) } : [0, 0, 0, 0]
            let mw = m.extent.width, mh = m.extent.height
            m = m.cropped(to: CGRect(x: mw * c[0], y: mh * c[3], width: mw * (1 - c[0] - c[2]), height: mh * (1 - c[1] - c[3])))
            m = m.transformed(by: CGAffineTransform(translationX: -m.extent.minX, y: -m.extent.minY))
            // 水平翻转
            if ins.flip { m = m.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -m.extent.width, y: 0)) }
            let box = flip(ins.box), area = flip(ins.area)
            // 等比放大到刚好盖满框（不变形），对准框的中间
            // 再按用户设的大小缩放、挪位置（往下挪在 CoreImage 里是 y 变小）
            let s = max(box.width / m.extent.width, box.height / m.extent.height) * CGFloat(max(0.05, ins.scale))
            m = m.transformed(by: CGAffineTransform(scaleX: s, y: s))
            m = m.transformed(by: CGAffineTransform(translationX: box.midX + CGFloat(ins.dx) - m.extent.width / 2, y: box.midY - CGFloat(ins.dy) - m.extent.height / 2))
            img = m.cropped(to: area).composited(over: img)
        }
        if let id = ins.tpl, let pb = r.sourceFrame(byTrackID: id) {
            var t = CIImage(cvPixelBuffer: pb).oriented(HPCompositor.orient(ins.tplTransform))
            t = t.transformed(by: CGAffineTransform(translationX: -t.extent.minX, y: -t.extent.minY))
            img = t.composited(over: img)
        }
        ci.render(img, to: out, bounds: CGRect(x: 0, y: 0, width: W, height: H), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        r.finish(withComposedVideoFrame: out)
    }
}
