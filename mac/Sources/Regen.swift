import AppKit
import Foundation

// 「重生」：把不通过的视频打回「火狐多账号管理器」，用原来的提示词和参考图重新生成，
// 生成好后把新视频挪回原视频所在的文件夹，命名为 原名_v2.mp4（已有就 _v3 …）。

struct BamError: LocalizedError {
    let msg: String
    var errorDescription: String? { msg }
}

enum Bam {
    /// 读取火狐多账号管理器的本机接口地址和密钥（只接受本机地址，密钥不会发到别处）
    static func endpoint() -> (URL, String)? {
        let p = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".flowbrowser/ai-endpoint.json")
        guard let data = try? Data(contentsOf: p),
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = d["token"] as? String, !token.isEmpty else { return nil }
        let port = (d["port"] as? Int) ?? 19774
        let s = (d["url"] as? String) ?? "http://127.0.0.1:\(port)"
        guard let u = URL(string: s), u.scheme == "http",
              let h = u.host, ["127.0.0.1", "localhost", "::1"].contains(h) else { return nil }
        return (u, token)
    }

    static func call(_ method: String, _ path: String, _ body: [String: Any]? = nil, timeout: Double = 45,
                     done: @escaping (Result<[String: Any], Error>) -> Void) {
        guard let (base, token) = endpoint() else {
            done(.failure(BamError(msg: "找不到火狐多账号管理器的连接信息，请先打开一次「火狐多账号管理器」。"))); return
        }
        guard let url = URL(string: path, relativeTo: base) else { done(.failure(BamError(msg: "地址错误"))); return }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body = body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let result: Result<[String: Any], Error>
            if let err = err as NSError? {
                if err.code == NSURLErrorCannotConnectToHost || err.code == NSURLErrorNetworkConnectionLost {
                    result = .failure(BamError(msg: "连不上「火狐多账号管理器」，请先把它打开。"))
                } else {
                    result = .failure(BamError(msg: err.localizedDescription))
                }
            } else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
                if code >= 400 || (obj["ok"] as? Bool) == false {
                    let e = (obj["error"] as? String) ?? "接口返回错误 \(code)"
                    result = .failure(BamError(msg: code == 401 ? "火狐多账号管理器拒绝连接（密钥不对），请重启它再试。" : e))
                } else {
                    result = .success(obj)
                }
            }
            DispatchQueue.main.async { done(result) }
        }.resume()
    }
}

extension AppDelegate {
    nonisolated static func num(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) ?? 0 }
        return 0
    }

    var regenURL: URL { storeURL.deletingLastPathComponent().appendingPathComponent("regen.json") }

    func loadRegen() -> [String: Any] {
        guard let d = try? Data(contentsOf: regenURL),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return ["pending": [], "map": [:]] }
        return o
    }

    func saveRegen(_ o: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted]) { try? d.write(to: regenURL, options: .atomic) }
    }

    func jsToast(_ msg: String, ms: Int = 3500) {
        if let d = try? JSONSerialization.data(withJSONObject: [msg]), let js = String(data: d, encoding: .utf8) {
            web.run("toast(\(js)[0],\(ms))")
        }
    }

    /// 本地视频 → 火狐里的任务：先按完整路径；挪过位置的按「文件名 + 下载时间（修改时间）」唯一匹配
    func matchTask(_ file: URL, tasks: [[String: Any]], map: [String: String]) -> String? {
        if let id = map[file.path] { return id }
        if let t = tasks.first(where: { ($0["localFile"] as? String) == file.path }), let id = t["id"] as? String { return id }
        guard let mt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        let name = file.lastPathComponent
        let cands = tasks.filter { t in
            guard let lf = t["localFile"] as? String, (lf as NSString).lastPathComponent == name,
                  (t["status"] as? String) == "done" else { return false }
            let up = AppDelegate.num(t["updatedAt"])
            return abs(up / 1000 - mt.timeIntervalSince1970) < 120
        }
        return cands.count == 1 ? cands[0]["id"] as? String : nil
    }

    // MARK: 版本后缀（和网页里的规则一致）：72-1_v2 / 72-1 (1) / 72-1_副本 → 72-1
    static let verSuffix = try! NSRegularExpression(
        pattern: "(?:[_\\-\\s.]*(?:v|ver|版本?)\\s*\\d+|\\s*[（(]\\d+[)）]|[_\\-\\s.]*(?:副本|拷贝|copy|new|重做|重生成|修改|改)\\d*)+$",
        options: [.caseInsensitive])
    static func baseOf(_ fileName: String) -> String {
        let b = (fileName as NSString).deletingPathExtension
        let s = verSuffix.stringByReplacingMatches(in: b, range: NSRange(b.startIndex..., in: b), withTemplate: "")
        return s.isEmpty ? b : s
    }

    /// 把火狐的英文报错翻成中文
    static func zhError(_ s: String) -> String {
        if s.contains("did not respond in time") || s.contains("unlocked") {
            return "火狐多账号管理器没有及时响应：可能正忙，或者处于锁定状态。请确认它开着、已经解锁，等一会儿再试。"
        }
        if s.range(of: "\\p{Han}", options: .regularExpression) == nil { return "火狐多账号管理器返回：" + s }
        return s
    }

    // MARK: 网页点「重生」
    func regen(_ body: [String: Any]) {
        if regenBusy { jsToast("上一批重生还在提交，请稍等…"); return }
        var seenU = Set<String>()
        let items = ((body["items"] as? [[String: Any]]) ?? []).filter {
            let u = $0["url"] as? String ?? ""
            return knownURLs.contains(u) && seenU.insert(u).inserted   // 同一条只算一次
        }
        guard !items.isEmpty else { return }
        jsToast("正在火狐多账号管理器里查找对应任务…", ms: 2500)
        regenBusy = true
        Bam.call("GET", "/api/v1/tasks?limit=5000") { r in
            switch r {
            case .failure(let e): self.regenBusy = false; self.alert("没法重生", AppDelegate.zhError(e.localizedDescription))
            case .success(let obj):
                let tasks = obj["tasks"] as? [[String: Any]] ?? []
                let store = self.loadRegen()
                let map = store["map"] as? [String: String] ?? [:]
                let busyClips = Set((store["pending"] as? [[String: Any]] ?? []).map { "\($0["dir"] ?? "")/\($0["clip"] ?? "")" })
                var ok: [Pick] = [], miss: [String] = [], dup: [String] = []
                for it in items {
                    guard let u = URL(string: it["url"] as? String ?? ""), u.isFileURL else { continue }
                    if busyClips.contains(u.path) { dup.append(u.lastPathComponent); continue }
                    guard let id = self.matchTask(u, tasks: tasks, map: map),
                          let t = tasks.first(where: { ($0["id"] as? String) == id }) else { miss.append(u.lastPathComponent); continue }
                    ok.append(Pick(item: it, file: u, id: id,
                                   origName: ((t["localFile"] as? String ?? "") as NSString).lastPathComponent,
                                   batch: t["batchName"] as? String ?? ""))
                }
                self.confirmRegen(ok, miss, dup)
            }
        }
    }

    /// 确认框：要花钱 / 删东西的按钮不接受回车和空格，只能用鼠标点；Esc = 取消
    static func safeButtons(_ a: NSAlert, _ danger: String) {
        let d = a.addButton(withTitle: danger)
        d.keyEquivalent = ""
        d.refusesFirstResponder = true
        let c = a.addButton(withTitle: "取消")
        c.keyEquivalent = "\u{1b}"
        c.refusesFirstResponder = true
    }

    struct Pick { let item: [String: Any]; let file: URL; let id: String; let origName: String; let batch: String }

    func alert(_ title: String, _ info: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = info
        a.beginSheetModal(for: window) { _ in self.window.makeFirstResponder(self.web) }
    }

    /// 不再弹确认框：直接提交，用提示条告诉结果（重复提交、按键连发已在别处拦住）
    func confirmRegen(_ ok: [Pick], _ miss: [String], _ dup: [String]) {
        var notes: [String] = []
        if !dup.isEmpty { notes.append("已经在重生中，跳过：" + dup.prefix(5).joined(separator: "、") + (dup.count > 5 ? " 等 \(dup.count) 条" : "")) }
        if !miss.isEmpty { notes.append("在火狐里找不到任务，跳过：" + miss.prefix(5).joined(separator: "、") + (miss.count > 5 ? " 等 \(miss.count) 条" : "")) }
        guard !ok.isEmpty else {
            regenBusy = false
            jsToast(notes.isEmpty ? "没有可以重生的视频" : notes.joined(separator: "；"), ms: 5000)
            return
        }
        regenNotes = notes
        submitRegen(ok, index: 0, sent: [], failed: [])
    }

    /// 一条一条提交，避免同时打太多请求
    func submitRegen(_ ok: [Pick], index: Int, sent: [String], failed: [String]) {
        if index == 0 { sentNames = [] }
        guard index < ok.count else {
            regenBusy = false
            if let d = try? JSONSerialization.data(withJSONObject: ["urls": sent]), let js = String(data: d, encoding: .utf8) {
                web.run("window.regenSent&&regenSent(\(js))")
            }
            if failed.isEmpty {
                let what = sentNames.count == 1 ? sentNames[0] : "\(sent.count) 条"
                jsToast((["已提交重生：\(what)，生成好会自动出现在「重新生成 · 待审」里"] + regenNotes).joined(separator: "；"), ms: 5000)
            } else {
                alert(sent.isEmpty ? "重生没有提交成功" : "已提交 \(sent.count) 条，\(failed.count) 条没提交成功",
                      failed.joined(separator: "\n"))
            }
            startRegenWatch()
            return
        }
        let x = ok[index]
        var req: [String: Any] = ["action": "regenerate", "id": x.id]
        if let p = x.item["prompt"] as? String, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { req["prompt"] = p }
        if let d = x.item["duration"] as? String, !d.isEmpty { req["duration"] = d }
        Bam.call("POST", "/api/v1/tasks/action", req, timeout: 90) { r in
            var sent = sent, failed = failed
            switch r {
            case .failure(let e):
                failed.append("\(x.file.lastPathComponent)：\(AppDelegate.zhError(e.localizedDescription))")
            case .success:
                // 注意：火狐返回的 newTaskIds 在几条同时提交时会串，不用它；
                // 之后按「同批次 + 同原名 + 提交之后创建」去认领新任务。
                var store = self.loadRegen()
                var pending = store["pending"] as? [[String: Any]] ?? []
                pending.append(["dir": x.file.deletingLastPathComponent().path,
                                "base": (x.item["base"] as? String) ?? AppDelegate.baseOf(x.file.lastPathComponent),
                                "ext": x.file.pathExtension.isEmpty ? "mp4" : x.file.pathExtension,
                                "clip": x.file.lastPathComponent, "from": x.id,
                                "origBase": AppDelegate.baseOf(x.origName), "batch": x.batch,
                                "at": Date().timeIntervalSince1970 - 5])
                store["pending"] = pending
                self.saveRegen(store)
                sent.append(x.item["url"] as? String ?? "")
                var nm = x.file.lastPathComponent
                if let d = x.item["duration"] as? String, !d.isEmpty { nm += "（改成 \(d)）" }
                if !((x.item["prompt"] as? String) ?? "").isEmpty { nm += "（新文案）" }
                self.sentNames.append(nm)
            }
            self.submitRegen(ok, index: index + 1, sent: sent, failed: failed)
        }
    }

    // MARK: 等新视频生成好，挪回原文件夹
    func startRegenWatch() {
        guard regenTimer == nil else { return }
        let pending = loadRegen()["pending"] as? [[String: Any]] ?? []
        guard !pending.isEmpty else { return }
        regenTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.checkRegen() }
        checkRegen()
    }

    func checkRegen() {
        let pending0 = loadRegen()["pending"] as? [[String: Any]] ?? []
        if pending0.isEmpty { regenTimer?.invalidate(); regenTimer = nil; return }
        Bam.call("GET", "/api/v1/tasks?limit=5000", timeout: 30) { r in
            guard case .success(let obj) = r else { return }   // 火狐没开或忙，下次再查
            let tasks = obj["tasks"] as? [[String: Any]] ?? []
            var store = self.loadRegen()
            var map = store["map"] as? [String: String] ?? [:]
            var used = Set(map.values)
            // 也算上已经认领过的失败任务
            var failedSeen = Set(store["failedSeen"] as? [String] ?? [])
            var left: [[String: Any]] = [], msgs: [String] = []
            let fm = FileManager.default
            let now = Date().timeIntervalSince1970
            // 按提交时间先后认领，先提交的先拿
            let list = (store["pending"] as? [[String: Any]] ?? []).sorted { ($0["at"] as? Double ?? 0) < ($1["at"] as? Double ?? 0) }
            for var p in list {
                let at = p["at"] as? Double ?? 0
                // 旧记录没有原名/批次：用原任务补上
                if p["origBase"] == nil, let o = tasks.first(where: { ($0["id"] as? String) == (p["from"] as? String) }) {
                    p["origBase"] = AppDelegate.baseOf(((o["localFile"] as? String ?? "") as NSString).lastPathComponent)
                    p["batch"] = o["batchName"] as? String ?? ""
                }
                let ob = p["origBase"] as? String ?? (p["base"] as? String ?? "")
                let batch = p["batch"] as? String ?? ""
                let mine = tasks.filter { t in
                    let id = t["id"] as? String ?? ""
                    guard id != (p["from"] as? String), !used.contains(id), !failedSeen.contains(id),
                          AppDelegate.num(t["createdAt"]) / 1000 >= at,
                          (batch.isEmpty || (t["batchName"] as? String) == batch) else { return false }
                    let lf = t["localFile"] as? String ?? ""
                    // 还没下载的任务没有文件名，先按批次 + 时间认，下载后再按名字核对
                    return lf.isEmpty || AppDelegate.baseOf((lf as NSString).lastPathComponent) == ob
                }.sorted { AppDelegate.num($0["createdAt"]) < AppDelegate.num($1["createdAt"]) }
                let doneT = mine.first { t in
                    let lf = t["localFile"] as? String ?? ""
                    return (t["status"] as? String) == "done" && !lf.isEmpty && fm.fileExists(atPath: lf)
                }
                if let t = doneT, let id = t["id"] as? String {
                    let lf = t["localFile"] as! String
                    let dir = URL(fileURLWithPath: p["dir"] as? String ?? "")
                    let base = p["base"] as? String ?? "重生"
                    let ext = p["ext"] as? String ?? "mp4"
                    var n = 2, dst = dir.appendingPathComponent("\(base)_v\(n).\(ext)")
                    while fm.fileExists(atPath: dst.path) { n += 1; dst = dir.appendingPathComponent("\(base)_v\(n).\(ext)") }
                    do {
                        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                        try fm.moveItem(at: URL(fileURLWithPath: lf), to: dst)
                        map[dst.path] = id; used.insert(id)
                        msgs.append("\(dst.lastPathComponent) 已生成")
                    } catch {
                        msgs.append("\(p["clip"] as? String ?? "") 生成好了，但没能挪回原文件夹：\(lf)")
                        used.insert(id)
                    }
                    continue
                }
                if let t = mine.first(where: { ($0["status"] as? String) == "failed" }), let id = t["id"] as? String,
                   ob == AppDelegate.baseOf(((t["localFile"] as? String ?? "") as NSString).lastPathComponent) || (t["localFile"] as? String ?? "").isEmpty {
                    failedSeen.insert(id)
                    let e = (t["error"] as? String).map { "（\(AppDelegate.zhError($0).prefix(40))）" } ?? ""
                    msgs.append("\(p["clip"] as? String ?? "") 重生失败\(e)")
                    continue
                }
                // 火狐里已经没有属于它的任务（重复提交留下的空记录），10 分钟后清掉
                if mine.isEmpty && now - at > 600 { continue }
                if now - at > 12 * 3600 { msgs.append("\(p["clip"] as? String ?? "") 等了 12 小时还没生成好，不再等了"); continue }
                left.append(p)
            }
            store["pending"] = left
            store["map"] = map
            store["failedSeen"] = Array(failedSeen)
            self.saveRegen(store)
            if !msgs.isEmpty { self.jsToast(msgs.joined(separator: "；"), ms: 5000); self.poll(force: true) }
            if left.isEmpty { self.regenTimer?.invalidate(); self.regenTimer = nil }
        }
    }
}

// MARK: 生成文案：查这条视频在火狐里用的提示词
extension AppDelegate {
    /// 取任务列表（缓存 60 秒；同时多次请求只发一次）
    func bamTaskList(maxAge: TimeInterval, _ done: @escaping ([[String: Any]]?, String?) -> Void) {
        if Date().timeIntervalSince(bamAt) < maxAge { done(bamTasks, nil); return }
        bamWaiters.append(done)
        if bamWaiters.count > 1 { return }
        Bam.call("GET", "/api/v1/tasks?limit=5000", timeout: 20) { r in
            var list: [[String: Any]]? = nil, err: String? = nil
            switch r {
            case .success(let obj):
                list = obj["tasks"] as? [[String: Any]] ?? []
                self.bamTasks = list!; self.bamAt = Date()
            case .failure(let e): err = e.localizedDescription
            }
            let w = self.bamWaiters; self.bamWaiters = []
            w.forEach { $0(list, err) }
        }
    }

    func promptFor(_ body: [String: Any]) {
        let urlStr = body["url"] as? String ?? ""
        guard knownURLs.contains(urlStr), let u = URL(string: urlStr), u.isFileURL else { return }
        func reply(_ o: [String: Any]) {
            var o = o; o["url"] = urlStr
            if let d = try? JSONSerialization.data(withJSONObject: o), let js = String(data: d, encoding: .utf8) {
                web.run("window.showPrompt&&showPrompt(\(js))")
            }
        }
        guard Bam.endpoint() != nil else { reply(["err": "没找到火狐多账号管理器"]); return }
        let map = loadRegen()["map"] as? [String: String] ?? [:]
        func lookup(_ tasks: [[String: Any]]) -> [String: Any]? {
            guard let id = matchTask(u, tasks: tasks, map: map) else { return nil }
            return tasks.first { ($0["id"] as? String) == id }
        }
        bamTaskList(maxAge: 60) { tasks, err in
            if let t = tasks.flatMap(lookup) { reply(self.promptInfo(t)); return }
            if let err = err { reply(["err": err]); return }
            // 可能是刚生成的新视频，缓存里还没有：强制刷新再找一次
            self.bamTaskList(maxAge: 5) { tasks2, err2 in
                if let t = tasks2.flatMap(lookup) { reply(self.promptInfo(t)) }
                else { reply(["err": err2 ?? "在火狐多账号管理器里找不到这条视频的任务"]) }
            }
        }
    }

    func promptInfo(_ t: [String: Any]) -> [String: Any] {
        var o: [String: Any] = ["prompt": t["prompt"] as? String ?? ""]
        for k in ["batchName", "accountName", "productName"] { if let v = t[k] as? String, !v.isEmpty { o[k] = v } }
        if let st = t["settings"] as? [String: Any] {
            if let d = st["duration"] as? String { o["duration"] = d } else if let n = st["duration"] as? NSNumber { o["duration"] = "\(n)秒" }
            if let m = st["model"] as? String { o["model"] = m }
        }
        return o
    }
}
