import Foundation
import Security
import CryptoKit

// 字幕：用 Gladia 识别合成好的音频，得到每个词的时间，再按字幕样式断句分屏。
// 识别结果按「用了哪些视频、剪在哪里」缓存，同一个系列不会重复花钱识别。

struct SubWord: Codable { var word: String; var start: Double; var end: Double }

enum Keychain {
    static let service = "local.animation.quickreview.gladia"
    static func get() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ v: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        guard let v = v, !v.isEmpty else { return }
        var add = base; add[kSecValueData as String] = Data(v.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
    /// 可以存多个密钥（存成 JSON 数组；以前只存一个的也能读）
    static func keys() -> [String] {
        guard let s = get(), !s.isEmpty else { return [] }
        if s.hasPrefix("["), let d = s.data(using: .utf8), let a = try? JSONDecoder().decode([String].self, from: d) { return a.filter { !$0.isEmpty } }
        return [s]
    }
    static func setKeys(_ a: [String]) {
        if a.isEmpty { set(nil); return }
        set(String(data: (try? JSONEncoder().encode(a)) ?? Data(), encoding: .utf8))
    }
    /// 上次能用的是第几个（下次从它开始，不用每次都先撞一遍用完的）
    static var current: Int {
        get { UserDefaults.standard.integer(forKey: "gladiaKeyIdx") }
        set { UserDefaults.standard.set(newValue, forKey: "gladiaKeyIdx") }
    }
}

/// 这个密钥不能用了（失效 / 额度用完 / 太频繁），可以换下一个试
struct GladiaKeyError: LocalizedError {
    let msg: String
    var errorDescription: String? { msg }
}

enum Gladia {
    static let base = URL(string: "https://api.gladia.io")!

    static var cacheDir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("动画快审/字幕识别缓存", isDirectory: true)   // 数据文件夹沿用旧名（改名前的缓存还能用）
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// merged = true：同一条视频首尾相接的几段（标气口、切刀切开的）算成一段，声音一样就不用重新识别
    static func cacheKey(_ job: MakeJob, merged: Bool = true) -> String {
        var seq: [(Int, (Double, Double))] = []
        for x in Maker.sequence(job) {
            if merged, let l = seq.last, l.0 == x.0, abs(l.1.1 - x.1.0) < 0.011 { seq[seq.count - 1].1.1 = x.1.1 } else { seq.append(x) }
        }
        let s = seq.map { "\(job.clips[$0.0].url.path)|" + String(format: "%.2f-%.2f", $0.1.0, $0.1.1) }.joined(separator: "\n")
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24).description
    }

    static func cached(_ job: MakeJob) -> [SubWord]? {
        for k in [cacheKey(job), cacheKey(job, merged: false)] {   // 以前存的（没合并的）也认
            if let d = try? Data(contentsOf: cacheDir.appendingPathComponent(k + ".json")),
               let w = try? JSONDecoder().decode([SubWord].self, from: d) { return w }
        }
        return nil
    }

    /// 时间线上好几个系列、某些系列自己没有识别结果，但整条时间线以前一起识别过（比如以前这些视频算一个系列）：
    /// 从整条的结果里按每个系列的时间段切出来，存成这个系列的结果，不用重新识别、不花钱
    static func recoverParts(_ j: MakeJob) {
        guard j.combined else { return }
        let parts = Maker.split(j)
        guard parts.contains(where: { cached($0.job) == nil }), let all = cached(j) else { return }
        for p in parts where cached(p.job) == nil {
            let ws = all.filter { $0.start >= p.start - 0.01 && $0.start < p.end - 0.01 }
                .map { SubWord(word: $0.word, start: max(0, $0.start - p.start), end: max(0, $0.end - p.start)) }
            if !ws.isEmpty { store(p.job, ws) }
        }
    }

    static func store(_ job: MakeJob, _ w: [SubWord]) {
        if let d = try? JSONEncoder().encode(w) { try? d.write(to: cacheDir.appendingPathComponent(cacheKey(job) + ".json")) }
    }

    private static func request(_ path: String, method: String, key: String, json: [String: Any]? = nil,
                                body: Data? = nil, contentType: String? = nil) async throws -> [String: Any] {
        // 密钥只发给 Gladia 自己的地址（路径里带的编号来自服务器返回，防止被拼成别的网站）
        guard let url = URL(string: path, relativeTo: base), url.scheme == "https", url.host == base.host else { throw BamError(msg: "Gladia 地址不对") }
        var r = URLRequest(url: url, timeoutInterval: 300)
        r.httpMethod = method
        r.setValue(key, forHTTPHeaderField: "x-gladia-key")
        if let json = json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else if let body = body {
            r.setValue(contentType, forHTTPHeaderField: "Content-Type")
            r.httpBody = body
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if code == 401 || code == 403 { throw GladiaKeyError(msg: "Gladia 密钥不对或已失效") }
        if code == 402 || code == 429 { throw GladiaKeyError(msg: "Gladia 额度不够或请求太频繁（\(code)）") }
        if code >= 400 { throw BamError(msg: "Gladia 返回错误 \(code)：\((obj["message"] as? String) ?? String(data: data.prefix(200), encoding: .utf8) ?? "")") }
        return obj
    }

    /// 上传音频 → 发起识别 → 等结果
    static func transcribe(audio: URL, key: String, language: String = "pt") async throws -> [SubWord] {
        let boundary = "----dhks\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"audio.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(try Data(contentsOf: audio))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        let up = try await request("/v2/upload", method: "POST", key: key, body: body, contentType: "multipart/form-data; boundary=\(boundary)")
        guard let audioURL = up["audio_url"] as? String else { throw BamError(msg: "Gladia 上传后没有返回音频地址") }
        let job = try await request("/v2/pre-recorded", method: "POST", key: key, json: [
            "audio_url": audioURL,
            "language_config": ["languages": [language], "code_switching": false]])
        guard let id = job["id"] as? String else { throw BamError(msg: "Gladia 没有返回任务编号") }
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let r = try await request("/v2/pre-recorded/\(id)", method: "GET", key: key)
            let st = r["status"] as? String ?? ""
            if st == "error" { throw BamError(msg: "Gladia 识别失败（\(r["error_code"] ?? "")）") }
            if st == "done" {
                let res = r["result"] as? [String: Any]
                let tr = res?["transcription"] as? [String: Any]
                let utts = tr?["utterances"] as? [[String: Any]] ?? []
                var words: [SubWord] = []
                for u in utts {
                    for w in u["words"] as? [[String: Any]] ?? [] {
                        let text = (w["word"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                        guard !text.isEmpty else { continue }
                        words.append(SubWord(word: text, start: AppDelegate.num(w["start"]), end: AppDelegate.num(w["end"])))
                    }
                }
                return words.sorted { $0.start < $1.start }
            }
        }
        throw BamError(msg: "Gladia 识别超时")
    }

    /// 按样式把词分成一屏一屏的字幕
    static func segments(_ words: [SubWord], style: SubStyle, canvasWidth: Double, total: Double) -> [SubSeg] {
        let width = CGFloat(canvasWidth * style.wrapPercent)
        var out: [SubSeg] = []
        var cur: [SubWord] = []
        func flush() {
            guard let f = cur.first, let l = cur.last else { return }
            let text = cur.map { $0.word }.joined(separator: " ")
            let lines = Overlay.layout(text, style: style, width: width).first ?? [text]
            out.append(SubSeg(start: f.start, end: l.end, text: lines.joined(separator: "\n")))
            cur = []
        }
        for w in words {
            if let last = cur.last {
                let gap = w.start - last.end
                let sentenceEnd = last.word.last.map { ".!?…".contains($0) } ?? false
                let trial = (cur + [w]).map { $0.word }.joined(separator: " ")
                let pages = Overlay.layout(trial, style: style, width: width)
                if gap > 0.6 || sentenceEnd || pages.count > 1 { flush() }
            }
            cur.append(w)
        }
        flush()
        // 一屏一直显示到下一屏开始（中间停顿不长的话），最后一屏多留一会儿
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : total
            out[i].end = next - out[i].end < 0.8 ? next : min(total, out[i].end + 0.35)
            if i == 0 { out[i].start = max(0, out[i].start - 0.05) }
        }
        return out
    }
}


// MARK: 文案匹配：把用户贴的文案对到识别出来的词上（字用文案的，时间用识别的）
enum ScriptAlign {
    /// 贴进来的文案去掉中文（翻译、备注、标题这类）：中文字连同紧挨着的中文标点、括号一起去掉；
    /// 去掉后只剩标点的行整行不要。只用剩下的外文来配对和做字幕
    static let cjkRun = try! NSRegularExpression(pattern:
        "[（(【\\[「『《]?[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Hangul}](?:[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Hangul}\\u3000-\\u303F\\uFF00-\\uFFEF·…—0-9 \\t]*[\\p{Han}\\p{Hiragana}\\p{Katakana}\\p{Hangul}\\u3000-\\u303F\\uFF00-\\uFFEF])?[）)】\\]」』》]?")
    static func stripCJK(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { isCJK($0) }) else { return text }
        let ns = text as NSString
        let out = cjkRun.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        return out.components(separatedBy: "\n").map { line -> String in
            let t = line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
                .replacingOccurrences(of: " ([,.!?;:])", with: "$1", options: .regularExpression)
            return t.contains(where: { $0.isLetter || $0.isNumber }) ? t.trimmingCharacters(in: .whitespaces) : ""
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// 拆成词：有空格的语言按空格拆；中文、日文这类按字拆（标点跟着前一个字）
    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        for raw in text.components(separatedBy: .whitespacesAndNewlines) where !raw.isEmpty {
            if raw.unicodeScalars.contains(where: { isCJK($0) }) {
                var cur = ""
                for ch in raw {
                    let cjk = ch.unicodeScalars.contains(where: { isCJK($0) })
                    let letter = ch.isLetter || ch.isNumber
                    if cjk { if !cur.isEmpty && hasCore(cur) { out.append(cur); cur = "" }; cur += String(ch); out.append(cur); cur = "" }
                    else if letter { cur += String(ch) }
                    else { if cur.isEmpty, !out.isEmpty { out[out.count - 1] += String(ch) } else { cur += String(ch) } }
                }
                if !cur.isEmpty { if hasCore(cur) || out.isEmpty { out.append(cur) } else { out[out.count - 1] += cur } }
            } else if hasCore(raw) || out.isEmpty { out.append(raw) } else { out[out.count - 1] += " " + raw }   // 单独的标点 / 破折号并到前一个词
        }
        return out
    }
    static func isCJK(_ u: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value) || (0x3040...0x30FF).contains(u.value) || (0xAC00...0xD7AF).contains(u.value)
    }
    static func hasCore(_ s: String) -> Bool { s.contains { $0.isLetter || $0.isNumber } }
    static func norm(_ s: String) -> [Character] {
        Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
    }
    static func sim(_ a: [Character], _ b: [Character]) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[b.count]) / Double(max(a.count, b.count))
    }

    // 念出来的数字词 → 数字（葡萄牙语、英语），比对时「doze」和「12」算一样
    static let numWords: [String: String] = [
        "zero": "0", "um": "1", "uma": "1", "dois": "2", "duas": "2", "tres": "3", "quatro": "4", "cinco": "5", "seis": "6", "sete": "7", "oito": "8", "nove": "9",
        "dez": "10", "onze": "11", "doze": "12", "treze": "13", "catorze": "14", "quatorze": "14", "quinze": "15", "dezesseis": "16", "dezasseis": "16",
        "dezessete": "17", "dezassete": "17", "dezoito": "18", "dezenove": "19", "dezanove": "19", "vinte": "20", "trinta": "30", "quarenta": "40",
        "cinquenta": "50", "sessenta": "60", "setenta": "70", "oitenta": "80", "noventa": "90", "cem": "100", "cento": "100",
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
        "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17", "eighteen": "18",
        "nineteen": "19", "twenty": "20", "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "seventy": "70", "eighty": "80", "ninety": "90"]
    static func normWord(_ s: String) -> [Character] { let n = String(norm(s)); return Array(numWords[n] ?? n) }

    /// 整段比相似度：用三个字一组的重合程度（快，几十段文案也不卡）
    static func grams(_ words: [String]) -> [String: Int] {
        let t = words.map { String(normWord($0)) }.joined(separator: " ")
        let c = Array(t); var g: [String: Int] = [:]
        if c.count < 3 { if !t.isEmpty { g[t] = 1 }; return g }
        for i in 0...(c.count - 3) { g[String(c[i..<(i + 3)]), default: 0] += 1 }
        return g
    }
    static func textSim(_ a: [String: Int], _ b: [String: Int]) -> Double {
        var inter = 0, ta = 0, tb = 0
        for (k, v) in a { ta += v; if let w = b[k] { inter += min(v, w) } }
        for (_, v) in b { tb += v }
        return ta + tb == 0 ? 0 : 2 * Double(inter) / Double(ta + tb)
    }
    static var pickCache: [String: (Int, Double)?] = [:]
    static let pickLock = NSLock()
    /// 自动配对：识别出的字跟每段文案比，挑最像的；太不像、或前两名差不多分不出来就不配
    static func pick(words: [SubWord], from scripts: [String]) -> (Int, Double)? {
        let key = words.map { $0.word }.joined(separator: " ") + "\u{1}" + scripts.joined(separator: "\u{2}")
        pickLock.lock(); if let c = pickCache[key] { pickLock.unlock(); return c }; pickLock.unlock()
        let g = grams(words.map { $0.word })
        var seen = Set<String>(), scored: [(Int, Double, String)] = []
        for (i, s) in scripts.enumerated() {
            let n = String(tokens(s).map { String(normWord($0)) }.joined(separator: " "))
            if n.isEmpty || seen.contains(n) { continue }   // 同一段文案贴了好几次：只算一次
            seen.insert(n)
            scored.append((i, textSim(g, grams(tokens(s))), n))
        }
        scored.sort { $0.1 > $1.1 }
        var r: (Int, Double)? = nil
        if let b = scored.first, b.1 >= 0.35 {
            if scored.count < 2 || b.1 - scored[1].1 >= 0.08 || b.1 >= 0.8 { r = (b.0, b.1) }
        }
        pickLock.lock(); pickCache[key] = r; pickLock.unlock()
        return r
    }

    /// 对齐，并数一下文案里有多少词和念的对上了
    static func alignStats(script: String, words: [SubWord]) -> (words: [SubWord], matched: Int, total: Int) {
        let T = tokens(script)
        var out: [SubWord]
        // 文案比念的内容短很多（比如几条视频接在一起，只贴了其中一段的文案）：
        // 先找出念这段文案的那一截，文案只对到那一截上，其余地方用识别出来的字，不会只出前面一点字幕
        if T.count >= 3, Double(T.count) < Double(words.count) * 0.7 {
            let n = min(words.count, Int(Double(T.count) * 1.15) + 5)
            let gT = grams(T)
            var best = (i: 0, sim: -1.0)
            var i = 0
            let step = max(1, n / 12)
            while i + n <= words.count {
                let sc = textSim(grams(words[i..<(i + n)].map { $0.word }), gT)
                if sc > best.sim { best = (i, sc) }
                i += step
            }
            if best.sim < 0.35 { return (words, 0, T.count) }   // 哪一截都不像：不套文案，只用识别的字
            // 在找到的位置附近再细找一次
            var b2 = best
            for j in max(0, best.i - step)...min(words.count - n, best.i + step) {
                let sc = textSim(grams(words[j..<(j + n)].map { $0.word }), gT)
                if sc > b2.sim { b2 = (j, sc) }
            }
            let lo = max(0, b2.i - 3), hi = min(words.count, b2.i + n + 3)
            let mid = align(script: script, words: Array(words[lo..<hi]))
            let a = mid.first?.start ?? words[lo].start, z = mid.last?.end ?? words[hi - 1].end
            out = words.filter { $0.end <= a + 0.01 } + mid + words.filter { $0.start >= z - 0.01 }
        } else {
            out = align(script: script, words: words)
        }
        let B = Set(words.map { String(normWord($0.word)) })
        let m = T.filter { B.contains(String(normWord($0))) }.count
        return (out, m, T.count)
    }

    static func align(script: String, words: [SubWord]) -> [SubWord] {
        let T = tokens(script)
        guard !T.isEmpty, !words.isEmpty else { return words }
        let A = T.map { normWord($0) }, B = words.map { normWord($0.word) }
        let n = A.count, m = B.count
        // 全局对齐：一样 +3，差不多 +1，对不上 −2，跳过 −1
        var S = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        var P = [[UInt8]](repeating: [UInt8](repeating: 0, count: m + 1), count: n + 1)   // 1 = 对上, 2 = 文案多出来, 3 = 识别多出来
        for i in 1...n { S[i][0] = -i; P[i][0] = 2 }
        for j in 1...m { S[0][j] = -j; P[0][j] = 3 }
        for i in 1...n {
            for j in 1...m {
                let s = sim(A[i - 1], B[j - 1])
                let d = S[i - 1][j - 1] + (s >= 0.999 ? 3 : s >= 0.6 ? 1 : -2)
                let u = S[i - 1][j] - 1, l = S[i][j - 1] - 1
                if d >= u && d >= l { S[i][j] = d; P[i][j] = 1 } else if u >= l { S[i][j] = u; P[i][j] = 2 } else { S[i][j] = l; P[i][j] = 3 }
            }
        }
        var at = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 || j > 0 {
            let p = (i > 0 && j > 0) ? P[i][j] : (i > 0 ? 2 : 3)
            if p == 1 { at[i - 1] = j - 1; i -= 1; j -= 1 } else if p == 2 { i -= 1 } else { j -= 1 }
        }
        // 对上的词用识别的时间；前面跳过了几个识别出的词（比如「12:33」念成「doze trinta e três」），就从跳过的第一个词开始算
        var lastRec = -1
        var out = T.enumerated().map { k, t -> SubWord in
            if let w = at[k] {
                let st = (k > 0 && at[k - 1] != nil && lastRec + 1 < w) ? words[lastRec + 1].start : words[w].start
                lastRec = w
                return SubWord(word: t, start: st, end: words[w].end)
            }
            return SubWord(word: t, start: -1, end: -1)
        }
        // 没对上的词：在前后对上的词之间，按字数分时间
        let first = words.first!.start, last = words.last!.end
        var k = 0
        while k < n {
            if out[k].start >= 0 { k += 1; continue }
            var e = k; while e < n && out[e].start < 0 { e += 1 }
            let a = k > 0 ? out[k - 1].end : first
            let b = e < n ? out[e].start : last
            let lens = (k..<e).map { Double(max(1, A[$0].count)) }
            let tot = lens.reduce(0, +)
            let span = max(0.04 * Double(e - k), b - a)
            var t = a
            for (q, idx) in (k..<e).enumerated() { let d = span * lens[q] / tot; out[idx].start = t; out[idx].end = t + d; t += d }
            k = e
        }
        // 保证时间不倒退
        for q in 1..<max(1, out.count) where out[q].start < out[q - 1].start {
            out[q].start = out[q - 1].start; out[q].end = max(out[q].end, out[q].start + 0.02)
        }
        return out
    }
}
