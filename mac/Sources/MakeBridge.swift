import AppKit
import AVFoundation

// 网页「成片」页面 ↔ 成片引擎

extension AppDelegate {
    static let makeQueue = DispatchQueue(label: "make.preview", qos: .userInitiated)
    static let thumbQueue = DispatchQueue(label: "make.thumbs", qos: .utility)
    static var wmImages: Set<String> { Set(UserDefaults.standard.stringArray(forKey: "wmImages") ?? []) }
    static var previewToken = 0
    static var exportCancel = false
    static var exporting = false

    func mkReply(_ fn: String, _ obj: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj), let js = String(data: d, encoding: .utf8) else { return }
        DispatchQueue.main.async { self.web.run("window.\(fn)&&\(fn)(\(js))") }
    }

    func decode<T: Decodable>(_ t: T.Type, _ any: Any?) -> T? {
        guard let any = any, JSONSerialization.isValidJSONObject(any) || any is [String: Any],
              let d = try? JSONSerialization.data(withJSONObject: any) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    /// 网页传来的设置 → MakeJob（只接受软件扫描到的视频）
    func makeJob(_ o: [String: Any], known: Set<String>) -> MakeJob? {
        let j = MakeJob()
        for c in o["clips"] as? [[String: Any]] ?? [] {
            if (c["kind"] as? String) == "gap" {
                // 删除后留下的空隙：黑屏、没声音
                var g = MakeClip(url: URL(fileURLWithPath: "/dev/null"), start: 0, end: 0, color: ColorAdj())
                g.isImage = true; g.isGap = true
                if let rs = c["ranges"] as? [[Any]] { g.manual = rs.filter { $0.count == 2 }.map { (AppDelegate.num($0[0]), AppDelegate.num($0[1])) } }
                j.clips.append(g); continue
            }
            guard let s = c["url"] as? String, known.contains(s), let u = URL(string: s), u.isFileURL else { continue }
            var mc = MakeClip(url: u, start: 0, end: 0, color: decode(ColorAdj.self, c["color"]) ?? ColorAdj())
            // 这条视频单独的小窗样式（只传改过的几项；以前只存形状的也认）
            var pr: [String: Any]? = c["pip"] as? [String: Any]
            if pr == nil, let ps = c["pipShape"] as? String { pr = ["shape": ps] }
            if var p = pr {
                p = p.filter { ["shape", "cx", "cy", "width", "aspect", "radius", "feather", "opacity", "zoom", "offsetY"].contains($0.key) }
                if let s = p["shape"] as? String, !["round", "rect", "ellipse", "circle", "heart"].contains(s) { p["shape"] = nil }
                if !p.isEmpty, let d = try? JSONSerialization.data(withJSONObject: p, options: [.sortedKeys]) {
                    mc.pipRaw = p; mc.pipShape = String(data: d, encoding: .utf8)
                }
            }
            if let vv = c["vol"] as? NSNumber { mc.vol = Float(min(2, max(0, vv.doubleValue))) }
            mc.xf = ClipXF.parse(c["xf"])
            mc.isImage = (c["kind"] as? String) == "image"
            mc.series = c["series"] as? String ?? ""
            if let v = c["vm"] as? String, v == "full" || v == "pip" { mc.vm = v }
            if let bs = c["breaths"] as? [[Any]] {
                mc.breaths = bs.filter { $0.count == 2 }.map { (AppDelegate.num($0[0]), AppDelegate.num($0[1])) }.filter { $0.1 - $0.0 >= 0.04 }
            }
            if let rs = c["ranges"] as? [[Any]] { mc.manual = rs.filter { $0.count == 2 }.map { (AppDelegate.num($0[0]), AppDelegate.num($0[1])) } }
            if let aa = c["aadj"] as? [[Any]] { mc.aadj = aa.filter { $0.count == 3 }.map { (AppDelegate.num($0[0]), max(-5, min(5, AppDelegate.num($0[1]))), max(-5, min(5, AppDelegate.num($0[2])))) } }
            j.clips.append(mc)
        }
        guard j.clips.contains(where: { !$0.isGap }) else { return nil }
        j.mode = o["mode"] as? String ?? "full"
        if let v = o["subsFull"] as? Bool { j.subsFull = v }
        if let v = o["subsPip"] as? Bool { j.subsPip = v }
        j.combined = (o["combined"] as? Bool) == true
        j.bgColor = decode(ColorAdj.self, o["bgColor"]) ?? ColorAdj()
        for (k, v) in o["bgColorBy"] as? [String: Any] ?? [:] { if let c = decode(ColorAdj.self, v) { j.bgColorBy[k] = c } }
        func fit(_ v: Any?) -> [Double]? { guard let a = v as? [Any], a.count == 3 else { return nil }; return a.map { AppDelegate.num($0) } }
        j.bgFit = fit(o["bgFit"]) ?? [1, 0, 0]
        for (k, v) in o["bgFitBy"] as? [String: Any] ?? [:] { if let f = fit(v) { j.bgFitBy[k] = f } }
        for (k, v) in o["bgBy"] as? [String: String] ?? [:] { if known.contains(v), let u = URL(string: v), u.isFileURL { j.bgBy[k] = u } }
        j.subEditsBy = o["subEditsBy"] as? [String: [String: String]] ?? [:]
        j.mute = (o["mute"] as? Bool) == true
        j.subEdits = o["subEdits"] as? [String: String] ?? [:]
        j.subX = o["subX"] as? [String: Any] ?? [:]
        j.subXBy = o["subXBy"] as? [String: [String: Any]] ?? [:]
        // 文案里的中文（翻译、备注）不要：只用外文配对、做字幕
        func clean(_ t: String) -> String { t == "__NONE__" ? t : ScriptAlign.stripCJK(t) }
        j.script = clean(o["script"] as? String ?? "")
        j.scriptBy = (o["scriptBy"] as? [String: String] ?? [:]).mapValues(clean)
        j.scripts = (o["scripts"] as? [String] ?? []).map(clean).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let ord = o["order"] as? [[Any]] { j.order = ord.filter { $0.count == 2 }.map { (Int(AppDelegate.num($0[0])), AppDelegate.num($0[1])) } }
        if let b = o["bg"] as? String, known.contains(b), let u = URL(string: b), u.isFileURL, FileManager.default.fileExists(atPath: u.path) { j.bg = u }   // 背景也只认软件自己知道的文件
        j.pip = decode(PipCfg.self, o["pip"]) ?? PipCfg()
        j.layout = decode(LayoutCfg.self, o["layout"])
        // 额外轨道：只接受软件认识的文件（扫描到的视频、素材区里的文件、背景视频）
        j.layers = (decode([LayerItem].self, o["layers"]) ?? []).filter { $0.type == "t" || ($0.url.map { known.contains($0) } ?? false) }
        j.watermark = (decode([WMItem].self, o["watermark"]) ?? []).map { w in
            var w = w   // 图片水印只认在软件里选过的文件
            if let s = w.image, !(AppDelegate.wmImages.contains(s) && URL(string: s).map { FileManager.default.fileExists(atPath: $0.path) } == true) { w.image = nil; w.enabled = false }
            return w
        }
        if (o["subs"] as? Bool) == true {
            j.style = decode(SubStyle.self, o["style"]) ?? SubStyle()
            j.vk = o["vk"] as? [String: Any]
        }
        Maker.prepare(j, trim: (o["trim"] as? Bool) ?? true, normalize: (o["normalize"] as? Bool) ?? true)
        return j
    }

    /// 有缓存的识别结果就排好字幕
    func attachSubs(_ j: MakeJob) -> Bool {
        guard let st = j.style else { return true }
        if j.combined {
            Gladia.recoverParts(j)
            // 每个系列各自的识别结果，按系列在时间线上的位置排上去
            var all: [SubSeg] = [], ok = true
            for p in Maker.split(j) {
                p.job.style = st
                defer { if let si = p.job.scriptInfo { j.scriptInfoBy[p.name] = si } }
                if attachSubs(p.job) { all += p.job.subs.map { SubSeg(start: $0.start + p.start, end: $0.end + p.start, text: $0.text, words: $0.words.map { SubWord(word: $0.word, start: $0.start + p.start, end: $0.end + p.start) }, key: $0.key, part: p.name) } } else { ok = false }
            }
            j.subs = all
            return ok
        }
        guard let raw = Gladia.cached(j) else { j.style = nil; return false }
        // 贴了文案：字用文案的，时间用识别出来的
        // 这个系列手动选了「不用文案」：只用识别出的字，也不自动配对
        let noScript = j.script == "__NONE__"
        var script = noScript || j.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : j.script
        var pick: (Int, Double)? = nil
        if !noScript, script.isEmpty, !j.scripts.isEmpty, let p = ScriptAlign.pick(words: raw, from: j.scripts) { pick = p; script = j.scripts[p.0] }
        var words = raw.map { SubWord(word: Proper.fix($0.word), start: $0.start, end: $0.end) }   // Amém、Deus、Senhor、Jesus 首字母大写
        if !script.isEmpty {
            let r = ScriptAlign.alignStats(script: script, words: raw)
            words = r.words.map { SubWord(word: Proper.fix($0.word), start: $0.start, end: $0.end) }
            var info: [String: Any] = ["matched": r.matched, "total": r.total]
            if let p = pick { info["pick"] = p.0; info["sim"] = p.1 }
            j.scriptInfo = info
        } else if !j.scripts.isEmpty { j.scriptInfo = noScript ? ["off": true] : ["none": true] }
        let total = j.clips.reduce(0) { $0 + $1.ranges.reduce(0) { $0 + ($1.1 - $1.0) } }
        let vks = j.vk.map { VKStyle(d: $0) }
        var segs = vks.map { VKSub.segments(words, st: $0, total: total) } ?? Gladia.segments(words, style: st, canvasWidth: Double(j.size.width), total: total)
        for i in segs.indices { segs[i].key = String(format: "%.2f", segs[i].start) }   // 原来的开始时间 = 这一屏的身份，改字 / 改时间都按它对上
        func retext(_ sg: SubSeg, _ t: String) -> SubSeg {
            if let v = vks { var n = VKSub.retext(sg, text: t, st: v); n.key = sg.key; return n }
            var n = sg
            n.text = (Overlay.layout(t.replacingOccurrences(of: "\n", with: " "), style: st, width: CGFloat(Double(j.size.width) * st.wrapPercent)).first ?? [t]).joined(separator: "\n")
            if t.contains("\n") { n.text = t }
            return n
        }
        // 套用手动改过的字幕（按开始时间对上），改成空 = 删掉这一屏
        if !j.subEdits.isEmpty {
            segs = segs.compactMap { sg in
                guard let (_, txt) = j.subEdits.first(where: { abs((Double($0.key) ?? -9) - sg.start) < 0.06 }) else { return sg }
                let t = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { return nil }
                return retext(sg, t)
            }
        }
        // 两屏之间空不到 1.2 秒（换气、短停顿）：上一屏一直留到下一屏出来，不留空白
        if segs.count > 1 {
            for i in 0..<(segs.count - 1) {
                let gap = segs[i + 1].start - segs[i].end
                if gap > 0 && gap < 1.2 { segs[i].end = segs[i + 1].start }
            }
        }
        // 手动拖过的字幕时间：词的时间按比例挪进新的范围（跟读高亮还对得上）
        let times = j.subX["times"] as? [String: [Any]] ?? [:]
        if !times.isEmpty {
            for i in segs.indices {
                guard let k = segs[i].key, let v = times[k], v.count == 2 else { continue }
                let a = AppDelegate.num(v[0]), b = AppDelegate.num(v[1])
                guard b - a >= 0.1 else { continue }
                segs[i] = Self.retime(segs[i], a, b)
            }
        }
        // 新加的字幕
        for (n, ad) in (j.subX["adds"] as? [[String: Any]] ?? []).enumerated() {
            let a = AppDelegate.num(ad["s"]), b = AppDelegate.num(ad["e"])
            let t = (ad["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard b - a >= 0.1, !t.isEmpty else { continue }
            var sg = SubSeg(start: a, end: b, text: t)
            sg.words = [SubWord(word: t, start: a, end: b)]
            sg = retext(sg, t); sg.start = a; sg.end = b; sg.key = "+\(n)"
            segs.append(sg)
        }
        segs.sort { $0.start < $1.start }
        // 去掉每屏最后的逗号句号
        if (j.vk?["strip_end_punct"] as? Bool) == true {
            for i in segs.indices {
                var t = segs[i].text
                while let c = t.last, ",.，。、;；".contains(c) { t.removeLast() }
                segs[i].text = t
                if var w = segs[i].words.last { while let c = w.word.last, ",.，。、;；".contains(c), w.word.count > 1 { w.word.removeLast() }; segs[i].words[segs[i].words.count - 1] = w }
            }
        }
        // 去掉所有标点（逗号、句号、问号、感叹号、引号、括号、破折号…）；单词中间的连字符、撇号保留（dê-lhe、d'água）
        if (j.vk?["strip_all_punct"] as? Bool) ?? false {
            for i in segs.indices {
                segs[i].text = segs[i].text.components(separatedBy: "\n").map { line in
                    line.split(separator: " ").map { Self.noPunct(String($0)) }.filter { !$0.isEmpty }.joined(separator: " ")
                }.filter { !$0.isEmpty }.joined(separator: "\n")
                segs[i].words = segs[i].words.compactMap { w in let t = Self.noPunct(w.word); return t.isEmpty ? nil : SubWord(word: t, start: w.start, end: w.end) }
            }
            segs = segs.filter { !$0.text.isEmpty }
        }
        j.subs = segs
        return true
    }

    static func noPunct(_ w: String) -> String {
        let cs = Array(w)
        var out = ""
        for (i, c) in cs.enumerated() {
            guard c.isPunctuation, !"%&@#".contains(c) else { out.append(c); continue }   // 10%、& 这类不算标点，留着
            // 两边都是字母的 - ' ’ 是单词的一部分，留着
            if "-'’".contains(c), i > 0, i < cs.count - 1, cs[i - 1].isLetter, cs[i + 1].isLetter { out.append(c) }
        }
        return out
    }

    static func retime(_ s: SubSeg, _ a: Double, _ b: Double) -> SubSeg {
        var n = s
        let d0 = max(0.01, s.end - s.start), k = (b - a) / d0
        n.words = s.words.map { SubWord(word: $0.word, start: a + ($0.start - s.start) * k, end: a + ($0.end - s.start) * k) }
        n.start = a; n.end = b
        return n
    }

    func mkHandle(_ cmd: String, _ body: [String: Any]) {
        switch cmd {
        case "mkInit":
            keyInfo(); outDirInfo()
        case "mkChooseOut":
            // 选导出到哪个文件夹（只认在选择框里选的，网页不能自己指定路径）
            let p = NSOpenPanel()
            p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true; p.allowsMultipleSelection = false
            p.prompt = "导出到这里"; p.message = "选择导出视频放在哪个文件夹"
            if let d = AppDelegate.exportDir { p.directoryURL = d }
            p.beginSheetModal(for: window) { r in
                self.window.makeFirstResponder(self.web)
                guard r == .OK, let u = p.url else { return }
                UserDefaults.standard.set(u.path, forKey: "exportDir")
                self.outDirInfo()
            }
        case "mkAutoCut":
            // 按用户习惯自动剪：算出每条要保留的段落，交给网页存（存成手动剪的，能撤销）
            let known = allKnown()
            let items = (body["items"] as? [[String: Any]] ?? []).compactMap { it -> (String, URL)? in
                guard let k = it["key"] as? String, let s = it["url"] as? String, known.contains(s), let u = URL(string: s), u.isFileURL else { return nil }
                return (k, u)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                var res: [[String: Any]] = []
                for (i, (k, u)) in items.enumerated() {
                    if let r = HabitCut.ranges(u) { res.append(["key": k, "ranges": r.map { [$0.0, $0.1] }]) }
                    if i % 10 == 9 { DispatchQueue.main.async { self.jsToast("正在按习惯自动剪 \(i + 1) / \(items.count)") } }
                }
                DispatchQueue.main.async { self.mkReply("mkAutoCutR", ["items": res, "n": items.count]) }
            }
        case "mkOutReset":
            UserDefaults.standard.removeObject(forKey: "exportDir"); outDirInfo()
        case "mkOutReveal":
            if let d = AppDelegate.exportDir { NSWorkspace.shared.activateFileViewerSelecting([d]) }
        case "mkSetKey":
            // 添加一个密钥（已经有的不重复加）
            if let k = (body["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
                var a = Keychain.keys()
                if !a.contains(k) { a.append(k); Keychain.setKeys(a) }
            }
            keyInfo()
        case "mkDelKey":
            var a = Keychain.keys()
            let i = Int(AppDelegate.num(body["i"]))
            if a.indices.contains(i) {
                a.remove(at: i); Keychain.setKeys(a)
                if Keychain.current >= i, Keychain.current > 0 { Keychain.current -= 1 }
            }
            keyInfo()
        case "mkBgList":
            mkBgList(body)
        case "mkChooseBgDir":
            // 选背景文件夹：按编号自动对应系列，同时放进素材区的「背景」文件夹
            let p = NSOpenPanel()
            p.canChooseFiles = false; p.canChooseDirectories = true; p.allowsMultipleSelection = false
            p.message = "选择放背景视频的文件夹（文件名 01 / 1 对应系列 1）"
            p.beginSheetModal(for: window) { r in
                self.window.makeFirstResponder(self.web)
                guard r == .OK, let u = p.url else { return }
                UserDefaults.standard.set(u.path, forKey: "bgDir")
                self.mkBgList(body)
                self.mkPoolProcess([u])
            }
        case "mkResetBgDir":
            UserDefaults.standard.removeObject(forKey: "bgDir")
            mkBgList(body)
        case "mkChooseWM":
            mkChooseWM()
        case "mkChooseBg":
            mkChooseBg(body)
        case "mkPreview":
            mkPreview(body)
        case "mkSubs":
            mkSubs(body)
        case "mkExport":
            mkExport(body)
        case "mkPlay":
            mkPlay(body)
        case "mkPlayerRect":
            if let v = AppDelegate.overlay, let r = body["rect"] as? [String: Any] { mkPlace(v, r, body["clip"] as? [String: Any]) }
        case "mkPause":
            mkStop(report: true)
        case "mkSeek":
            // 播放中挪时间码：跳过去接着播，不暂停
            // 上一次跳转没完成就先记下目标，完成后再跳（连续拖的时候画面一直在更新，而不是一直被打断）
            if AppDelegate.player != nil { mkChainSeek(max(0, AppDelegate.num(body["t"]))) }
        case "mkRate":
            mkSetRate(AppDelegate.num(body["rate"]))
        case "mkStopPlay":
            mkStop(report: false)
        case "mkCancel":
            AppDelegate.exportCancel = true
        case "mkMode":
            AppDelegate.dropToPool = (body["on"] as? Bool) == true
        case "mkPoolAdd":
            mkPoolAdd()
        case "mkPoolRemove":
            if let u = body["url"] as? String { AppDelegate.poolKnown.remove(u); poolSave() }
        case "mkPoolCheck":
            // 网页里记的素材：软件这边没有记录的就不认
            let us = body["urls"] as? [String] ?? []
            let known = allKnown()
            let ok = us.filter { known.contains($0) && URL(string: $0).map { FileManager.default.fileExists(atPath: $0.path) } == true }
            mkReply("mkPoolOK", ["urls": ok])
        case "mkProbe":
            mkProbe(body)
        case "mkWave":
            // 检查界面的音波：每 40 毫秒一个点（0…1）
            guard let us = body["url"] as? String, allKnown().contains(us), let u = URL(string: us), u.isFileURL else { break }
            DispatchQueue.global(qos: .userInitiated).async {
                let r = AudioScan.scan(u)
                let pk = r.peaks.map { (Double($0) * 100).rounded() / 100 }
                // 自动切的气口（和剪辑界面同一套规则）：开头、结尾的安静 + 中间超过 0.60 秒的停顿
                var auto: [[Double]] = []
                if r.start >= 0.08 { auto.append([0, r.start]) }
                auto += r.gaps.map { [$0.0, $0.1] }
                if r.duration - r.end >= 0.08 { auto.append([r.end, r.duration]) }
                self.mkReply("qaWave", ["url": us, "peaks": pk, "auto": auto])
            }
        case "mkThumbs":
            // 剪辑时间线视频轨的缩略图：每条视频按固定间隔取一串小图
            guard let us = body["url"] as? String, allKnown().contains(us), let u = URL(string: us), u.isFileURL else { break }
            AppDelegate.thumbQueue.async {
                let a = AVURLAsset(url: u)
                let d = CMTimeGetSeconds(a.duration)
                guard d.isFinite, d > 0 else { self.mkReply("mkThumbsR", ["url": us, "step": 1, "imgs": []]); return }
                let n = max(2, min(60, Int((d / 0.5).rounded(.up))))
                let step = d / Double(n)
                let g = AVAssetImageGenerator(asset: a); g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: 200, height: 200)
                let tol = CMTime(seconds: step / 2, preferredTimescale: 600)
                g.requestedTimeToleranceBefore = tol; g.requestedTimeToleranceAfter = tol
                var imgs: [String] = []
                for i in 0..<n {
                    let t = CMTime(seconds: min(d - 0.05, (Double(i) + 0.5) * step), preferredTimescale: 600)
                    if let cg = try? g.copyCGImage(at: t, actualTime: nil) { imgs.append(AppDelegate.jpegURL(cg)) } else { imgs.append(imgs.last ?? "") }
                }
                self.mkReply("mkThumbsR", ["url": us, "step": step, "imgs": imgs])
            }
        case "mkFrames":
            // 切口精修：取几张精确到帧的大图（视频按时间取；图片直接缩小；取不到的给空）
            let req = body["req"] as? Int ?? 0
            let items = (body["items"] as? [[String: Any]]) ?? []
            let known = allKnown()
            AppDelegate.thumbQueue.async {
                var imgs: [String] = []
                for it in items {
                    guard let us = it["url"] as? String, known.contains(us), let u = URL(string: us), u.isFileURL else { imgs.append(""); continue }
                    let a = AVURLAsset(url: u)
                    if !a.tracks(withMediaType: .video).isEmpty {
                        let g = AVAssetImageGenerator(asset: a); g.appliesPreferredTrackTransform = true
                        g.maximumSize = CGSize(width: 640, height: 640)
                        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
                        let d = CMTimeGetSeconds(a.duration)
                        let t = max(0, min(d.isFinite ? d - 0.001 : 1e9, AppDelegate.num(it["t"])))
                        if let cg = try? g.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 6000), actualTime: nil) { imgs.append(AppDelegate.jpegURL(cg)); continue }
                    }
                    if let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                       let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) {
                        imgs.append(AppDelegate.jpegURL(cg)); continue
                    }
                    imgs.append("")
                }
                self.mkReply("mkFramesR", ["req": req, "imgs": imgs])
            }
        case "mkReveal":
            // 只打开导出过的文件夹 / 选过的导出位置，网页传来的其它路径不认
            if let p = body["path"] as? String, AppDelegate.exportedDirs.contains(p) || p == AppDelegate.exportDir?.path {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
            }
        default: break
        }
    }

    // MARK: 素材区
    static var poolKnown: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "mkPool") ?? [])
    static var dropToPool = false
    func poolSave() { UserDefaults.standard.set(Array(AppDelegate.poolKnown), forKey: "mkPool") }
    func allKnown() -> Set<String> { knownURLs.union(knownBg).union(AppDelegate.poolKnown) }

    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "gif", "tif", "tiff", "bmp"]
    static let audioExts: Set<String> = ["mp3", "m4a", "wav", "aac", "aif", "aiff", "flac", "caf"]
    static let movieExts: Set<String> = ["mp4", "mov", "m4v"]

    func mkPoolAdd() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .movie, .audio]
        p.message = "选择要放进素材区的图片、视频、音乐（可以多选，也可以选文件夹）"
        p.beginSheetModal(for: window) { r in
            self.window.makeFirstResponder(self.web)
            guard r == .OK else { return }
            self.mkPoolProcess(p.urls)
        }
    }

    /// 拖进来 / 选进来的文件 → 素材（类型、时长、缩略图）
    func mkPoolProcess(_ urls: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async {
            var files: [URL] = []
            for u in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    let names = ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).filter { !$0.hasPrefix(".") }
                        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    files += names.map { u.appendingPathComponent($0) }
                } else { files.append(u) }
            }
            var items: [[String: Any]] = []
            for f in files {
                let ext = f.pathExtension.lowercased()
                let kind = AppDelegate.imageExts.contains(ext) ? "image" : AppDelegate.audioExts.contains(ext) ? "audio" : AppDelegate.movieExts.contains(ext) ? "video" : ""
                guard !kind.isEmpty else { continue }
                var it: [String: Any] = ["url": f.absoluteString, "name": f.lastPathComponent, "kind": kind]
                if kind == "image" {
                    if let src = CGImageSourceCreateWithURL(f as CFURL, nil),
                       let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                                                            kCGImageSourceThumbnailMaxPixelSize: 240] as CFDictionary) {
                        it["thumb"] = AppDelegate.jpegURL(cg)
                    } else { continue }
                    it["dur"] = 0
                } else {
                    let a = AVURLAsset(url: f)
                    let d = CMTimeGetSeconds(a.duration)
                    guard d.isFinite, d > 0 else { continue }
                    it["dur"] = d
                    if kind == "video" {
                        let g = AVAssetImageGenerator(asset: a); g.appliesPreferredTrackTransform = true
                        g.maximumSize = CGSize(width: 240, height: 240)
                        if let cg = try? g.copyCGImage(at: CMTime(seconds: min(0.5, d / 2), preferredTimescale: 600), actualTime: nil) { it["thumb"] = AppDelegate.jpegURL(cg) }
                    }
                }
                items.append(it)
            }
            DispatchQueue.main.async {
                for it in items { if let u = it["url"] as? String { AppDelegate.poolKnown.insert(u) } }
                self.poolSave()
                if items.isEmpty { self.jsToast("没有可以用的图片、视频或音乐") }
                self.mkReply("mkPoolAdded", ["items": items])
            }
        }
    }

    static func jpegURL(_ cg: CGImage) -> String {
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let d = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { return "" }
        return "data:image/jpeg;base64," + d.base64EncodedString()
    }

    /// 查视频 / 音乐有多长（拖到叠加轨时用）
    func mkProbe(_ body: [String: Any]) {
        let known = allKnown()
        let us = (body["urls"] as? [String] ?? []).filter { known.contains($0) }
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [String: Double] = [:]
            for s in us { if let u = URL(string: s) { let d = CMTimeGetSeconds(AVURLAsset(url: u).duration); if d.isFinite { out[s] = d } } }
            self.mkReply("mkProbed", ["durs": out, "tag": body["tag"] ?? ""])
        }
    }

    /// 背景视频：视频所在文件夹的上一级里的「视频」文件夹
    func bgDir(for clipURL: String) -> URL? {
        // 自己选过背景文件夹就用它；没选过就用视频文件夹旁边的「视频」文件夹
        if let s = UserDefaults.standard.string(forKey: "bgDir"), FileManager.default.fileExists(atPath: s) { return URL(fileURLWithPath: s, isDirectory: true) }
        guard let u = URL(string: clipURL), u.isFileURL else { return nil }
        // 视频在 日期/动画/某次/1-1.mp4 时，依次找：动画/视频、日期/素材/视频、日期/视频
        let up1 = u.deletingLastPathComponent().deletingLastPathComponent(), up2 = up1.deletingLastPathComponent()
        let cands = [up1.appendingPathComponent("视频", isDirectory: true),
                     up2.appendingPathComponent("素材", isDirectory: true).appendingPathComponent("视频", isDirectory: true),
                     up2.appendingPathComponent("视频", isDirectory: true)]
        var isDir: ObjCBool = false
        return cands.first { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue } ?? cands[0]
    }

    func mkBgList(_ body: [String: Any]) {
        guard let dir = bgDir(for: body["clip"] as? String ?? "") else { return }
        let exts = videoExts
        // 在后台读文件夹：系统弹「是否允许访问」时不会卡住界面
        DispatchQueue.global(qos: .userInitiated).async {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { !$0.hasPrefix(".") && exts.contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            DispatchQueue.main.async {
                for n in names { self.knownBg.insert(dir.appendingPathComponent(n).absoluteString) }
                self.mkReply("mkBgList", ["dir": dir.path, "files": names.map { ["name": $0, "url": dir.appendingPathComponent($0).absoluteString] }])
            }
        }
    }

    /// 选一张图片当水印（PNG 透明底最好）
    func mkChooseWM() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        p.message = "选择水印图片（PNG 透明底效果最好）"
        p.beginSheetModal(for: window) { r in
            self.window.makeFirstResponder(self.web)
            guard r == .OK, let u = p.url else { return }
            var a = UserDefaults.standard.stringArray(forKey: "wmImages") ?? []
            if !a.contains(u.absoluteString) { a.append(u.absoluteString); UserDefaults.standard.set(a, forKey: "wmImages") }
            var thumb = ""
            if let src = CGImageSourceCreateWithURL(u as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 200] as CFDictionary) {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let d = rep.representation(using: .png, properties: [:]) { thumb = "data:image/png;base64," + d.base64EncodedString() }
            }
            self.mkReply("mkWMChosen", ["url": u.absoluteString, "name": u.lastPathComponent, "thumb": thumb])
        }
    }

    /// 自己选的导出文件夹（没选或文件夹已经不在了 = nil，用默认位置）
    static var exportDir: URL? {
        guard let p = UserDefaults.standard.string(forKey: "exportDir") else { return nil }
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue ? URL(fileURLWithPath: p, isDirectory: true) : nil
    }
    func outDirInfo() {
        let set = UserDefaults.standard.string(forKey: "exportDir")
        mkReply("mkOutDir", ["path": AppDelegate.exportDir?.path ?? "", "missing": set != nil && AppDelegate.exportDir == nil])
    }

    func mkChooseBg(_ body: [String: Any]) {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        if let d = bgDir(for: body["clip"] as? String ?? ""), FileManager.default.fileExists(atPath: d.path) { p.directoryURL = d }
        p.message = "选择这个系列的背景视频"
        p.beginSheetModal(for: window) { r in
            self.window.makeFirstResponder(self.web)
            guard r == .OK, let u = p.url else { return }
            self.knownBg.insert(u.absoluteString)
            self.mkReply("mkBgChosen", ["series": body["series"] ?? "", "url": u.absoluteString, "name": u.lastPathComponent])
        }
    }

    func mkPreview(_ body: [String: Any]) {
        AppDelegate.previewToken += 1
        let token = AppDelegate.previewToken
        let key = body["key"] as? String ?? ""
        let t = AppDelegate.num(body["t"])
        guard var jo = body["job"] as? [String: Any] else { return }
        if let b = jo["bg"] as? String, !knownBg.contains(b) && !knownURLs.contains(b) { jo["bg"] = nil }   // 背景也可以和人物视频放在同一个文件夹
        let known = allKnown()
        let scrub = (body["scrub"] as? Bool) == true
        let sig = AppDelegate.jobSig(jo)
        AppDelegate.makeQueue.async {
            guard token == AppDelegate.previewToken else { return }
            // 拖时间码：工程没变就不重新搭时间线，只取那一帧（快很多，画面能实时跟着动）
            if scrub, !sig.isEmpty, let c = AppDelegate.previewCache, c.sig == sig {
                var reply = c.base; reply["t"] = t
                let mw = CGFloat(min(1080, max(540, AppDelegate.num(body["maxW"]))))
                if let d = Maker.frame(c.built, at: t, maxWidth: mw, fast: true) { reply["img"] = "data:image/jpeg;base64," + d.base64EncodedString() }
                if token == AppDelegate.previewToken { self.mkReply("mkFrame", reply) }
                return
            }
            var reply: [String: Any] = ["key": key, "t": t]
            if let j = self.makeJob(jo, known: known) {
                let hasSubs = self.attachSubs(j)
                reply["needSubs"] = !hasSubs
                do {
                    let b = try Maker.build(j)
                    reply["duration"] = b.duration
                    reply["starts"] = b.clipStarts
                    reply["trims"] = j.clips.map { c in c.ranges.map { [$0.0, $0.1] } }
                    reply["segs"] = b.segs
                    if j.combined { reply["parts"] = Maker.split(j).map { ["name": $0.name, "start": $0.start, "end": $0.end] as [String: Any] } }
                    AppDelegate.previewCache = (sig, b, reply)
                    if (body["info"] as? Bool) == true {
                        reply["info"] = j.clips.map { ["dur": $0.duration, "auto": [$0.auto.0, $0.auto.1], "manual": $0.manual != nil, "br": ($0.breaths + $0.autoGaps).map { [$0.0, $0.1] },
                                                       "peaks": $0.peaks.map { (Double($0) * 100).rounded() / 100 }] as [String: Any] }
                        reply["subs"] = j.subs.map { ["start": $0.start, "end": $0.end, "text": $0.text, "k": $0.key ?? "", "p": $0.part ?? ""] }
                        reply["scriptInfo"] = j.scriptInfoBy
                    }
                    let mw = CGFloat(min(1080, max(540, AppDelegate.num(body["maxW"]))))
                    if token == AppDelegate.previewToken, let d = Maker.frame(b, at: t, maxWidth: mw) {
                        reply["img"] = "data:image/jpeg;base64," + d.base64EncodedString()
                    }
                } catch { reply["err"] = error.localizedDescription }
            } else { reply["err"] = "这个系列没有可用的视频" }
            if token == AppDelegate.previewToken { self.mkReply("mkFrame", reply) }
        }
    }

    /// 告诉页面存了几个密钥（只给末尾几位，不把整个密钥给页面）
    func keyInfo() {
        let a = Keychain.keys()
        mkReply("mkKeyInfo", ["hasKey": !a.isEmpty, "keys": a.map { "…" + String($0.suffix(4)) },
                              "cur": a.isEmpty ? 0 : min(Keychain.current, a.count - 1)])
    }

    /// 只识别字幕（给预览用；结果会缓存，导出时不再重复识别）
    func mkSubs(_ body: [String: Any]) {
        let key = body["key"] as? String ?? ""
        guard let jo = body["job"] as? [String: Any], let j = makeJob(jo, known: allKnown()) else { return }
        guard !Keychain.keys().isEmpty else { mkReply("mkSubsDone", ["key": key, "err": "还没填 Gladia 密钥"]); return }
        Gladia.recoverParts(j)
        let todo = j.combined ? Maker.split(j).map { $0.job }.filter { Gladia.cached($0) == nil } : (Gladia.cached(j) == nil ? [j] : [])
        if todo.isEmpty { mkReply("mkSubsDone", ["key": key]); return }
        Task {
            do {
                for (i, pj) in todo.enumerated() {
                    if todo.count > 1 { self.jsToast("正在识别字幕 \(i + 1) / \(todo.count)") }
                    _ = try await self.transcribe(pj)
                }
                self.mkReply("mkSubsDone", ["key": key])
            } catch { self.mkReply("mkSubsDone", ["key": key, "err": error.localizedDescription]) }
        }
    }

    func transcribe(_ j: MakeJob) async throws -> [SubWord] {
        if let c = Gladia.cached(j) { return c }
        let keys = Keychain.keys()
        if keys.isEmpty { throw BamError(msg: "还没填 Gladia 密钥") }
        let saveStyle = j.style; j.style = nil
        let b = try Maker.build(j)
        j.style = saveStyle
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dhks-\(UUID().uuidString).m4a")
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            Maker.exportAudio(b, to: tmp) { e in if let e = e { c.resume(throwing: e) } else { c.resume() } }
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        // 从上次能用的密钥开始；这个用完 / 失效就换下一个
        let start = min(Keychain.current, keys.count - 1)
        var words: [SubWord] = []
        var lastErr: Error?
        var done = false
        for n in 0..<keys.count {
            let i = (start + n) % keys.count
            do {
                words = try await Gladia.transcribe(audio: tmp, key: keys[i])
                if i != Keychain.current { Keychain.current = i; DispatchQueue.main.async { self.keyInfo() } }
                done = true; break
            } catch let e as GladiaKeyError {
                lastErr = e
                if keys.count > 1 { jsToast("第 \(i + 1) 个密钥（…\(keys[i].suffix(4))）\(e.msg)，换下一个") }
            }
        }
        if !done {
            throw BamError(msg: keys.count > 1 ? "\(keys.count) 个 Gladia 密钥都用不了（\(lastErr?.localizedDescription ?? "")），请在「字幕」里添加新的" : "\(lastErr?.localizedDescription ?? "Gladia 出错")，请在「字幕」里换一个密钥")
        }
        if words.isEmpty { throw BamError(msg: "Gladia 没识别出说话内容") }
        Gladia.store(j, words)
        return words
    }

    // MARK: 批量导出
    func mkExport(_ body: [String: Any]) {
        guard !AppDelegate.exporting else { jsToast("正在导出中，请等这一批完成"); return }
        let items = body["items"] as? [[String: Any]] ?? []
        guard !items.isEmpty else { return }
        AppDelegate.exporting = true
        AppDelegate.exportCancel = false
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd_HHmm"
        let stamp = df.string(from: Date())
        Task { @MainActor in
            var ok = 0, failed: [String] = [], dirs = Set<String>()
            for (i, it) in items.enumerated() {
                if AppDelegate.exportCancel { break }
                let key = it["key"] as? String ?? ""
                let name = (it["name"] as? String ?? "成片").replacingOccurrences(of: "/", with: "／").replacingOccurrences(of: ":", with: "：")
                func prog(_ stage: String, _ p: Double) {
                    self.mkReply("mkProgress", ["key": key, "i": i, "n": items.count, "stage": stage, "pct": p])
                }
                for ver in ["full", "pip"] {
                    guard (it[ver] as? Bool) == true, var jo = it["job"] as? [String: Any] else { continue }
                    if AppDelegate.exportCancel { break }
                    jo["mode"] = ver
                    jo["subs"] = (it[ver == "full" ? "subsFull" : "subsPip"] as? Bool) == true
                    if let b = jo["bg"] as? String, !knownBg.contains(b) && !knownURLs.contains(b) { jo["bg"] = nil }   // 背景也可以和人物视频放在同一个文件夹
                    let label = ver == "full" ? "全屏" : "溶图拼接"
                    let known = self.allKnown()
                    let jo2 = jo
                    let only = jo["only"] as? String
                    let built: MakeJob? = await Task.detached {
                        guard let full = self.makeJob(jo2, known: known) else { return nil }
                        guard full.combined, let only = only else { return full }
                        // 一条时间线上的所有系列：只拿这个系列那一段
                        return Maker.split(full).first(where: { $0.name == only })?.job
                    }.value
                    guard let j = built else { failed.append("\(name)（\(label)：没有可用的视频）"); continue }
                    let first = j.clips[0].url
                    let base = first.deletingLastPathComponent().deletingLastPathComponent()
                    // 识别过字幕就带字幕导出，没识别过就不带（导出时不再自动识别、不花钱）
                    if j.style != nil { _ = attachSubs(j) }
                    let out: URL
                    if let d = AppDelegate.exportDir {
                        // 自己选了导出位置：全屏的、有溶图拼接的分两个子文件夹放
                        out = d.appendingPathComponent(ver == "full" ? "全屏版/\(name).mp4" : "溶图拼接/\(name).mp4")
                    } else {
                        out = ver == "full"
                            ? base.appendingPathComponent("成品/\(name).mp4")
                            : base.appendingPathComponent("加字幕/\(stamp)_速剪坊/\(name).mp4")
                    }
                    do {
                        let b = try Maker.build(j)
                        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                            Maker.export(b, to: out, progress: { p in prog("\(label)：导出", p) }) { e in
                                if let e = e { c.resume(throwing: e) } else { c.resume() }
                            }
                        }
                        ok += 1
                        dirs.insert(out.deletingLastPathComponent().path); AppDelegate.exportedDirs.insert(out.deletingLastPathComponent().path)
                    } catch {
                        failed.append("\(name)（\(label)：\(error.localizedDescription)）")
                    }
                }
                prog("完成", 1)
            }
            AppDelegate.exporting = false
            self.mkReply("mkDone", ["ok": ok, "failed": failed, "dirs": Array(dirs), "cancelled": AppDelegate.exportCancel])
        }
    }
}

// MARK: 剪辑页播放（系统播放器，盖在网页预览图的位置上）
final class PlayerOverlay: NSView {
    let layerP = AVPlayerLayer()
    var onClick: (() -> Void)?
    var onWheel: ((NSEvent) -> Void)?
    var inner: CGRect = .zero          // 画面在这个框里的位置（左上角为原点）
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layerP.videoGravity = .resizeAspect
        layer?.addSublayer(layerP)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); place() }
    func place() {
        let r = inner.width > 0 ? inner : CGRect(origin: .zero, size: bounds.size)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layerP.frame = CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        CATransaction.commit()
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func scrollWheel(with event: NSEvent) { onWheel?(event) }   // 滚轮交给网页处理（放大缩小）
    override var acceptsFirstResponder: Bool { false }
}

extension AppDelegate {
    static var player: AVPlayer?
    static var exportedDirs = Set<String>()   // 导出过的文件夹（「打开文件夹」按钮只认这些）
    static var previewCache: (sig: String, built: Maker.Built, base: [String: Any])?
    static var playWantT = 0.0
    static func jobSig(_ jo: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: jo, options: [.sortedKeys]) else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
    static var overlay: PlayerOverlay?
    static var timeObs: Any?
    static var endObs: NSObjectProtocol?
    static var loopObs: Any?
    static var revTimer: Timer?
    static var playToken = 0

    func mkPlay(_ body: [String: Any]) {
        mkStop(report: false)
        AppDelegate.playToken += 1
        let token = AppDelegate.playToken
        guard var jo = body["job"] as? [String: Any], let r = body["rect"] as? [String: Any] else { return }
        if let b = jo["bg"] as? String, !knownBg.contains(b) && !knownURLs.contains(b) { jo["bg"] = nil }   // 背景也可以和人物视频放在同一个文件夹
        let t = AppDelegate.num(body["t"])
        // 切口精修的循环试听：在 [a, b] 之间反复播放
        let loop: (Double, Double)? = { if let l = body["loop"] as? [Any], l.count == 2 { let a = AppDelegate.num(l[0]), b = AppDelegate.num(l[1]); return b - a > 0.2 ? (a, b) : nil }; return nil }()
        let known = allKnown()
        AppDelegate.playWantT = t
        let sig = AppDelegate.jobSig(jo)
        AppDelegate.makeQueue.async {
            // 预览时已经搭好的时间线直接拿来播（几百条视频时省掉好几秒）
            var built: Maker.Built? = nil
            if !sig.isEmpty, let c = AppDelegate.previewCache, c.sig == sig { built = c.built }
            if built == nil, let j = self.makeJob(jo, known: known) { _ = self.attachSubs(j); built = try? Maker.build(j) }
            guard let b = built else {
                DispatchQueue.main.async { if token == AppDelegate.playToken { self.mkReply("mkPaused", ["t": t]); self.jsToast("播放失败：没法搭好时间线") } }
                return
            }
            DispatchQueue.main.async {
                guard token == AppDelegate.playToken else { return }
                let item = AVPlayerItem(asset: b.comp)
                item.videoComposition = b.video
                item.audioMix = b.audio
                let p = AVPlayer(playerItem: item)
                let v = PlayerOverlay(frame: .zero)
                v.layerP.player = p
                v.onClick = { [weak self] in self?.mkStop(report: true) }
                v.onWheel = { [weak self] e in self?.web.scrollWheel(with: e) }
                self.mkPlace(v, r, body["clip"] as? [String: Any])
                self.web.addSubview(v)
                AppDelegate.overlay = v
                AppDelegate.player = p
                AppDelegate.timeObs = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] tm in
                    self?.mkReply("mkPlayTime", ["t": CMTimeGetSeconds(tm)])
                }
                AppDelegate.endObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    if let lp = loop { p.seek(to: CMTime(seconds: lp.0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in p.play() }; return }
                    self?.mkStop(report: true, atEnd: b.duration)
                }
                if let lp = loop, lp.1 < b.duration - 0.05 {
                    AppDelegate.loopObs = p.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: lp.1, preferredTimescale: 600))], queue: .main) {
                        p.seek(to: CMTime(seconds: lp.0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
                let start = t >= b.duration - 0.1 ? 0 : t
                p.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                    guard token == AppDelegate.playToken else { return }
                    p.play()
                    let rate = body["rate"] == nil ? 1 : AppDelegate.num(body["rate"])
                    if rate != 1 && rate != 0 { self.mkSetRate(rate) }
                    self.mkReply("mkPlaying", ["on": true])
                }
            }
        }
    }

    /// 把播放框放到网页预览图的位置；clip = 可见区域（放大时只露出这一块）
    func mkPlace(_ v: PlayerOverlay, _ r: [String: Any], _ c: [String: Any]?) {
        func rc(_ o: [String: Any]) -> CGRect { CGRect(x: AppDelegate.num(o["x"]), y: AppDelegate.num(o["y"]), width: AppDelegate.num(o["w"]), height: AppDelegate.num(o["h"])) }
        let img = rc(r), clip = c.map(rc) ?? img
        let y = web.isFlipped ? clip.minY : web.bounds.height - clip.maxY
        v.frame = CGRect(x: clip.minX, y: y, width: clip.width, height: clip.height)
        v.inner = CGRect(x: img.minX - clip.minX, y: img.minY - clip.minY, width: img.width, height: img.height)
        v.place()
    }

    /// 倍速播放；负数 = 倒放（一帧一帧往回跳，合成的视频系统没法直接倒放）
    func mkSetRate(_ r: Double) {
        guard let p = AppDelegate.player else { return }
        AppDelegate.revTimer?.invalidate(); AppDelegate.revTimer = nil
        if r > 0 { p.rate = Float(min(16, r)); return }
        p.pause()
        let step = 0.04 * min(16, -r)
        let tol = CMTime(value: 1, timescale: 24)
        AppDelegate.revTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            let t = CMTimeGetSeconds(p.currentTime()) - step
            if t <= 0 {
                p.seek(to: .zero)
                self?.mkStop(report: true, atEnd: 0)
                return
            }
            p.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
            self?.mkReply("mkPlayTime", ["t": t])
        }
    }

    static var seeking = false
    static var seekWant: Double? = nil
    func mkChainSeek(_ t: Double) {
        guard let p = AppDelegate.player else { return }
        if AppDelegate.seeking { AppDelegate.seekWant = t; return }
        AppDelegate.seeking = true
        p.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                AppDelegate.seeking = false
                if let w = AppDelegate.seekWant { AppDelegate.seekWant = nil; self?.mkChainSeek(w) }
            }
        }
    }

    func mkStop(report: Bool, atEnd: Double? = nil) {
        AppDelegate.seeking = false; AppDelegate.seekWant = nil
        AppDelegate.revTimer?.invalidate(); AppDelegate.revTimer = nil
        AppDelegate.playToken += 1
        guard let p = AppDelegate.player else {
            // 还在准备播放（时间线没搭好）就按了暂停：也要告诉网页已经停了，不然网页一直以为在播
            if report { mkReply("mkPaused", ["t": atEnd ?? AppDelegate.playWantT]) }
            return
        }
        let t = atEnd ?? CMTimeGetSeconds(p.currentTime())
        p.pause()
        if let o = AppDelegate.timeObs { p.removeTimeObserver(o) }
        if let e = AppDelegate.endObs { NotificationCenter.default.removeObserver(e) }
        if let o = AppDelegate.loopObs { p.removeTimeObserver(o) }
        AppDelegate.timeObs = nil; AppDelegate.endObs = nil; AppDelegate.loopObs = nil
        AppDelegate.overlay?.removeFromSuperview()
        AppDelegate.overlay = nil
        AppDelegate.player = nil
        if report { mkReply("mkPaused", ["t": t.isFinite ? t : 0]) }
    }
}
