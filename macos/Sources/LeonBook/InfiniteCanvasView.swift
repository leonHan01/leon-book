import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct InfiniteCanvasView: View {
    @ObservedObject var model: NativeAppModel
    @State private var isLoading = true
    @State private var loadingError: String?
    @State private var reloadRequest = 0

    var body: some View {
        let workspacePath = model.dataDirectoryPath
        InfiniteCanvasWebView(store: model.store, reloadRequest: reloadRequest, onSave: { model.scheduleBackup() }, onReady: {
            guard model.dataDirectoryPath == workspacePath else { return }
            isLoading = false
        }, onLoadFailure: { message in
            guard model.dataDirectoryPath == workspacePath else { return }
            loadingError = message
            isLoading = false
        }) { slug in
            model.openArticleLink(slug, disposition: .currentTab)
        }
        .id(workspacePath)
        .overlay {
            if let loadingError {
                VStack(spacing: 12) {
                    Text("画布加载失败").font(.headline)
                    Text(loadingError).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("重新加载") {
                        self.loadingError = nil
                        isLoading = true
                        reloadRequest += 1
                    }
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.regularMaterial)
            } else if isLoading {
                NativeNavigationLoadingView(section: .canvas, sidebarWidth: nil, isActive: true)
            }
        }
        .onChange(of: workspacePath) { _ in loadingError = nil; isLoading = true }
    }
}

/// Serializes writes; a queued newer edit can never be overwritten by an older completion.
@MainActor
final class InfiniteCanvasWriter {
    let store: LocalBlogStore
    var snapshot: InfiniteCanvasSnapshot
    let originalID: String
    var latestDocument: InfiniteCanvasDocument
    var pending: InfiniteCanvasDocument?
    private var validationFailure: Error?
    private var editTimer: Task<Void, Never>?
    var hasPendingEdits: Bool { editTimer != nil || pending != nil }
    var failure: Error?
    var task: Task<Void, Never>?
    var onSave: ((InfiniteCanvasSnapshot, Bool) -> Void)?
    var onError: ((Error) -> Void)?

    init(store: LocalBlogStore, snapshot: InfiniteCanvasSnapshot) {
        self.store = store
        self.snapshot = snapshot
        originalID = snapshot.id
        latestDocument = snapshot.document
    }

    func enqueueJSON(_ raw: String) throws {
        do {
            enqueue(try .decode(Data(raw.utf8)))
        } catch {
            validationFailure = error
            throw error
        }
    }

    func edit(field: String, itemID: String, value: String) throws {
        switch field {
        case "title":
            latestDocument.leonbook.title = value
        case "text":
            guard let index = latestDocument.nodes.firstIndex(where: { $0.id == itemID && $0.type == "text" && $0.leonbook == nil }) else {
                throw InfiniteCanvasError.conflict
            }
            latestDocument.nodes[index].text = value
        case "label":
            if let index = latestDocument.edges.firstIndex(where: { $0.id == itemID }) {
                latestDocument.edges[index].label = value
            } else if let index = latestDocument.nodes.firstIndex(where: { $0.id == itemID }) {
                latestDocument.nodes[index].label = value
            } else { throw InfiniteCanvasError.conflict }
        default: throw InfiniteCanvasError.conflict
        }
        editTimer?.cancel()
        editTimer = Task {
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            commitEdits()
        }
    }

    func commitEdits() {
        guard editTimer != nil else { return }
        enqueue(latestDocument)
    }

    func enqueue(_ document: InfiniteCanvasDocument) {
        let edited = editTimer != nil
        editTimer?.cancel()
        editTimer = nil
        validationFailure = nil
        if !edited && document == latestDocument && failure == nil {
            if task == nil { onSave?(snapshot, false) }
            return
        }
        latestDocument = document
        pending = document
        failure = nil
        guard task == nil else { return }
        task = Task {
            while let document = pending {
                pending = nil
                do {
                    var forked = false
                    do {
                        snapshot = try await store.saveCanvas(id: snapshot.id, document: document, expectedRevision: snapshot.revision)
                    } catch InfiniteCanvasError.conflict {
                        var copy = document
                        copy.leonbook.title = String(copy.leonbook.title.prefix(180)) + NativeLocalization.text(" · 冲突副本")
                        snapshot = try await store.saveCanvas(id: UUID().uuidString.lowercased(), document: copy, expectedRevision: nil)
                        latestDocument.leonbook.title = copy.leonbook.title
                        pending?.leonbook.title = copy.leonbook.title
                        forked = true
                    }
                    if validationFailure == nil || forked { onSave?(snapshot, forked) }
                } catch {
                    pending = pending ?? document
                    failure = error
                    onError?(error)
                    break
                }
            }
            task = nil
        }
    }

    func flush() async throws {
        repeat {
            commitEdits()
            if let task { await task.value }
        } while task != nil || editTimer != nil
        if let validationFailure { throw validationFailure }
        if let failure { throw failure }
    }
}

struct InfiniteCanvasWebView: NSViewRepresentable {
    @Environment(\.nativeAppPalette) private var appPalette
    @Environment(\.locale) private var locale
    private var language: NativeAppLanguage { locale.identifier.hasPrefix("en") ? .english : .simplifiedChinese }

    let store: LocalBlogStore
    var reloadRequest = 0
    var onSave: () -> Void = {}
    var onReady: () -> Void = {}
    var onLoadFailure: (String) -> Void = { _ in }
    var onOpenArticle: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, onSave: onSave, onReady: onReady, onLoadFailure: onLoadFailure, onOpenArticle: onOpenArticle)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        NativeWebLocalization.install(on: configuration, language: language)
        context.coordinator.language = language
        configuration.websiteDataStore = .nonPersistent()
        let resources = InfiniteCanvasResources(store: store)
        context.coordinator.resources = resources
        configuration.setURLSchemeHandler(resources, forURLScheme: "leoncanvas")
        configuration.userContentController.add(context.coordinator, name: "canvas")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.webView = view
        context.coordinator.palette = appPalette
        context.coordinator.reloadRequest = reloadRequest
        view.load(URLRequest(url: Coordinator.pageURL))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.reloadRequest != reloadRequest {
            context.coordinator.reloadRequest = reloadRequest
            context.coordinator.retryLoading()
        }
        if context.coordinator.language != language {
            context.coordinator.language = language
            if context.coordinator.isReady { NativeWebLocalization.apply(language, to: view) }
        }
        if context.coordinator.palette != appPalette {
            context.coordinator.palette = appPalette
            if context.coordinator.isReady { NativeWebTheme.apply(appPalette, to: view) }
        }
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        // Every committed interaction has already reached the writer, which finishes
        // independently of the view. Do not cancel pending disk writes on navigation.
        coordinator.writer?.commitEdits()
        coordinator.webView = nil
        coordinator.resources?.cancelAll()
        coordinator.resources = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: "canvas")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        static let pageURL = URL(string: "leoncanvas://app/InfiniteCanvas.html")!
        let store: LocalBlogStore
        let onSave: () -> Void
        let onReady: () -> Void
        let onLoadFailure: (String) -> Void
        let onOpenArticle: (String) -> Void
        var resources: InfiniteCanvasResources?
        weak var webView: WKWebView?
        var writer: InfiniteCanvasWriter?
        private var generation = 0
        var palette = NativeAppPalette(theme: .classic, colorScheme: .light)
        var isReady = false
        var reloadRequest = 0
        var language = NativeLocalization.currentLanguage

        init(store: LocalBlogStore, onSave: @escaping () -> Void = {}, onReady: @escaping () -> Void = {},
             onLoadFailure: @escaping (String) -> Void = { _ in }, onOpenArticle: @escaping (String) -> Void) {
            self.store = store
            self.onSave = onSave
            self.onReady = onReady
            self.onLoadFailure = onLoadFailure
            self.onOpenArticle = onOpenArticle
        }

        func retryLoading() {
            Task {
                do {
                    if let writer, let pending = writer.pending, writer.failure != nil { writer.enqueue(pending) }
                    try await writer?.flush()
                    guard let webView else { return }
                    isReady = false
                    webView.load(URLRequest(url: Self.pageURL))
                } catch {
                    if webView != nil { onLoadFailure(error.localizedDescription) }
                }
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { onLoadFailure(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { onLoadFailure(error.localizedDescription) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onLoadFailure(NativeLocalization.text("画布进程已退出。请重新加载画布。"))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !isReady else { return }
            webView.evaluateJavaScript("Boolean(window.LeonCanvas)") { [weak self] result, _ in
                guard let self, self.webView != nil, !self.isReady, result as? Bool != true else { return }
                self.onLoadFailure(NativeLocalization.text("无法加载画布组件，请重新加载。"))
            }
        }

        func send(_ action: String, _ payload: [String: Any] = [:]) {
            webView?.callAsyncJavaScript("window.LeonCanvas.receive(action, payload)", arguments: ["action": action, "payload": payload], in: nil, in: .page) { _ in }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == "app",
                  message.frameInfo.request.url?.scheme == "leoncanvas",
                  let payload = message.body as? [String: Any], let type = payload["type"] as? String else { return }
            if (type == "save" || type == "edit"), let writer {
                do {
                    guard let id = payload["id"] as? String, [writer.originalID, writer.snapshot.id].contains(id) else { return }
                    if type == "edit", let field = payload["field"] as? String,
                       let itemID = payload["itemID"] as? String, let value = payload["value"] as? String {
                        try writer.edit(field: field, itemID: itemID, value: value)
                    } else if let raw = payload["document"] as? String {
                        try writer.enqueueJSON(raw)
                    }
                } catch { send("error", ["message": error.localizedDescription]) }
                return
            }
            Task {
                do { try await handle(type, payload) }
                catch { send("error", ["message": error.localizedDescription, "canRetrySave": writer?.failure != nil]) }
            }
        }

        private func handle(_ type: String, _ payload: [String: Any]) async throws {
            switch type {
            case "ready":
                // Keep the native loading surface through script startup and
                // initial catalog/document loading, including the error path.
                defer { if webView != nil { onReady() } }
                isReady = true
                if let webView {
                    NativeWebTheme.apply(palette, to: webView)
                    NativeWebLocalization.apply(language, to: webView)
                }
                let list = try await store.listCanvases()
                send("catalog", ["items": list])
                let root = store.rootURL.path
                let recent = UserDefaults.standard.string(forKey: "canvas.last.\(root)")
                if let id = list.first(where: { $0["id"] == recent })?["id"] ?? list.first?["id"] { try await open(id) }
            case "open":
                if let id = payload["id"] as? String { try await open(id) }
            case "create":
                try await writer?.flush()
                let snapshot = try await store.saveCanvas(id: UUID().uuidString.lowercased(), document: InfiniteCanvasDocument(), expectedRevision: nil)
                bind(snapshot)
                try await catalog()
            case "library":
                let query = payload["query"] as? String ?? ""
                let kind = payload["kind"] as? String ?? "article"
                var items: [[String: String]] = []
                if kind == "moment" {
                    let page = try await store.listMomentPage(matching: NativeMomentFilter(searchText: query), limit: 100)
                    items = page.moments.map { ["id": $0.id, "title": String($0.text.prefix(80)), "subtitle": $0.createdAt, "kind": "moment"] }
                } else {
                    let articles: [NativeArticleSummary]
                    if query.isEmpty { articles = Array(try await store.listArticles().prefix(100)) }
                    else {
                        let results = try await store.search(query, restrictingTo: [.article], limit: 100)
                        articles = try await store.listArticleSummaries(slugs: results.map(\.documentID))
                    }
                    items = articles.map { ["id": $0.slug, "title": $0.title, "subtitle": $0.excerpt, "kind": "article", "file": "articles/" + $0.sourceRelativePath] }
                }
                send("library", ["items": items, "query": query, "kind": kind])
            case "content":
                guard let nodeID = payload["nodeID"] as? String, let writer,
                      payload["id"] as? String == writer.snapshot.id,
                      let node = writer.latestDocument.nodes.first(where: { $0.id == nodeID }) else { return }
                let boardID = writer.snapshot.id
                do {
                    var result = try await content(node)
                    result["id"] = boardID; result["nodeID"] = nodeID
                    send("content", result)
                } catch {
                    send("content", ["id": boardID, "nodeID": nodeID, "error": NativeLocalization.text("原内容已移动、删除或暂时不可用。")])
                }
            case "openArticle":
                if let slug = payload["slug"] as? String {
                    try await writer?.flush()
                    onOpenArticle(slug)
                }
            case "external":
                if let raw = payload["url"] as? String, let url = InfiniteCanvasDocument.webURL(raw) { NSWorkspace.shared.open(url) }
            case "attachment": try await addAttachment()
            case "openFile":
                if let path = payload["path"] as? String, let file = await store.canvasResourceURL(path: path) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            case "export":
                try await writer?.flush()
                guard let writer else { return }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "canvas") ?? .json]
                panel.nameFieldStringValue = writer.snapshot.document.leonbook.title + ".canvas"
                if panel.runModal() == .OK, let url = panel.url {
                    try await writer.flush()
                    let data = try await store.canvasExportData(writer.snapshot.document)
                    try data.write(to: url, options: .atomic)
                }
            case "import":
                try await writer?.flush()
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "canvas") ?? .json, .json]
                panel.canChooseDirectories = false
                if panel.runModal() == .OK, let url = panel.url {
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= InfiniteCanvasDocument.maximumBytes else { throw InfiniteCanvasError.invalid(NativeLocalization.text("画布超过 8 MB。")) }
                    var document = try InfiniteCanvasDocument.decode(Data(contentsOf: url))
                    if document.leonbook.title == "未命名画布" { document.leonbook.title = String(url.deletingPathExtension().lastPathComponent.prefix(200)) }
                    let snapshot = try await store.saveCanvas(id: UUID().uuidString.lowercased(), document: document, expectedRevision: nil)
                    bind(snapshot)
                    try await catalog()
                }
            case "delete":
                try await writer?.flush()
                guard let writer else { return }
                let alert = NSAlert()
                alert.messageText = NativeLocalization.text("删除“\(writer.snapshot.document.leonbook.title)”？")
                alert.informativeText = NativeLocalization.text("不会删除引用的文章和素材。画布文件会移入 canvases/.trash。")
                alert.addButton(withTitle: NativeLocalization.text("取消")); alert.addButton(withTitle: NativeLocalization.text("删除画布"))
                if alert.runModal() == .alertSecondButtonReturn {
                    try await store.deleteCanvas(id: writer.snapshot.id, expectedRevision: writer.snapshot.revision)
                    onSave()
                    self.writer = nil
                    send("empty")
                    try await catalog()
                }
            case "retry": if let writer, let pending = writer.pending { writer.enqueue(pending) }
            default: break
            }
        }

        private func catalog() async throws { send("catalog", ["items": try await store.listCanvases()]) }

        private func open(_ id: String) async throws {
            generation += 1
            let token = generation
            try await writer?.flush()
            let snapshot = try await store.loadCanvas(id: id)
            guard token == generation else { return }
            bind(snapshot)
        }

        private func bind(_ snapshot: InfiniteCanvasSnapshot) {
            let writer = InfiniteCanvasWriter(store: store, snapshot: snapshot)
            self.writer = writer
            writer.onSave = { [weak self, weak writer] snapshot, forked in
                guard let self, self.writer === writer else { return }
                self.onSave()
                self.send("saved", ["id": snapshot.id, "title": snapshot.document.leonbook.title, "forked": forked, "pending": writer?.hasPendingEdits == true])
                if forked { Task { try? await self.catalog() } }
            }
            writer.onError = { [weak self, weak writer] error in
                guard let self, self.writer === writer else { return }
                self.send("error", ["message": NativeLocalization.text("保存失败：\(error.localizedDescription)"), "canRetrySave": true])
            }
            if let data = try? snapshot.document.encoded(), let raw = String(data: data, encoding: .utf8) {
                send("load", ["id": snapshot.id, "document": raw])
            }
            UserDefaults.standard.set(snapshot.id, forKey: "canvas.last.\(store.rootURL.path)")
        }

        private func addAttachment() async throws {
            guard let writer else { return }
            let boardID = writer.snapshot.id
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            guard panel.runModal() == .OK else { return }
            for url in panel.urls {
                let type = UTType(filenameExtension: url.pathExtension)
                let kind = type?.conforms(to: .image) == true ? "image" : type?.conforms(to: .movie) == true ? "video" : type?.conforms(to: .audio) == true ? "audio" : "file"
                let media = try await store.uploadMedia(fileURL: url, kind: kind, slug: "canvases")
                guard self.writer === writer else { return }
                send("addFile", ["id": boardID, "file": String(media.url.dropFirst()), "title": media.name])
            }
        }

        private func content(_ node: InfiniteCanvasDocument.Node) async throws -> [String: Any] {
            if let reference = node.leonbook, reference.kind == "article" {
                let article = try await store.getArticle(slug: reference.id)
                return ["kind": "article", "title": article.title, "html": RichArticleDocument.convertingLegacyBody(article.body), "source": article.sourceRelativePath]
            }
            if let reference = node.leonbook, reference.kind == "moment" {
                let moment = try await store.getMoment(id: reference.id)
                return ["kind": "moment", "title": NativeLocalization.text("微博 · \(moment.createdAt.prefix(10))"), "text": moment.text,
                        "media": moment.images.map { ["path": $0.url, "kind": $0.kind, "name": $0.name] }]
            }
            guard let path = node.file, let url = await store.canvasResourceURL(path: path) else { throw NativeStoreError.notFound }
            let type = UTType(filenameExtension: url.pathExtension)
            let kind = type?.conforms(to: .image) == true ? "image" : type?.conforms(to: .movie) == true ? "video" : type?.conforms(to: .audio) == true ? "audio" : url.pathExtension.lowercased() == "pdf" ? "pdf" : "file"
            if ["md", "txt", "html"].contains(url.pathExtension.lowercased()) {
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 2 * 1024 * 1024 else { throw InfiniteCanvasError.invalid(NativeLocalization.text("文件过大，请在外部打开。")) }
                let body = try String(contentsOf: url, encoding: .utf8)
                return ["kind": "article", "title": node.leonbook?.title ?? url.lastPathComponent,
                        "html": url.pathExtension.lowercased() == "html" ? body : RichArticleDocument.convertingLegacyBody(body),
                        "source": path.hasPrefix("articles/") ? String(path.dropFirst(9)) : path]
            }
            return ["kind": kind, "title": node.leonbook?.title ?? url.lastPathComponent, "path": path]
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if action.targetFrame?.isMainFrame != false {
                decisionHandler(url?.scheme == "leoncanvas" && url?.host == "app" ? .allow : .cancel)
            } else {
                decisionHandler(url?.scheme == "https" || url?.scheme == "http" || url?.scheme == "about" || (url?.scheme == "leoncanvas" && url?.host == "media") ? .allow : .cancel)
            }
        }
    }
}

/// Small bundled runtime plus bounded, streamed reads from the current workspace.
final class InfiniteCanvasResources: NSObject, WKURLSchemeHandler {
    let store: LocalBlogStore
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    init(store: LocalBlogStore) { self.store = store }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        if url.host == "app" {
            let name = url.lastPathComponent
            guard ["InfiniteCanvas.html", "InfiniteCanvas.css", "InfiniteCanvas.js"].contains(name),
                  let file = Bundle.leonBookResources.url(forResource: (name as NSString).deletingPathExtension, withExtension: (name as NSString).pathExtension),
                  let data = try? Data(contentsOf: file) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            let mime = name.hasSuffix(".html") ? "text/html" : name.hasSuffix(".css") ? "text/css" : "text/javascript"
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8"))
            task.didReceive(data); task.didFinish()
            return
        }
        guard url.host == "media", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let path = parts.queryItems?.first(where: { $0.name == "path" })?.value else { task.didFailWithError(URLError(.badURL)); return }
        let source = parts.queryItems?.first(where: { $0.name == "source" })?.value
        let key = ObjectIdentifier(task)
        tasks[key] = Task { @MainActor [weak self, store] in
            defer { self?.tasks.removeValue(forKey: key) }
            do {
                guard let file = await store.canvasResourceURL(path: path, source: source), !Task.isCancelled else { throw URLError(.fileDoesNotExist) }
                try await RichArticleMediaResponse.send(
                    fileURL: file,
                    request: task.request,
                    extraHeaders: ["Access-Control-Allow-Origin": "*"],
                    onResponse: { task.didReceive($0) },
                    onData: { task.didReceive($0) }
                )
                if !Task.isCancelled { task.didFinish() }
            } catch { if !Task.isCancelled { task.didFailWithError(error) } }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { tasks.removeValue(forKey: ObjectIdentifier(task))?.cancel() }

    func cancelAll() {
        let active = Array(tasks.values)
        tasks.removeAll()
        for task in active { task.cancel() }
    }
}
