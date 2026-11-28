import AppKit
import SwiftUI
import WebKit
import ObjectiveC
import UniformTypeIdentifiers

// This view is placed inside the original monochrome surface: the host owns
// background colour, blur, corner mask and desktop positioning.
private final class MediaModel: NSObject, ObservableObject, WKNavigationDelegate, URLSessionDownloadDelegate {
    struct Resource: Identifiable { let id = UUID(); let url: URL; let kind: String; let label: String }
    @Published var link = ""
    @Published var title = ""
    @Published var resources: [Resource] = []
    @Published var kind = "audio"
    @Published var selectedResource = ""
    @Published var message = "粘贴分享链接，或直接拖到这里" { didSet { writeTestReport() } }
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var settings = false
    @Published var ink = NSColor.white
    @Published var accent = NSColor.systemBlue
    @Published var folderName = "选择保存文件夹"
    @Published var verification = false
    @Published var captchaCode = ""
    @Published var captchaImage: NSImage?
    private var captchaID = ""
    weak var window: NSWindow?
    var fixed = false
    private var directory: URL?
    private var scoped = false
    private var ready = false
    private var pending: URL?
    private var waiting: [Resource] = []
    private var current: Resource?
    private var completed = 0
    private var total = 0
    private var lastFile: URL?
    private var task: URLSessionDownloadTask?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    private lazy var web: WKWebView = {
        let w = WKWebView(frame: NSRect(x: 0,y: 0,width: 760,height: 600)); w.navigationDelegate = self
        return w
    }()
    private var verifyWindow: NSWindow?
    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "custom.media.directory") {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) { directory = u; folderName = u.path }
        }
    }
    private func writeTestReport() {
        #if MEDIA_DOWNLOAD_TEST
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MediaDownloadTest")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let report: [String: Any] = ["message": message, "resourceCount": resources.count, "types": Array(Set(resources.map(\.kind))).sorted(), "completed": completed, "busy": busy]
        if let data = try? JSONSerialization.data(withJSONObject: report) { try? data.write(to: root.appendingPathComponent("report.json"), options: .atomic) }
        #endif
    }
    func startTest() {
        #if MEDIA_DOWNLOAD_TEST
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MediaDownloadTest/Files")
        try? FileManager.default.createDirectory(at: directory!, withIntermediateDirectories: true)
        link = Bundle.main.object(forInfoDictionaryKey: "WidgetifyMediaTestLink") as? String ?? ""
        kind = Bundle.main.object(forInfoDictionaryKey: "WidgetifyMediaTestKind") as? String ?? "audio"
        parse()
        #endif
    }
    func chooseDirectory() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.prompt = "保存到这里"
        panel.begin { [weak self] result in
            guard result == .OK, let self, let url = panel.url else { return }
            do {
                let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(data, forKey: "custom.media.directory"); self.directory = url; self.folderName = url.path
            } catch { self.message = "无法保存目录授权，请重新选择" }
        }
    }
    static func extractURL(_ text: String) -> URL? {
        let value = text.replacingOccurrences(of: "https\\://", with: "https://").replacingOccurrences(of: "http\\://", with: "http://")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue), let match = detector.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)), let url = match.url, ["http","https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
    func parse() {
        guard !busy else { return }
        guard let url = Self.extractURL(link) else { message = "请输入有效的视频或图文链接"; return }
        busy = true; title = ""; resources = []; message = "正在解析…"; pending = url
        if ready { runParse(url) } else { web.load(URLRequest(url: URL(string: "https://greenvideo.cc/")!)) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        if let url = pending { pending = nil; runParse(url) }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail("解析站连接失败，请重试") }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail("解析站加载失败，请重试") }
    private func fail(_ text: String) { busy = false; message = text }
    private func runParse(_ url: URL) {
        // Run the site's own normal request adapter in its origin, with its own
        // temporary keys. No AI, account credential or browser credential access.
        let script = """
        const scripts = [...document.querySelectorAll('script[src]')].map(x=>x.src).filter(x=>x.includes('/_nuxt/'));
        if (!scripts.length) throw new Error('网页结构已变化');
        const root = await (await fetch(scripts[0])).text();
        const names = [...new Set([...root.matchAll(/["'\\/]([A-Za-z0-9_-]+\\.js)["']/g)].map(x=>x[1]))];
        let adapter = null;
        for (let i=0;i<names.length;i+=12) {
          const batch = await Promise.all(names.slice(i,i+12).map(async n=>({n,s:await (await fetch('/_nuxt/'+n)).text()})));
          adapter = batch.find(x=>x.s.includes('/auth/keys')&&x.s.includes('KdSystem'));
          if(adapter) break;
        }
        if(!adapter) throw new Error('解析接口已更新');
        const mod = await import('/_nuxt/'+adapter.n);
        const store = mod.u(); await store.useReqPublicKey();
        const body = {url:input}; if (captchaID && captchaCode) { body.captchaId=captchaID; body.captchaCode=captchaCode; }
        const result = await mod.a('/video/cnSimpleExtract',{method:'post',body});
        if (result.code===4291) { const c=await mod.a('/extract/captcha',{method:'get'}); result.challenge=c.data; }
        return JSON.stringify(result);
        """
        web.callAsyncJavaScript(script, arguments: ["input": url.absoluteString, "captchaID": captchaID, "captchaCode": captchaCode], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            self.busy = false
            do {
                let value = try result.get()
                guard let string = value as? String, let data = string.data(using: .utf8), let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { self.fail("解析站返回格式异常"); return }
                guard result["code"] as? Int == 200, let body = result["data"] as? [String: Any] else {
                    self.verification = result["code"] as? Int == 4291
                    if self.verification, let c = result["challenge"] as? [String:Any], let id = c["captchaId"] as? String, let image = c["imageBase64"] as? String, let bytes = Data(base64Encoded: image.components(separatedBy:",").last ?? image) {
                        self.captchaID = id; self.captchaImage = NSImage(data:bytes); self.captchaCode = ""
                    }
                    self.fail(self.verification ? "输入验证码后，再点解析链接" : (result["message"] as? String ?? "解析失败，请稍后重试")); return
                }
                self.verification = false; self.captchaID = ""; self.captchaCode = ""; self.captchaImage = nil; self.title = body["displayTitle"] as? String ?? "下载资源"
                self.resources = (body["videoItemVoList"] as? [[String: Any]] ?? []).compactMap { item in
                    guard let raw = item["baseUrl"] as? String, let url = URL(string: raw), ["http","https"].contains(url.scheme ?? ""), let type = item["fileType"] as? String, ["audio","video","image"].contains(type), item["quality"] as? String != "封面", item["canDownload"] as? Bool != false else { return nil }
                    return Resource(url: url, kind: type, label: item["qualityAlias"] as? String ?? type)
                }
                if !self.resources.contains(where: {$0.kind == self.kind}) { self.kind = self.resources.first?.kind ?? "audio" }
                self.selectedResource = self.resources.first(where: { $0.kind == self.kind })?.id.uuidString ?? ""
                self.message = self.resources.isEmpty ? "未找到可下载资源" : "解析完成，选择资源后下载"
                #if MEDIA_DOWNLOAD_TEST
                if !self.resources.isEmpty { self.download() }
                #endif
            } catch { self.fail("解析失败，可能是网络异常或网站接口已更新") }
        }
    }
    func showVerification() {
        if verifyWindow == nil { let w = NSWindow(contentRect: web.frame, styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false); w.title = "GreenVideo 网站验证"; w.contentView = web; w.isReleasedWhenClosed = false; verifyWindow = w }
        verifyWindow?.makeKeyAndOrderFront(nil)
    }
    func download() {
        guard !busy else { return }
        guard let directory else { settings = true; message = "请先选择保存文件夹"; return }
        let options = resources.filter { $0.kind == kind }
        waiting = kind == "image" ? options : [options.first(where: { $0.id.uuidString == selectedResource }) ?? options.first].compactMap { $0 }
        guard !waiting.isEmpty else { return }
        scoped = directory.startAccessingSecurityScopedResource()
        busy = true; completed = 0; total = waiting.count; progress = 0; nextDownload()
    }
    private func nextDownload() {
        guard !waiting.isEmpty else { busy = false; message = "已保存 \(completed) 个文件"; releaseDirectory(); return }
        current = waiting.removeFirst(); message = "正在下载 \(completed+1)/\(total)…"
        task = session.downloadTask(with: current!.url); task?.resume()
    }
    func cancel() { waiting = []; task?.cancel(); task = nil; current = nil; busy = false; message = "已取消下载"; releaseDirectory() }
    private func releaseDirectory() { if scoped { directory?.stopAccessingSecurityScopedResource(); scoped = false } }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress = (Double(completed) + Double(totalBytesWritten)/Double(totalBytesExpectedToWrite))/Double(total) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask.taskIdentifier == task?.taskIdentifier, let directory, let resource = current else { return }
        guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode), !(response.mimeType ?? "").contains("text/") else { waiting = []; fail("下载地址失效，请重新解析"); releaseDirectory(); return }
        let mime = response.mimeType ?? ""
        let ext = UTType(mimeType: mime)?.preferredFilenameExtension ?? (resource.kind == "audio" ? "mp3" : resource.kind == "image" ? "jpg" : "mp4")
        let stem = String(title.prefix(60)).components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r")).joined(separator: "_")
        let name = stem.isEmpty ? "下载" : stem
        var file = directory.appendingPathComponent(name + (total > 1 ? "-\(completed+1)" : "") + "." + ext)
        var index = 2
        while FileManager.default.fileExists(atPath: file.path) { file = directory.appendingPathComponent(name + "-\(index)." + ext); index += 1 }
        do { try FileManager.default.moveItem(at: location, to: file); lastFile = file; completed += 1; progress = Double(completed)/Double(total); nextDownload() }
        catch { waiting = []; fail("保存失败，请检查目录权限和磁盘空间"); releaseDirectory() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, (error as NSError).code != NSURLErrorCancelled { waiting = []; fail("下载中断，请重新解析后重试"); releaseDirectory() }
    }
    func reveal() { if let file = lastFile { NSWorkspace.shared.activateFileViewerSelecting([file]) } else if let directory { NSWorkspace.shared.open(directory) } }
}

private struct MediaButton: ButtonStyle {
    var primary = false
    var accent: Color = .accentColor
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).padding(.horizontal,12).padding(.vertical,6)
            .foregroundColor(primary ? .white : .primary)
            .background { if primary { RoundedRectangle(cornerRadius: 8).fill(accent) } else { RoundedRectangle(cornerRadius: 8).fill(.ultraThinMaterial) } }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(primary ? 0 : 0.12)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.spring(response: 0.25,dampingFraction: 0.7), value: configuration.isPressed)
    }
}
private struct MediaCard: View {
    @ObservedObject var model: MediaModel
    @State private var targeted = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing:8) {
                Text("媒体下载").font(.system(size:14,weight:.semibold)).background(WidgetDragHandle(fixed:model.fixed,positionKey:"custom.media.position").accessibilityHidden(true))
                WidgetDragHandle(fixed:model.fixed,positionKey:"custom.media.position").frame(maxWidth:.infinity).frame(height:22)
                Button { model.settings.toggle() } label: { Image(systemName:model.settings ? "xmark" : "slider.horizontal.3") }.buttonStyle(.plain).help(model.settings ? "返回下载" : "下载设置")
            }
            Divider()
            if model.settings {
                VStack(alignment:.leading,spacing:8) {
                    Text("保存位置").font(.system(size:12,weight:.medium))
                    Text(model.folderName).font(.system(size:11)).foregroundColor(.secondary).lineLimit(2).textSelection(.enabled)
                    HStack {
                        Button("选择文件夹…",action:model.chooseDirectory).buttonStyle(MediaButton()).disabled(model.busy)
                        Spacer()
                        Button { model.reveal() } label: { Image(systemName:"folder") }.buttonStyle(.plain).help("打开保存位置")
                    }
                }
                Spacer(minLength:0)
            } else {
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        HStack(spacing:8) {
                            TextField("输入或拖入链接",text:$model.link).textFieldStyle(.plain).font(.system(size:12)).padding(8)
                                .background(Color.primary.opacity(targeted ? 0.12 : 0.055),in:RoundedRectangle(cornerRadius:7)).onSubmit(model.parse).disabled(model.busy)
                            Button("解析",action:model.parse).buttonStyle(MediaButton()).disabled(model.busy)
                        }
                        if model.verification, let image = model.captchaImage {
                            HStack(spacing:8) {
                                Image(nsImage:image).resizable().scaledToFit().frame(width:90,height:32).accessibilityLabel("网站验证码")
                                TextField("验证码",text:$model.captchaCode).textFieldStyle(.roundedBorder).onSubmit(model.parse)
                            }
                        }
                        if !model.resources.isEmpty {
                            HStack(spacing:8) {
                                Picker("下载类型",selection:$model.kind) {
                                    if model.resources.contains(where:{$0.kind=="video"}) { Text("视频").tag("video") }
                                    if model.resources.contains(where:{$0.kind=="audio"}) { Text("音频").tag("audio") }
                                    if model.resources.contains(where:{$0.kind=="image"}) { Text("图片").tag("image") }
                                }.pickerStyle(.segmented).labelsHidden().disabled(model.busy)
                                if model.kind != "image", model.resources.filter({$0.kind == model.kind}).count > 1 {
                                    Picker("清晰度",selection:$model.selectedResource) { ForEach(model.resources.filter{$0.kind == model.kind}) { r in Text(r.label).tag(r.id.uuidString) } }.labelsHidden().disabled(model.busy)
                                }
                            }
                        }
                    }
                }
                if model.busy && !model.resources.isEmpty { ProgressView(value:model.progress).tint(Color(nsColor:model.accent)) }
                HStack(spacing:8) {
                    Button { model.reveal() } label: { Image(systemName:"folder") }.buttonStyle(.plain).help("打开保存位置")
                    Text(model.link.isEmpty && model.resources.isEmpty ? "" : model.message).font(.system(size:11)).foregroundColor(.secondary).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).help(model.message)
                    if model.busy && !model.resources.isEmpty { Button("取消",action:model.cancel).buttonStyle(MediaButton()) }
                    else { Button("下载",action:model.download).buttonStyle(MediaButton(primary:true,accent:Color(nsColor:model.accent))).disabled(model.busy || model.resources.isEmpty) }
                }
            }
        }.padding(14).foregroundColor(Color(nsColor:model.ink)).environment(\.colorScheme,model.ink.usingColorSpace(.sRGB).map{$0.redComponent > 0.6 ? .dark : .light} ?? .dark)
        .onDrop(of:[UTType.url.identifier,UTType.plainText.identifier],isTargeted:$targeted) { providers in
            guard !model.busy, let provider = providers.first else { return false }
            if provider.canLoadObject(ofClass:URL.self) { _ = provider.loadObject(ofClass:URL.self) { url,_ in if let url { DispatchQueue.main.async { model.link=url.absoluteString; model.parse() } } }; return true }
            _ = provider.loadObject(ofClass:NSString.self) { text,_ in if let text = text as? String { DispatchQueue.main.async { model.link=text; model.parse() } } }; return true
        }
    }
}
private final class MediaHostingView: NSHostingView<MediaCard> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? (frame.contains(point) ? self : nil) }
}
private final class MediaAttachment: NSObject {
    let model = MediaModel()
    let host: MediaHostingView

    init(source: NSView, surface: NSView, window: NSWindow, theme: NSDictionary) {
        host = MediaHostingView(rootView: MediaCard(model: model))
        super.init()
        model.window = window
        restoreWidgetPosition(window, key: "custom.media.position")
        refresh(source: source, surface: surface, theme: theme)
        #if MEDIA_GRID_RECOVERY_TEST
        testNativeGridRefresh(source: source)
        #endif
        #if MEDIA_DOWNLOAD_TEST
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.model.startTest() }
        #endif
    }

    #if MEDIA_GRID_RECOVERY_TEST
    private func testNativeGridRefresh(source: NSView) {
        func grids(_ view: NSView) -> [NSScrollView] {
            if view === host { return [] }
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(grids)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            let original = grids(source)
            original.forEach { $0.isHidden = false; $0.alphaValue = 1 }
            let replacement = NSScrollView(frame: .zero)
            source.addSubview(replacement)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let passed = !original.isEmpty && original.allSatisfy { $0.isHidden } && replacement.isHidden
                let result: [String: Any] = ["passed": passed, "originalGrids": original.count,
                                             "replacementHidden": replacement.isHidden]
                if let data = try? JSONSerialization.data(withJSONObject: result),
                   let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                    try? data.write(to: cache.appendingPathComponent("media-grid-recovery-test.json"), options: .atomic)
                }
                replacement.removeFromSuperview()
            }
        }
    }
    #endif

    func refresh(source: NSView, surface: NSView, theme: NSDictionary) {
        if host.superview !== surface {
            host.removeFromSuperview()
            host.autoresizingMask = [.width, .height]
            surface.addSubview(host, positioned: .above, relativeTo: nil)
        }
        host.frame = surface.bounds
        // The native host can recreate its SwiftUI scroll view after launch.
        // Hide the new grid too, while leaving the original material in place.
        hideNativeWidgetScrolls(source, excluding: host)
        if let ink = theme["base"] as? NSColor, !ink.isEqual(model.ink) { model.ink = ink }
        if let accent = theme["accent"] as? NSColor, !accent.isEqual(model.accent) { model.accent = accent }
        model.fixed = theme["fixed"] as? Bool ?? false
    }
}

private var mediaKey: UInt8 = 0
func updateMediaDownload(_ window: NSWindow, _ theme: NSDictionary) {
    guard let source = window.contentView, let surface = nativeWidgetSurface(source) else { return }
    if let existing = objc_getAssociatedObject(source, &mediaKey) as? MediaAttachment {
        existing.refresh(source: source, surface: surface, theme: theme)
        return
    }
    let attachment = MediaAttachment(source: source, surface: surface, window: window, theme: theme)
    objc_setAssociatedObject(source, &mediaKey, attachment, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
}
func showMediaSettings(_ window: NSWindow) {
    if let source = window.contentView,
       let attachment = objc_getAssociatedObject(source, &mediaKey) as? MediaAttachment {
        attachment.model.settings = true
    }
}
