import Cocoa
import WebKit

// 支持把视频 / 文件夹直接拖进窗口
final class DropWebView: WKWebView {
    var onDrop: (([URL], CGPoint) -> Void)?
    var onHover: ((Bool) -> Void)?
    private var ours = false
    /// 网页正在浏览器里用（本地网址）时，发给网页的脚本交给浏览器；否则在软件窗口里执行
    static var remote: ((String) -> Bool)?
    func run(_ js: String) {
        if let r = DropWebView.remote, r(js) { return }
        evaluateJavaScript(js, completionHandler: nil)
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func urls(_ s: NSDraggingInfo) -> [URL] {
        (s.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        ours = !urls(s).isEmpty
        if !ours { return super.draggingEntered(s) }
        onHover?(true); return .copy
    }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        ours ? .copy : super.draggingUpdated(s)
    }
    override func draggingExited(_ s: NSDraggingInfo?) {
        if ours { ours = false; onHover?(false) } else { super.draggingExited(s) }
    }
    override func prepareForDragOperation(_ s: NSDraggingInfo) -> Bool {
        ours ? true : super.prepareForDragOperation(s)
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard ours else { return super.performDragOperation(s) }
        ours = false; onHover?(false)
        // 松手的位置（网页坐标，左上角为原点）：合拍填框里拖到哪一行就给哪一行换素材
        let p = convert(s.draggingLocation, from: nil)
        onDrop?(urls(s), CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)); return true
    }
    override func concludeDragOperation(_ s: NSDraggingInfo?) {
        if !ours { super.concludeDragOperation(s) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKUIDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var web: DropWebView!
    var pageReady = false
    var pendingURLs: [URL] = []

    let storeURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("动画快审", isDirectory: true)   // 软件改名为「速剪坊」后，数据文件夹仍用旧名，不然以前的设置和数据就找不到了
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let cfg = WKWebViewConfiguration()
        // 不打开「网页可以用 fetch / XHR 读本机任意文件」：网页用不到；万一网页被插进恶意代码，也读不了电脑上的文件
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let uc = WKUserContentController()
        uc.add(self, name: "native")
        uc.addUserScript(bootScript())
        cfg.userContentController = uc

        web = DropWebView(frame: .zero, configuration: cfg)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.onDrop = { [weak self] urls, pt in
            if AppDelegate.hpOpen { self?.hpDrop(urls, at: pt) }
            else if AppDelegate.dropToPool { self?.mkPoolProcess(urls) } else { self?.load(urls) } }
        web.onHover = { [weak self] on in self?.web.run("window.dropHint&&dropHint(\(on))") }
        if let html = Bundle.main.url(forResource: "index", withExtension: "html") {
            web.loadFileURL(html, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        }

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "速剪坊"
        window.minSize = NSSize(width: 1000, height: 640)
        window.contentView = web
        window.center()
        window.setFrameAutosaveName("动画快审主窗口")   // 沿用旧名，保留窗口位置
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web)
        NSApp.activate(ignoringOtherApps: true)
        startWebServer()
    }

    /// 读取已保存的审核进度（坏文件就当空的）
    func storedText() -> String {
        if let data = try? Data(contentsOf: storeURL),
           (try? JSONSerialization.jsonObject(with: data)) is [String: Any],
           let s = String(data: data, encoding: .utf8) { return s }
        return "{}"
    }
    func bootScript() -> WKUserScript {
        WKUserScript(source: "window.__NATIVE=true;window.__BAM=\(Bam.endpoint() != nil);window.__QA_STORE=\(storedText());",
                     injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    // MARK: 本地网址（在反重力 / Claude 等浏览器里用）
    var remoteMode = false
    func startWebServer() {
        let srv = WebServer.shared
        srv.bam = Bam.endpoint() != nil
        srv.storeText = { [weak self] in self?.storedText() ?? "{}" }
        srv.onCommand = { [weak self] body in self?.handle(body) }
        srv.onClientsChanged = { [weak self] n in self?.clientsChanged(n) }
        DropWebView.remote = { js in WebServer.shared.push(js) }
        // 不能放在服务自己的线程里等：它要在那个线程上报告「准备好了」
        DispatchQueue.global(qos: .utility).async {
            srv.start { link in
                // 网址写到一个文本文件里，方便复制
                let f = self.storeURL.deletingLastPathComponent().appendingPathComponent("网页版网址.txt")
                try? (link + "\n").write(to: f, atomically: true, encoding: .utf8)
                // 网址里带口令，只让自己这个账号能读
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { _ in
            if self.remoteMode { NSApp.activate(ignoringOtherApps: true); self.window.makeKeyAndOrderFront(nil) }
        }
    }
    /// 浏览器打开了：软件窗口里不再跑网页（免得两边同时操作），只显示提示；浏览器都关了就恢复
    func clientsChanged(_ n: Int) {
        if n > 0 && !remoteMode {
            remoteMode = true
            let link = WebServer.shared.link
            web.loadHTMLString("<html><body style='font:15px -apple-system;background:#14161a;color:#cfd3da;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;text-align:center;line-height:1.9'><div>正在浏览器里使用速剪坊<br><span style='color:#7d8590;font-size:13px'>\(link)<br>关掉浏览器里的页面，这里会自动恢复</span></div></body></html>", baseURL: nil)
            // 浏览器那边重新收到当前打开的文件夹
            let r = roots.isEmpty ? (UserDefaults.standard.stringArray(forKey: "lastRoots") ?? []).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) } : roots
            if !r.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.load(r) } }
        } else if n > 0 {
            if !roots.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.load(self.roots) } }
        } else if n == 0 && remoteMode {
            // 等几秒：浏览器刷新页面时会先断开再连上
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard self.remoteMode, !WebServer.shared.hasClients else { return }
                self.remoteMode = false
                self.pageReady = false
                let uc = self.web.configuration.userContentController
                uc.removeAllUserScripts(); uc.addUserScript(self.bootScript())
                if let html = Bundle.main.url(forResource: "index", withExtension: "html") {
                    self.web.loadFileURL(html, allowingReadAccessTo: URL(fileURLWithPath: "/"))
                }
            }
        }
    }
    @objc func copyWebLink() {
        let l = WebServer.shared.link
        guard !l.isEmpty else { jsToast("网页版还没准备好，稍等再试"); return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(l, forType: .string)
        jsToast("已复制网页版网址，粘贴到反重力 / Claude 的浏览器里打开：" + l, ms: 6000)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // 拖到 Dock 图标上 / 用「打开方式」打开
    func application(_ application: NSApplication, open urls: [URL]) { load(urls) }

    /// 网页里的 prompt()（填密钥、改名字）：弹一个带输入框的小窗
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert()
        a.messageText = prompt
        a.addButton(withTitle: "确定"); a.addButton(withTitle: "取消")
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        f.stringValue = defaultText ?? ""
        a.accessoryView = f
        a.window.initialFirstResponder = f
        completionHandler(a.runModal() == .alertFirstButtonReturn ? f.stringValue : nil)
    }

    /// 网页里的 confirm()
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = message
        a.addButton(withTitle: "确定"); a.addButton(withTitle: "取消")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    /// 网页只允许停留在软件自带的 index.html，不跳转到任何其它地址
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let u = action.request.url
        let page = Bundle.main.url(forResource: "index", withExtension: "html")
        if let u = u, u.isFileURL, let page = page, u.path == page.path { decisionHandler(.allow); return }
        if u?.absoluteString == "about:blank" { decisionHandler(.allow); return }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        if remoteMode { if !pendingURLs.isEmpty { let u = pendingURLs; pendingURLs = []; load(u) }; return }
        startRegenWatch()
        if !pendingURLs.isEmpty { let u = pendingURLs; pendingURLs = []; load(u) }
        else if let last = UserDefaults.standard.stringArray(forKey: "lastRoots") {
            // 打开软件时自动回到上次的文件夹
            let urls = last.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty { load(urls) }
        }
    }

    /// 打开一批文件夹 / 视频文件
    func load(_ urls: [URL]) {
        guard pageReady, web != nil else { pendingURLs += urls; return }
        let files = collect(urls)
        if files.isEmpty {
            web.run("toast('拖进来的内容里没有视频（mp4 / mov / m4v / webm）')")
            return
        }
        roots = urls
        UserDefaults.standard.set(urls.map { $0.path }, forKey: "lastRoots")
        // 打开过的文件夹记下来：项目首页只能重新打开这些路径
        var pr = Set(UserDefaults.standard.stringArray(forKey: "projRoots") ?? [])
        urls.forEach { pr.insert($0.path) }
        UserDefaults.standard.set(Array(pr), forKey: "projRoots")
        lastSig = sig(files); candSig = nil
        knownURLs = Set(files.compactMap { $0["url"] as? String })
        startWatching()
        guard let data = try? JSONSerialization.data(withJSONObject: ["files": files, "roots": urls.map { $0.path }]),
              let json = String(data: data, encoding: .utf8) else { return }
        web.run("nativeOpened(\(json))")
        if remoteMode { return }   // 在浏览器里用时不把软件窗口抢到前面
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web)
    }

    func collect(_ urls: [URL]) -> [[String: Any]] {
        var files: [[String: Any]] = []
        var seen = Set<String>()
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            let list: [[String: Any]]
            if isDir.boolValue {
                list = scan(u)
            } else if videoExts.contains(u.pathExtension.lowercased()) {
                let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                list = [["name": u.lastPathComponent,
                         "path": u.deletingLastPathComponent().lastPathComponent + "/" + u.lastPathComponent,
                         "url": u.absoluteString, "size": rv?.fileSize ?? 0,
                         "mtime": rv?.contentModificationDate?.timeIntervalSince1970 ?? 0]]
            } else { list = [] }
            for f in list where seen.insert(f["url"] as? String ?? "").inserted { files.append(f) }
        }
        // 直接拖进来的是一个个视频（不是文件夹）时：同一文件夹里它们的新版本（_v2、(1)…）也一起带上，
        // 这样重生回来的视频不用重新拖也能出现
        var bases: [String: Set<String>] = [:]
        for u in urls where !u.hasDirectoryPath && videoExts.contains(u.pathExtension.lowercased()) {
            bases[u.deletingLastPathComponent().path, default: []].insert(AppDelegate.baseOf(u.lastPathComponent))
        }
        for (dir, bs) in bases {
            let d = URL(fileURLWithPath: dir, isDirectory: true)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for n in names where !n.hasPrefix(".") && videoExts.contains((n as NSString).pathExtension.lowercased()) {
                guard bs.contains(AppDelegate.baseOf(n)) else { continue }
                let u = d.appendingPathComponent(n)
                guard seen.insert(u.absoluteString).inserted else { continue }
                let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                files.append(["name": n, "path": d.lastPathComponent + "/" + n, "url": u.absoluteString,
                              "size": rv?.fileSize ?? 0,
                              "mtime": rv?.contentModificationDate?.timeIntervalSince1970 ?? 0])
            }
        }
        return files
    }

    func filesJSON(_ files: [[String: Any]]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: ["files": files]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: 监视文件夹：重新生成 / 新增 / 删除的视频自动同步进来
    var roots: [URL] = []
    var knownURLs = Set<String>()
    var knownBg = Set<String>()
    var regenTimer: Timer?
    var regenBusy = false
    var trashBusy = false
    var regenNotes: [String] = []
    var sentNames: [String] = []
    var bamTasks: [[String: Any]] = []
    var bamAt = Date.distantPast
    var bamWaiters: [([[String: Any]]?, String?) -> Void] = []
    var lastSig: String = ""
    var candSig: String?
    var watchTimer: Timer?
    var scanning = false

    func sig(_ files: [[String: Any]]) -> String {
        files.map { "\($0["url"] ?? "")|\($0["size"] ?? "")|\($0["mtime"] ?? "")" }.sorted().joined(separator: "\n")
    }

    func startWatching() {
        guard watchTimer == nil else { return }
        watchTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll(force: false) }
    }

    /// 每 2 秒扫一次；文件大小连续两次不变（写完了）才更新到界面上
    func poll(force: Bool) {
        guard !roots.isEmpty, !scanning, pageReady else { return }
        scanning = true
        let r = roots
        DispatchQueue.global(qos: .utility).async {
            let files = self.collect(r).filter { ($0["size"] as? Int ?? 0) > 0 }
            let s = self.sig(files)
            DispatchQueue.main.async {
                self.scanning = false
                guard self.roots == r, s != self.lastSig else { self.candSig = nil; return }
                if !force && s != self.candSig { self.candSig = s; return }   // 等下一轮确认文件已写完
                self.lastSig = s; self.candSig = nil
                self.knownURLs = Set(files.compactMap { $0["url"] as? String })
                if let json = self.filesJSON(files) {
                    self.web.run("nativeRefresh(\(json))")
                }
            }
        }
    }

    // MARK: 删除（移到废纸篓）
    func trash(_ body: [String: Any]) {
        let items = (body["items"] as? [[String: Any]]) ?? []
        // 只接受软件自己扫描到的视频，网页传来的其它路径一律忽略
        let urls = items.compactMap { $0["url"] as? String }.filter { knownURLs.contains($0) }
            .compactMap(URL.init(string:)).filter { $0.isFileURL }
        guard !urls.isEmpty else { return }
        // 不弹确认框，直接放进废纸篓（可以在废纸篓里「放回原处」）；处理中再按不会重复删
        if trashBusy { return }
        trashBusy = true
        do {
            // 交给访达放进废纸篓，这样在废纸篓里可以右键「放回原处」
            NSWorkspace.shared.recycle(urls) { moved, err in
                DispatchQueue.main.async {
                    let ok = moved.count
                    let failed = urls.filter { moved[$0] == nil }.map { $0.lastPathComponent }
                    var msg = ok == 0 ? "没删掉" : (ok == 1 && urls.count == 1 ? "已把 \(urls[0].lastPathComponent) 移到废纸篓" : "已移到废纸篓 \(ok) 条") + "（删错了可在废纸篓右键「放回原处」）"
                    if !failed.isEmpty { msg += (ok == 0 ? "：" : "，\(failed.count) 条没删掉：") + failed.joined(separator: "、") }
                    if ok == 0, let e = err { msg += "（\(e.localizedDescription)）" }
                    if let d = try? JSONSerialization.data(withJSONObject: [msg]), let js = String(data: d, encoding: .utf8) {
                        self.web.run("toast(\(js)[0],3500)")
                    }
                    self.poll(force: true)
                    self.trashBusy = false
                }
            }
        }
    }

    let videoExts: Set<String> = ["mp4", "mov", "m4v", "webm"]

    // MARK: 菜单
    func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        let cc = NSMenuItem(title: "清理缓存…", action: #selector(clearCacheMenu), keyEquivalent: "")
        cc.target = self
        appMenu.addItem(cc)
        let wl = NSMenuItem(title: "在浏览器里用（复制网址）", action: #selector(copyWebLink), keyEquivalent: "")
        wl.target = self
        appMenu.addItem(wl)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 速剪坊", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        let open = NSMenuItem(title: "打开视频文件夹…", action: #selector(openFolderMenu), keyEquivalent: "o")
        open.target = self
        fileMenu.addItem(open)
        let close = NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(close)
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        let undo = NSMenuItem(title: "撤销", action: #selector(undoMenu), keyEquivalent: "z")
        undo.target = self
        edit.addItem(undo)
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let winItem = NSMenuItem(); main.addItem(winItem)
        let win = NSMenu(title: "窗口")
        win.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let fs = NSMenuItem(title: "全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        win.addItem(fs)
        winItem.submenu = win

        NSApp.mainMenu = main
    }

    @objc func openFolderMenu() { openFolder() }
    @objc func clearCacheMenu() { clearCache() }

    // MARK: 清理缓存
    /// 文件夹占了多大（字节）
    static func dirSize(_ u: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var n: Int64 = 0
        for case let f as URL in en {
            let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { n += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return n
    }
    static func sizeText(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    /// 清理缓存：临时缓存（预览、音波分析、网页缓存）随时能清，会自动重建；
    /// 字幕识别结果要单独勾选（清了以后要重新识别、会花钱）。审片和剪辑记录（state.json）永远不动
    func clearCache() {
        if AppDelegate.exporting { jsToast("正在导出，导完再清理缓存"); return }
        let lib = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        let bid = Bundle.main.bundleIdentifier ?? "local.animation.quickreview"
        let webDirs = [lib.appendingPathComponent("Caches/\(bid)"), lib.appendingPathComponent("WebKit/\(bid)")]
        let webSize = webDirs.reduce(Int64(0)) { $0 + AppDelegate.dirSize($1) }
        let subDir = Gladia.cacheDir
        let subN = (try? FileManager.default.contentsOfDirectory(atPath: subDir.path).filter { $0.hasSuffix(".json") }.count) ?? 0
        let subSize = AppDelegate.dirSize(subDir)

        let a = NSAlert()
        a.messageText = "清理缓存"
        a.informativeText = "你的审片结果、剪辑、字幕修改、项目列表都不会被清掉。"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 92))
        let c1 = NSButton(checkboxWithTitle: "临时缓存（预览画面、音波分析、网页缓存，约 \(AppDelegate.sizeText(webSize))）", target: nil, action: nil)
        c1.state = .on; c1.frame = NSRect(x: 0, y: 66, width: 380, height: 20)
        let t1 = NSTextField(wrappingLabelWithString: "清掉后会自动重新生成，第一次打开项目会慢一点。")
        t1.font = .systemFont(ofSize: 11); t1.textColor = .secondaryLabelColor; t1.frame = NSRect(x: 18, y: 48, width: 362, height: 16)
        let c2 = NSButton(checkboxWithTitle: "字幕识别结果（\(subN) 个，\(AppDelegate.sizeText(subSize))）", target: nil, action: nil)
        c2.state = .off; c2.frame = NSRect(x: 0, y: 22, width: 380, height: 20)
        let t2 = NSTextField(wrappingLabelWithString: "⚠️ 清掉后要重新识别字幕，会再花 Gladia 的额度。")
        t2.font = .systemFont(ofSize: 11); t2.textColor = .systemOrange; t2.frame = NSRect(x: 18, y: 2, width: 362, height: 16)
        [c1, t1, c2, t2].forEach { box.addSubview($0) }
        a.accessoryView = box
        a.addButton(withTitle: "清理"); a.addButton(withTitle: "取消")
        a.beginSheetModal(for: window) { r in
            self.window.makeFirstResponder(self.web)
            guard r == .alertFirstButtonReturn, c1.state == .on || c2.state == .on else { return }
            var freed: Int64 = 0, parts: [String] = []
            if c2.state == .on {
                let fs = (try? FileManager.default.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil)) ?? []
                for f in fs where f.pathExtension == "json" { try? FileManager.default.removeItem(at: f) }
                freed += subSize; parts.append("字幕识别结果 \(subN) 个")
            }
            let finish = {
                if c1.state == .on {
                    let left = webDirs.reduce(Int64(0)) { $0 + AppDelegate.dirSize($1) }
                    freed += max(0, webSize - left); parts.append("临时缓存")
                }
                self.jsToast("已清理：" + parts.joined(separator: "、") + "，腾出约 " + AppDelegate.sizeText(freed))
                self.web.run("window.mkPreview&&MKMODE&&mkPreview(0,true)")
            }
            if c1.state == .on {
                // 内存里的：音波分析、预览用的时间线、取帧器、文案配对结果
                AudioScan.lock.lock(); AudioScan.cache = [:]; AudioScan.lock.unlock()
                AppDelegate.makeQueue.async { AppDelegate.previewCache = nil; Maker.scrubGen = nil }
                ScriptAlign.pickLock.lock(); ScriptAlign.pickCache = [:]; ScriptAlign.pickLock.unlock()
                // 网页缓存（不动网页里存的数据，审片记录本来就存在 state.json）
                let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache]
                WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { DispatchQueue.main.async { finish() } }
            } else { finish() }
        }
    }
    /// ⌘Z：输入框里撤销打字；剪辑页撤销剪辑操作
    @objc func undoMenu() { web.run("window.appUndo&&appUndo()") }

    // MARK: 网页消息
    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], !remoteMode else { return }
        handle(body)
    }

    /// 网页发来的命令（软件窗口和浏览器都走这里）
    func handle(_ body: [String: Any]) {
        guard let cmd = body["cmd"] as? String else { return }
        if cmd.hasPrefix("mk") { mkHandle(cmd, body); return }
        if cmd.hasPrefix("hp") { hpHandle(cmd, body); return }
        switch cmd {
        case "open":
            openFolder()
        case "openPaths":
            // 项目首页：重新打开项目的文件夹（只认以前打开过的路径）
            let ok = Set(UserDefaults.standard.stringArray(forKey: "projRoots") ?? [])
            let ps = (body["paths"] as? [String] ?? []).filter { ok.contains($0) }
            let urls = ps.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if urls.isEmpty {
                web.run("toast('找不到这个项目的文件夹了，可能被移动、改名或删除')")
            } else { load(urls) }
        case "save":
            saveCSV(name: body["name"] as? String ?? "审片结果.csv", text: body["text"] as? String ?? "")
        case "store":
            if let s = body["data"] as? String { try? s.write(to: storeURL, atomically: true, encoding: .utf8) }
        case "resolve":
            exportResolve(body)
        case "trash":
            trash(body)
        case "regen":
            regen(body)
        case "prompt":
            promptFor(body)
        case "clearCache":
            clearCache()
        case "copy":
            if let t = body["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(t, forType: .string)
            }
        default:
            break
        }
    }

    func openFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "打开"
        p.message = "选择要审核的视频文件夹（可包含各系列的子文件夹）"
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let root = p.url else { return }
            self.load([root])
        }
    }

    func scan(_ root: URL) -> [[String: Any]] {
        let exts = videoExts
        let rootPath = root.resolvingSymlinksInPath().path
        var out: [[String: Any]] = []
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return out }
        for case let u as URL in en {
            guard exts.contains(u.pathExtension.lowercased()) else { continue }
            let rv = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = rv?.fileSize ?? 0
            let full = u.resolvingSymlinksInPath().path
            var rel = u.lastPathComponent
            if full.hasPrefix(rootPath + "/") { rel = String(full.dropFirst(rootPath.count + 1)) }
            out.append(["name": u.lastPathComponent,
                        "path": root.lastPathComponent + "/" + rel,
                        "url": u.absoluteString,
                        "size": size,
                        "mtime": rv?.contentModificationDate?.timeIntervalSince1970 ?? 0])
        }
        return out
    }

    // MARK: 导入达芬奇
    let resolveApp = URL(fileURLWithPath: "/Applications/DaVinci Resolve/DaVinci Resolve.app")

    func installResolveScript() -> Bool {
        guard let src = Bundle.main.url(forResource: "速剪坊导入", withExtension: "lua") else { return false }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent("速剪坊导入.lua")
            // 改名前装过的旧脚本「动画快审导入」：确认是本软件装的，就删掉，免得达芬奇菜单里出现两个
            let old = dir.appendingPathComponent("动画快审导入.lua")
            if let t = try? String(contentsOf: old, encoding: .utf8), t.hasPrefix("-- 动画快审导入") { try? FileManager.default.removeItem(at: old) }
            if FileManager.default.contentsEqual(atPath: src.path, andPath: dst.path) { return true }
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: src, to: dst)
            return true
        } catch { return false }
    }

    /// 生成 Lua 字符串字面量：除字母数字和常见安全符号外，所有字节都写成 \ddd
    static func luaString(_ s: String) -> String {
        var out = "\""
        for b in s.utf8 {
            let c = Character(UnicodeScalar(b))
            if (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || " /._-:()".contains(c) {
                out.append(c)
            } else {
                out += String(format: "\\%03d", b)
            }
        }
        return out + "\""
    }

    func exportResolve(_ body: [String: Any]) {
        guard let series = body["series"] as? [[String: Any]] else { return }
        let note = body["note"] as? String ?? ""
        let df = DateFormatter(); df.dateFormat = "MM-dd HH:mm"
        // 文件名/文件夹名可能含任意字符，一律转成转义过的 Lua 字符串，防止拼出可执行代码
        let q = AppDelegate.luaString
        var lua = "-- 由「速剪坊」生成，供达芬奇脚本「速剪坊导入」读取\nreturn {\n  created = \(q(df.string(from: Date()))),\n  series = {\n"
        var nSeries = 0, nClips = 0
        var missing: [String] = []
        for s in series {
            let name = s["name"] as? String ?? "未命名"
            var paths: [String] = []
            var w = 0, h = 0
            for str in s["clips"] as? [String] ?? [] {
                guard knownURLs.contains(str), let u = URL(string: str), u.isFileURL,
                      FileManager.default.fileExists(atPath: u.path) else {
                    missing.append(URL(string: str)?.lastPathComponent ?? str); continue
                }
                paths.append(u.path)
                if w == 0, let i = FCPXML.info(u) { w = i.w; h = i.h }
            }
            if paths.isEmpty { continue }
            nSeries += 1; nClips += paths.count
            lua += "    { name = \(q(name)), width = \(w), height = \(h), clips = {\n"
            lua += paths.map { "      \(q($0))," }.joined(separator: "\n")
            lua += "\n    } },\n"
        }
        lua += "  },\n}\n"

        let alert = NSAlert()
        let dataURL = storeURL.deletingLastPathComponent().appendingPathComponent("达芬奇导入.lua")
        do {
            try lua.write(to: dataURL, atomically: true, encoding: .utf8)
        } catch {
            alert.messageText = "准备导入失败"; alert.informativeText = error.localizedDescription; alert.runModal(); return
        }
        let installed = installResolveScript()

        alert.messageText = "已准备好：\(nSeries) 个系列，\(nClips) 条通过的视频"
        var info = "到达芬奇里：\n1. 先打开要放进去的时间线\n2. 点 工作区 → 脚本 → 速剪坊导入\n\n视频会按系列、按序号接到这条时间线的末尾，素材放进和时间线同名的素材箱。同一批只会导入一次，不会重复。\n\n如果菜单里还没有「速剪坊导入」，重启一次达芬奇即可。"
        if !installed { info += "\n\n⚠️ 脚本自动安装失败，请联系维护的人。" }
        if !missing.isEmpty { info += "\n\n找不到文件（已跳过）：" + missing.joined(separator: "、") }
        if !note.isEmpty { info += "\n\n" + note }
        alert.informativeText = info
        alert.addButton(withTitle: "打开达芬奇")
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window) { r in
            if r == .alertFirstButtonReturn, FileManager.default.fileExists(atPath: self.resolveApp.path) {
                NSWorkspace.shared.openApplication(at: self.resolveApp, configuration: NSWorkspace.OpenConfiguration())
            }
            self.window.makeFirstResponder(self.web)
        }
    }

    func saveCSV(name: String, text: String) {
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.canCreateDirectories = true
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let url = p.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                if let d = try? JSONSerialization.data(withJSONObject: ["已保存：" + url.lastPathComponent]),
                   let js = String(data: d, encoding: .utf8) {
                    self.web.run("toast(\(js)[0])")
                }
            } catch {
                let a = NSAlert(); a.messageText = "保存失败"; a.informativeText = error.localizedDescription; a.runModal()
            }
            self.window.makeFirstResponder(self.web)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
