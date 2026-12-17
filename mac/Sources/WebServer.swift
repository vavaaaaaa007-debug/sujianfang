import Foundation
import Network

// 本地网址：软件在本机开一个只有这台电脑能访问的网址（127.0.0.1），
// 可以在反重力、Claude 等自带的浏览器里打开，用法和软件窗口一样（审片、剪辑、导出都还是软件自己在后台做）。
// 网址里带一串随机口令：别的网站猜不到，读不了电脑上的文件。
final class WebServer {
    static let shared = WebServer()
    let q = DispatchQueue(label: "web.server")
    var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var clients: [ObjectIdentifier: NWConnection] = [:]   // 正在用网页的浏览器（事件推送连接）
    var onCommand: (([String: Any]) -> Void)?
    var onClientsChanged: ((Int) -> Void)?
    var storeText: (() -> String)?
    var bam = false

    /// 固定口令：第一次生成后一直用同一个，网址不变，可以收藏
    let token: String = {
        if let t = UserDefaults.standard.string(forKey: "webToken"), t.count >= 16 { return t }
        let t = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20))
        UserDefaults.standard.set(t, forKey: "webToken")
        return t
    }()
    var link: String { port == 0 ? "" : "http://127.0.0.1:\(port)/\(token)/" }
    private let countLock = NSLock()
    private var count = 0   // 正在用的浏览器数（主线程读，不用等网络线程，免得互相卡死）
    var hasClients: Bool { countLock.lock(); defer { countLock.unlock() }; return count > 0 }
    private func setCount() { countLock.lock(); count = clients.count; countLock.unlock() }

    func start(onReady: @escaping (String) -> Void) {
        for p in UInt16(8765)...UInt16(8775) {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: p)!)
            params.allowLocalEndpointReuse = true
            guard let l = try? NWListener(using: params) else { continue }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            var done = false
            let sem = DispatchSemaphore(value: 0)
            l.stateUpdateHandler = { st in
                switch st {
                case .ready: if !done { done = true; sem.signal() }
                case .failed: if !done { done = true; sem.signal() }
                default: break
                }
            }
            l.start(queue: q)
            _ = sem.wait(timeout: .now() + 2)
            if case .ready = l.state { listener = l; port = p; onReady(link); return }
            l.cancel()
        }
    }

    // MARK: 推送到网页
    /// 软件要在网页里执行的一段脚本；有浏览器在用就发过去，返回 true
    func push(_ js: String) -> Bool {
        let s = rewriteOut(js)
        var data = Data()
        for line in s.components(separatedBy: "\n") { data += Data(("data: " + line + "\n").utf8) }
        data += Data("\n".utf8)
        guard hasClients else { return false }
        q.async { for c in self.clients.values { c.send(content: data, completion: .contentProcessed { _ in }) } }
        return true
    }

    /// 发出去的地址：本机文件 file:///… → /口令/f/…（浏览器只能这样读到视频）
    func rewriteOut(_ s: String) -> String {
        s.replacingOccurrences(of: "file:\\/\\/\\/", with: "\\/\(token)\\/f\\/")
         .replacingOccurrences(of: "file:///", with: "/\(token)/f/")
    }
    /// 收到的地址换回 file:///…，软件里其它地方照旧认
    lazy var inRe = try! NSRegularExpression(pattern: "(?:https?:(?:\\\\?/){2}[^/\\\\\"]+)?\\\\?/\(token)\\\\?/f\\\\?/")
    func rewriteIn(_ s: String) -> String {
        inRe.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "file:///")
    }

    // MARK: 连接
    private func accept(_ c: NWConnection) {
        c.start(queue: q)
        read(c, buf: Data())
    }

    private func read(_ c: NWConnection, buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, end, err in
            guard let self = self else { return }
            var b = buf; if let d = d { b += d }
            if err != nil { c.cancel(); return }
            if let r = b.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: b[..<r.lowerBound], as: UTF8.self)
                let body = b[r.upperBound...]
                let lines = head.components(separatedBy: "\r\n")
                var hdr: [String: String] = [:]
                for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { hdr[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
                let need = Int(hdr["content-length"] ?? "0") ?? 0
                if body.count < need && !end { self.read(c, buf: b); return }
                let parts = (lines.first ?? "").split(separator: " ")
                guard parts.count >= 2 else { c.cancel(); return }
                self.route(c, method: String(parts[0]), target: String(parts[1]), hdr: hdr, body: Data(body.prefix(need)))
            } else if end || b.count > 8 << 20 { c.cancel() }
            else { self.read(c, buf: b) }
        }
    }

    private func reply(_ c: NWConnection, _ code: Int, _ type: String, _ body: Data, extra: [String: String] = [:]) {
        let text = [200: "OK", 301: "Moved Permanently", 206: "Partial Content", 204: "No Content", 403: "Forbidden", 404: "Not Found", 416: "Range Not Satisfiable"][code] ?? "OK"
        var h = "HTTP/1.1 \(code) \(text)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        for (k, v) in extra { h += "\(k): \(v)\r\n" }
        var d = Data((h + "\r\n").utf8); d += body
        c.send(content: d, completion: .contentProcessed { _ in c.cancel() })
    }

    private func route(_ c: NWConnection, method: String, target: String, hdr: [String: String], body: Data) {
        // 只认本机地址打开的（防止别的网站借用这个端口）
        let host = hdr["host"] ?? ""
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else { reply(c, 403, "text/plain", Data("forbidden".utf8)); return }
        // 别的网页（不管在哪个网址）偷偷发来的请求一律不认：浏览器会带上来源，来源不是本网址就拒绝
        if let o = hdr["origin"], o != "http://127.0.0.1:\(port)", o != "http://localhost:\(port)" { reply(c, 403, "text/plain", Data("forbidden".utf8)); return }
        if hdr["sec-fetch-site"] == "cross-site" { reply(c, 403, "text/plain", Data("forbidden".utf8)); return }
        guard method == "GET" || method == "POST" || method == "HEAD" else { reply(c, 404, "text/plain", Data()); return }
        let path = String(target.split(separator: "?", maxSplits: 1).first ?? "")
        if path == "/" || path == "" { reply(c, 403, "text/plain; charset=utf-8", Data("请用软件菜单里「在浏览器里用」复制的完整网址打开".utf8)); return }
        let pre = "/\(token)/"
        if path == "/\(token)" { reply(c, 301, "text/html", Data(), extra: ["Location": pre]); return }
        guard path.hasPrefix(pre) else { reply(c, 404, "text/plain", Data()); return }
        let rest = String(path.dropFirst(pre.count))
        switch rest {
        case "", "index.html": servePage(c)
        case "cmd":
            guard method == "POST" else { reply(c, 404, "text/plain", Data()); return }
            let s = rewriteIn(String(decoding: body, as: UTF8.self))
            if let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] {
                DispatchQueue.main.async { self.onCommand?(o) }
            }
            reply(c, 204, "text/plain", Data())
        case "events": openEvents(c)
        default:
            if rest.hasPrefix("f/") { serveFile(c, String(rest.dropFirst(2)), range: hdr["range"]) }
            else { serveResource(c, rest) }
        }
    }

    // MARK: 页面
    private func servePage(_ c: NWConnection) {
        guard let u = Bundle.main.url(forResource: "index", withExtension: "html"), var html = try? String(contentsOf: u, encoding: .utf8) else {
            reply(c, 404, "text/plain", Data()); return
        }
        var store = "{}"
        DispatchQueue.main.sync { store = self.storeText?() ?? "{}" }
        store = rewriteOut(store).replacingOccurrences(of: "</", with: "<\\/")
        let base = "/\(token)/"
        // 网页在浏览器里也当成软件窗口来用：发消息 → POST /cmd（按顺序一条条发），软件推来的脚本 → 事件流里执行
        let shim = """
        <script>
        window.__NATIVE=true;window.__BAM=\(bam);window.__QA_STORE=\(store);window.__WEB=true;
        (function(){let q=Promise.resolve();
          window.webkit={messageHandlers:{native:{postMessage:m=>{const b=JSON.stringify(m);q=q.then(()=>fetch('\(base)cmd',{method:'POST',body:b,keepalive:b.length<60000}).catch(()=>{}))}}}};
          let es,bad=0;function connect(){es=new EventSource('\(base)events');es.onopen=()=>{bad=0;document.documentElement.classList.remove('offline')};
            es.onmessage=e=>{try{(0,eval)(e.data)}catch(x){console.error(x)}};
            es.onerror=()=>{if(++bad>2)document.documentElement.classList.add('offline')}}
          connect();})();
        </script>
        <style>html.offline body::before{content:'连不上软件：请先打开 Mac 上的「速剪坊」';position:fixed;z-index:99999;left:50%;top:8px;transform:translateX(-50%);background:#c0392b;color:#fff;padding:6px 14px;border-radius:6px;font-size:13px}</style>
        """
        // 软件窗口里的安全规则只认本机文件；浏览器里要允许同一个本地网址（视频、字体、和软件通信），其它网址照样不让连
        html = html.replacingOccurrences(of: "connect-src 'none'", with: "connect-src 'self'")
            .replacingOccurrences(of: "img-src file:", with: "img-src 'self' file:")
            .replacingOccurrences(of: "media-src file:", with: "media-src 'self' file:")
            .replacingOccurrences(of: "font-src file:", with: "font-src 'self' file:")
        if let r = html.range(of: "<head>") { html.insert(contentsOf: "\n" + shim, at: r.upperBound) } else { html = shim + html }
        reply(c, 200, "text/html; charset=utf-8", Data(html.utf8))
    }

    private func serveResource(_ c: NWConnection, _ name: String) {
        let n = name.removingPercentEncoding ?? name
        let types = ["js": "text/javascript; charset=utf-8", "ttf": "font/ttf", "otf": "font/otf", "icns": "image/icns"]
        guard !n.contains("/"), !n.hasPrefix("."), let t = types[(n as NSString).pathExtension.lowercased()],
              let u = Bundle.main.resourceURL?.appendingPathComponent(n), let d = try? Data(contentsOf: u) else {
            reply(c, 404, "text/plain", Data()); return
        }
        reply(c, 200, t, d)
    }

    // MARK: 视频 / 图片 / 声音文件（只给这些类型，支持拖进度条）
    static let mediaTypes = ["mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
                             "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp",
                             "m4a": "audio/mp4", "mp3": "audio/mpeg", "wav": "audio/wav", "aac": "audio/aac"]
    private func serveFile(_ c: NWConnection, _ rest: String, range: String?) {
        guard let u = URL(string: "file:///" + rest), u.isFileURL,
              let type = WebServer.mediaTypes[u.pathExtension.lowercased()],
              let fh = try? FileHandle(forReadingFrom: u) else { reply(c, 404, "text/plain", Data()); return }
        defer { try? fh.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
        let chunk = 4 << 20
        var a = 0, b = size - 1, partial = false
        if let r = range, r.hasPrefix("bytes=") {
            let p = r.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if p.count == 2 {
                if p[0].isEmpty, let n = Int(p[1]) { a = max(0, size - n) }
                else { a = Int(p[0]) ?? 0; if let e = Int(p[1]) { b = min(e, size - 1) } }
                partial = true
            }
        }
        if size == 0 || a >= size || b < a { reply(c, 416, type, Data(), extra: ["Content-Range": "bytes */\(size)"]); return }
        if partial || size > chunk { b = min(b, a + chunk - 1); partial = true }
        try? fh.seek(toOffset: UInt64(a))
        let d = fh.readData(ofLength: b - a + 1)
        var extra = ["Accept-Ranges": "bytes"]
        if partial { extra["Content-Range"] = "bytes \(a)-\(a + d.count - 1)/\(size)" }
        reply(c, partial ? 206 : 200, type, d, extra: extra)
    }

    // MARK: 事件流
    private func openEvents(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        let h = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: keep-alive\r\n\r\n: ok\n\n"
        c.send(content: Data(h.utf8), completion: .contentProcessed { _ in })
        clients[id] = c; setCount()
        c.stateUpdateHandler = { [weak self] st in
            switch st { case .failed, .cancelled: self?.drop(id) default: break }
        }
        ping(c, id)
        let n = clients.count
        DispatchQueue.main.async { self.onClientsChanged?(n) }
    }
    private func ping(_ c: NWConnection, _ id: ObjectIdentifier) {
        q.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.clients[id] != nil else { return }
            c.send(content: Data(": ping\n\n".utf8), completion: .contentProcessed { err in
                if err != nil { self.drop(id); c.cancel() } else { self.ping(c, id) }
            })
        }
    }
    private func drop(_ id: ObjectIdentifier) {
        guard clients.removeValue(forKey: id) != nil else { return }
        setCount()
        let n = clients.count
        DispatchQueue.main.async { self.onClientsChanged?(n) }
    }
}
