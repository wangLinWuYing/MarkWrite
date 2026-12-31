import Foundation
import AppKit
import SwiftUI
import Combine
import WebKit
import UniformTypeIdentifiers
import AVFoundation

extension Notification.Name {
    static let mwCursorMoved = Notification.Name("mw.cursorMoved")
    static let mwScrollEditorToLine = Notification.Name("mw.scrollEditorToLine")
    static let mwInsertText = Notification.Name("mw.insertText")
}

// MARK: - 侧栏条目

struct SidebarFile: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

// MARK: - 大纲条目

struct OutlineEntry: Identifiable, Hashable {
    /// 身份必须是「内容 + 行号」，不能用每次新建的 UUID。
    /// 以前这里是 `let id = UUID()`：每敲一个字都会在后台重新提取一次大纲，
    /// 所有条目都换成一批新 UUID，而 `activeOutlineID` 记的还是上一批的 ——
    /// 侧栏「当前小节」的高亮永远对不上，等于这个功能从来没亮过。
    var id: String { "\(line)#\(level)#\(text)" }
    let level: Int
    let text: String
    let line: Int
}

// MARK: - 工作区（v3.0：文件夹树 + 跨文档全文搜索）

struct WorkspaceNode: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDir: Bool
    let children: [WorkspaceNode]
    let canonicalPath: String
    var id: String { url.path }

    init(url: URL, name: String, isDir: Bool, children: [WorkspaceNode], canonicalPath: String? = nil) {
        self.url = url
        self.name = name
        self.isDir = isDir
        self.children = children
        self.canonicalPath = canonicalPath ?? url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

struct WorkspaceSearchHit: Identifiable, Hashable {
    let url: URL
    /// 文件名。命中的是 `chapters/一.md` 还是 `notes/一.md`，光看它分不出来，
    /// 所以侧栏还会用 `relPath` 把目录一起标出来。
    let file: String
    /// 相对工作区根目录的路径：同名章节在不同子目录里各有一份时，
    /// 以前列表里是两行一模一样的「一.md + L12」，点哪个全靠猜。
    let relPath: String
    let line: Int
    let excerpt: String
    let canonicalPath: String
    var id: String { "\(url.path)#\(line)#\(excerpt.hashValue)" }

    init(url: URL, file: String, relPath: String, line: Int, excerpt: String, canonicalPath: String? = nil) {
        self.url = url
        self.file = file
        self.relPath = relPath
        self.line = line
        self.excerpt = excerpt
        self.canonicalPath = canonicalPath ?? url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// 独立的光标行列状态对象：光标移动 / 打字只重绘状态栏里的行列标签，不触发整棵 ContentView / FileSidebarView 重绘。
final class CursorState: ObservableObject {
    @Published var info: String = ""
}

// MARK: - 文档模型（每窗口一个实例）

final class DocumentModel: ObservableObject, Identifiable {
    let instanceID = UUID()

    @Published var text: String = DocumentModel.initialText {
        didSet {
            textRevision += 1
            if !isProgrammaticChange {
                if !isDirty { isDirty = true }
                // 又改了一处，之前那次「不保存」的意向就作废了
                pendingDiscard = false
                if sessionBaseWords == nil {
                    // 会话基线优先取已缓存字数（O(1)），避免首键同步扫描十万字长稿
                    sessionBaseWords = cachedWordCount
                    sessionStartDate = Date()
                }
                if let d = sessionStartDate {
                    let mins = max(0, Int(Date().timeIntervalSince(d) / 60))
                    if mins != writingMinutes { writingMinutes = mins }
                }
            }
            schedulePreview()
            scheduleAutosave()
        }
    }
    /// 文本修订号（非 published）：编辑器据此判断是否需要同步字符串，避免 O(n) 比较
    private(set) var textRevision: Int = 0
    /// 后台渲染线程发布的字数/字符数缓存（状态栏直接读，不在 body 里全量扫描）
    @Published private(set) var cachedWordCount: Int = 0
    @Published private(set) var cachedCharCount: Int = 0
    @Published var fileURL: URL? {
        didSet {
            canonicalFilePath = fileURL?.resolvingSymlinksInPath().standardizedFileURL.path
        }
    }
    private(set) var canonicalFilePath: String?
    @Published var isDirty: Bool = false
    @Published var showPreview: Bool = true
    @Published var fontSize: CGFloat = 14
    @Published var previewZoom: Double = 1.0
    @Published var renderedHTML: String = ""
    let cursorState = CursorState()
    var cursorInfo: String {
        get { cursorState.info }
        set { if cursorState.info != newValue { cursorState.info = newValue } }
    }

    // v2：阅读模式 / 文件侧栏 / 滚动同步 / 只读状态
    @Published var readingMode: Bool = false
    @Published var sidebarVisible: Bool = true
    @Published var sidebarMode: Int = 0        // 0 文件 · 1 大纲
    // v3.0 工作区
    @Published var workspaceURL: URL?
    @Published var workspaceTree: [WorkspaceNode] = []
    @Published var workspaceSearchQuery: String = ""
    @Published var workspaceSearchResults: [WorkspaceSearchHit] = []
    @Published var workspaceSearching = false
    /// 当前这批结果是用哪个关键词搜出来的（见 runWorkspaceSearch 的说明）
    @Published private(set) var searchResultQuery: String = ""
    /// 结果是否被上限截断（侧栏要说明「仅显示其中一部分」）
    @Published private(set) var searchTruncated: Bool = false
    /// 有多少文本文件因为太大没参与检索（侧栏要说出来，否则「明明有却搜不到」）
    @Published private(set) var searchSkippedFiles: Int = 0
    @Published var syncScrollEnabled: Bool = Prefs.syncScrollDefault {
        didSet { Prefs.syncScrollDefault = syncScrollEnabled }
    }
    @Published var fileWritable: Bool = true

    // v2.1：大纲 / 打字机 / 拼写 / 恢复命名
    @Published var outline: [OutlineEntry] = []
    @Published var typewriterMode: Bool = false
    @Published var spellCheckEnabled: Bool = Prefs.spellCheckDefault {
        didSet { Prefs.spellCheckDefault = spellCheckEnabled }
    }
    @Published var restoredName: String?
    @Published var activeOutlineID: String?
    @Published var showLineNumbers: Bool = Prefs.lineNumbersDefault {
        didSet { Prefs.lineNumbersDefault = showLineNumbers }
    }
    @Published var focusMode: Bool = Prefs.focusDefault {
        didSet {
            if !suppressFocusPersist {
                Prefs.focusDefault = focusMode
            }
        }
    }
    private var suppressFocusPersist = false

    func setFocusMode(_ enabled: Bool, persist: Bool) {
        if !persist { suppressFocusPersist = true }
        focusMode = enabled
        suppressFocusPersist = false
    }
    @Published var sessionDeltaWords: Int = 0
    @Published var writingMinutes: Int = 0
    @Published var isSpeakingProofread: Bool = false
    private var sessionBaseWords: Int?
    private var sessionStartDate: Date?
    private var proofreadSynthesizer: AVSpeechSynthesizer?
    private var proofreadDelegate: ProofreadSpeechDelegate?

    weak var previewWebView: WKWebView?

    private var isProgrammaticChange = false
    private var renderWork: DispatchWorkItem?
    private var autosaveWork: DispatchWorkItem?
    private var imageDataURLCache: [String: String] = [:]

    var displayName: String {
        fileURL?.lastPathComponent ?? restoredName ?? "未命名.md"
    }
    var editorEditable: Bool { !readingMode && fileWritable }
    var directoryName: String {
        guard let dir = fileURL?.deletingLastPathComponent() else { return "文件夹" }
        let name = dir.lastPathComponent
        return name.isEmpty ? "文件夹" : name
    }

    private var cursorObserver: NSObjectProtocol?

    init() {
        // 初值必须先字面量初始化，再在这里读偏好——在属性默认值里读 Prefs 会踩 Swift 的初始化顺序
        fontSize = FontScale.clamp(Prefs.defaultFontSize)
        previewZoom = FontScale.zoom(for: fontSize)
        renderedHTML = MarkdownRenderer.render(text)
        outline = DocumentModel.outlineEntries(from: renderedHTML)
        cachedWordCount = MarkdownRenderer.wordCount(text)
        cachedCharCount = MarkdownRenderer.charCount(text)
        cursorObserver = NotificationCenter.default.addObserver(forName: .mwCursorMoved, object: self, queue: .main) { [weak self] note in
            self?.cursorInfo = note.userInfo?["info"] as? String ?? ""
        }
    }

    deinit {
        if let cursorObserver { NotificationCenter.default.removeObserver(cursorObserver) }
    }

    // MARK: 预览（防抖 + 本地图片内联 + 大纲提取）

    private let renderQueue = DispatchQueue(label: "mw.render", qos: .userInitiated)
    private var renderGeneration = 0
    private let cacheLock = NSLock()

    private func nextRenderGeneration() -> Int {
        cacheLock.lock()
        renderGeneration += 1
        let g = renderGeneration
        cacheLock.unlock()
        return g
    }

    private func currentRenderGeneration() -> Int {
        cacheLock.lock()
        let g = renderGeneration
        cacheLock.unlock()
        return g
    }

    func schedulePreview() {
        renderWork?.cancel()
        let generation = nextRenderGeneration()
        let snapshot = text
        let docDir = fileURL?.deletingLastPathComponent()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // 渲染基线随文档切换更新，避免旧目录参与相对路径解析
            if self.renderedHTML.isEmpty {
                self.cacheLock.lock()
                self.imageDataURLCache.removeAll()
                self.cacheLock.unlock()
            }
        }
        // 超长文档自适应加大防抖，降低后台渲染频率
        let debounce: TimeInterval = (snapshot as NSString).length > 200_000 ? 0.5 : 0.12
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard generation == self.currentRenderGeneration() else { return }
            self.renderQueue.async { [weak self] in
                guard let self, generation == self.currentRenderGeneration() else { return }
                // 渲染 / 大纲（先于图片 base64 内联提取，避免扫描数 MB 图片数据）/ 图片内联 / 字数全部在后台完成
                var html = MarkdownRenderer.render(snapshot)
                let newOutline = DocumentModel.outlineEntries(from: html)
                self.trimImageCacheIfNeeded()
                html = self.inlineLocalImages(html, docDir: docDir)
                let wc = MarkdownRenderer.wordCount(snapshot)
                let cc = MarkdownRenderer.charCount(snapshot)
                DispatchQueue.main.async { [weak self] in
                    guard let self, generation == self.currentRenderGeneration() else { return }
                    if html != self.renderedHTML { self.renderedHTML = html }
                    if newOutline != self.outline {
                        self.outline = newOutline
                        self.revalidateActiveOutline()
                    }
                    self.cachedWordCount = wc
                    self.cachedCharCount = cc
                    if let base = self.sessionBaseWords {
                        self.sessionDeltaWords = wc - base
                    }
                }
            }
        }
        renderWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    /// 图片 data URL 缓存上限（字节）。超过就整体清空重来，比逐条 LRU 简单且不会退化成慢路径
    private static let imageCacheBudget = 48 * 1024 * 1024

    /// 会被内联成 data URL 的图片扩展名。清单是白名单而非黑名单：
    /// `![x](notes.txt)` 这种路径存在但不是图片，读进来再 base64 只会白白撑大 HTML。
    static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic"]

    /// 落盘时用的扩展名（纯函数，可无头自检）。
    /// 白名单内的扩展名原样保留，其余一律退回 png —— 后缀必须和真实字节一致，
    /// 否则 EPUB 的 media-type 与内容不符，阅读器只给一个破图标。
    static func imageFileSuffix(for ext: String) -> String {
        let e = ext.lowercased()
        return imageExts.contains(e) ? e : "png"
    }

    /// 停掉排队中的预览渲染（换文档 / 关窗时调用）。
    /// 只 `cancel()` work 并不够：work 可能已经跳进后台队列、正把旧文档的 HTML 往回写；
    /// 窗口关掉之后那个闭包还会回来给一个没人看的模型赋值。generation 一加，
    /// 后台闭包在写回前就会判过期，白算的那份 HTML 直接扔掉。
    func cancelRender() {
        renderWork?.cancel()
        renderWork = nil
        _ = nextRenderGeneration()
    }

    private func trimImageCacheIfNeeded() {
        cacheLock.lock()
        let total = imageDataURLCache.reduce(0) { $0 + $1.value.utf8.count }
        if total > DocumentModel.imageCacheBudget { imageDataURLCache.removeAll(keepingCapacity: false) }
        cacheLock.unlock()
    }

    private static let inlineImgSrcRegex = try! NSRegularExpression(pattern: "<img\\b[^>]*?\\ssrc=\"([^\"]+)\"")
    private static let outlineHeadingRegex = try! NSRegularExpression(pattern: "<h([1-6])([^>]*)>([\\s\\S]*?)</h\\1>")
    private static let outlineSrcLineRegex = try! NSRegularExpression(pattern: "data-src-line=\"(\\d+)\"")
    private static let outlineTagStripRegex = try! NSRegularExpression(pattern: "<[^>]+>")

    /// 把本地图片转成 data URL（文档目录相对路径 / 绝对路径 / ~ 家目录），预览与导出都能离线显示
    private func inlineLocalImages(_ html: String, docDir: URL?) -> String {
        guard html.contains("<img") else { return html }
        let ns = html as NSString
        let matches = Self.inlineImgSrcRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        // 以前每张图都整串替换一次，n 张图就是 n 次全文拷贝（10 张图的大文档能卡住半秒）。
        // 现在按出现顺序拼一遍。
        var result = ""
        var cursor = 0
        for m in matches {
            // 取范围一律走 groupRange：正则将来改坏（组号对不上 / 组没参与匹配）时
            // 这里只会「跳过这张图」，而不是拿 NSNotFound 去切字符串把 App 崩掉。
            guard let srcRange = m.groupRange(1), srcRange.location >= cursor else { continue }
            let raw = ns.substring(with: srcRange)
            let lower = raw.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") || lower.hasPrefix("file:") { continue }
            // 还原 HTML 实体（如文件名含 & 被渲染器转成 &amp;）后再解码百分比编码
            let unescaped = raw
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&quot;", with: "\"")
            let decoded = unescaped.removingPercentEncoding ?? unescaped
            let abs: URL
            if decoded.hasPrefix("/") {
                abs = URL(fileURLWithPath: decoded)
            } else if decoded.hasPrefix("~/") {
                abs = URL(fileURLWithPath: NSString(string: decoded).expandingTildeInPath)
            } else {
                guard let docDir else { continue }
                abs = docDir.appendingPathComponent(decoded)
            }
            guard FileManager.default.fileExists(atPath: abs.path) else { continue }
            let dataURL: String
            cacheLock.lock()
            let cached = imageDataURLCache[abs.path]
            cacheLock.unlock()
            if let cached {
                dataURL = cached
            } else {
                // 只读常规图片扩展名：`![x](notes.txt)`、甚至 `![x](.)` 这类写法不该被
                // 整份读进内存再 base64 塞进 HTML（那个体积是原文件 1.33 倍）。
                guard Self.imageExts.contains(abs.pathExtension.lowercased()),
                      let data = try? Data(contentsOf: abs) else { continue }
                let mime = UTType(filenameExtension: abs.pathExtension.lowercased())?.preferredMIMEType
                    ?? "image/png"
                dataURL = "data:\(mime);base64,\(data.base64EncodedString())"
                cacheLock.lock()
                imageDataURLCache[abs.path] = dataURL
                cacheLock.unlock()
            }
            result += ns.substring(with: NSRange(location: cursor, length: srcRange.location - cursor))
            result += dataURL
            cursor = srcRange.location + srcRange.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    static func outlineEntries(from html: String) -> [OutlineEntry] {
        guard html.contains("<h") else { return [] }
        let ns = html as NSString
        let matches = outlineHeadingRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        var out: [OutlineEntry] = []
        out.reserveCapacity(matches.count)
        for m in matches {
            let level = Int(m.group(1, in: ns)) ?? 1
            let attrs = m.group(2, in: ns)
            let attrsNS = attrs as NSString
            guard let hit = outlineSrcLineRegex.firstMatch(in: attrs, options: [], range: NSRange(location: 0, length: attrsNS.length)) else { continue }
            let line = Int(hit.group(1, in: attrsNS)) ?? 1
            var text = m.group(3, in: ns)
            if text.utf8.contains(0x3C) {
                let tNS = text as NSString
                text = outlineTagStripRegex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: tNS.length), withTemplate: "")
            }
            if text.utf8.contains(0x26) {
                text = text.replacingOccurrences(of: "&lt;", with: "<")
                text = text.replacingOccurrences(of: "&gt;", with: ">")
                text = text.replacingOccurrences(of: "&quot;", with: "\"")
                text = text.replacingOccurrences(of: "&#39;", with: "'")
                text = text.replacingOccurrences(of: "&amp;", with: "&")
            }
            out.append(OutlineEntry(level: level, text: text, line: line))
        }
        return out
    }

    // MARK: 自动保存草稿

    /// 自动保存的排队令牌。`DispatchWorkItem.cancel()` 只保证「还没开始就不开始」这一条
    /// 并不总是成立（已经进队的那一个照样会被调用），所以真正可靠的是令牌：
    /// 每次重排 +1，闭包里认不出新令牌就直接退出。没有这一层，连打二十个字就是
    /// 二十次三秒后的写盘；而且按 ⌘S 清掉草稿之后，队里那份旧快照还会把草稿写回来。
    private var autosaveToken = 0
    private(set) var recoveryFile: URL?
    @Published var autosaveError: String?
    private var firstPendingEdit: DispatchTime?

    func scheduleAutosave() {
        guard !isProgrammaticChange, isDirty, Prefs.autosaveEnabled else { return }
        autosaveWork?.cancel()
        let start = firstPendingEdit ?? .now()
        firstPendingEdit = start
        autosaveToken += 1
        let token = autosaveToken
        let work = DispatchWorkItem { [weak self] in
            guard let self, token == self.autosaveToken else { return }
            self.firstPendingEdit = nil
            Autosave.shared.save(model: self)
        }
        autosaveWork = work
        // 停笔 3 秒写盘，持续输入时不让防抖无限推迟保存。
        DispatchQueue.main.asyncAfter(deadline: min(.now() + 3, start + 15), execute: work)
    }

    func clearAutosave() {
        autosaveWork?.cancel()
        autosaveWork = nil
        autosaveToken += 1          // 作废已排队的那次快照，别在清掉之后又写回来
        firstPendingEdit = nil
        Autosave.shared.clear(for: instanceID, recoveryFile: recoveryFile)
        recoveryFile = nil
        autosaveError = nil
    }

    /// 崩溃恢复：优先回挂原路径，内容以草稿为准并标记未保存
    func restore(from draft: RecoveryDraft, recoveryFile: URL) {
        self.recoveryFile = recoveryFile
        // 同 setContent：上一份文档的后台渲染可能还在队列里，generation 不推进，
        // 它的 HTML / 大纲会在草稿内容之后写回来（预览里是上一篇的稿子）。
        cancelRender()
        // 同 setContent：先定 fileURL，预览才能在正确目录里解析相对图片
        if let original = draft.safeOriginal {
            fileURL = original
            restoredName = nil
        } else {
            fileURL = nil
            if draft.originalPath == nil {
                restoredName = draft.name
            } else {
                let name = draft.name as NSString
                let ext = name.pathExtension.isEmpty ? "md" : name.pathExtension
                restoredName = name.deletingPathExtension + "（恢复副本）." + ext
            }
        }
        isProgrammaticChange = true
        text = draft.text
        isProgrammaticChange = false
        isDirty = true
        // 复用崩溃前的基线，不能把恢复期间发生的外部改动当作已确认。
        diskStamp = fileURL == nil ? nil : draft.baseline
        externalPromptedStamp = nil
        externalMissingReported = false
        externalCheckGeneration += 1
        // 草稿里只有字符串，没有编码信息。原路径还在时按原文件的编码存回去
        // （否则 Windows 上的 GB18030 老稿一恢复就变成 UTF-8）；原路径没了就 UTF-8。
        fileEncoding = nil
        if let url = fileURL, let data = try? Data(contentsOf: url) {
            fileEncoding = Self.decodeTextDetectingEncoding(data).encoding
        }
        // v4.3：恢复草稿不再在主线程整篇渲染。
        // 以前这里是 `renderedHTML = render(text)` + 提取大纲，写在 didSet 的异步管线之上：
        // 一份几百 KB 的草稿在启动的 0.9 秒提示框之后同步渲染，主线程直接卡住好几秒，
        // 用户看到的是「点了恢复，界面白了一下」。setContent 早就改走后台渲染了，这里漏了。
        renderedHTML = ""
        outline = []
        activeOutlineID = nil
        activeOutlineLine = 0
        // 注意：这里**不**按原文件权限改 fileWritable。恢复出来的是「还没存盘的工作」，
        // 原文件在只读卷上时若把编辑区锁成只读，用户连一个字的补救都做不到；
        // 保持可编辑，⌘S 失败会走既有的错误提示，⌘⇧S 仍可另存。
        // 后台渲染并发读写这个缓存，主线程清空同样要加锁（同 setContent）
        cacheLock.lock()
        imageDataURLCache.removeAll()
        cacheLock.unlock()
        let len = (draft.text as NSString).length
        if len < 200_000 {
            // 小文档：字数即时种子，别让状态栏在第一次渲染完成前显示「0 字」
            cachedWordCount = MarkdownRenderer.wordCount(draft.text)
            cachedCharCount = MarkdownRenderer.charCount(draft.text)
        } else {
            cachedWordCount = 0
            cachedCharCount = 0
        }
        refreshSidebar()
        WindowManager.shared.refreshTitle(for: self)
        // 草稿内容可能来自另一个工作区：侧栏如果还指着旧目录，恢复出来的文档
        // 旁边列的是不相干的文件。原路径存在时按它回落（与 setContent 同一条规则）。
        if let ws = workspaceURL, let f = fileURL, !Self.pathContains(ws, f) {
            workspaceURL = nil
            workspaceSearchQuery = ""
            clearSearchResults()
            refreshSidebar()
        }
    }

    // MARK: 预览桥

    func registerPreview(webView: WKWebView) {
        previewWebView = webView
    }

    /// 编辑区滚动 → 预览
    func editorDidScroll(toLine line: Int) {
        guard syncScrollEnabled, !readingMode, showPreview else { return }
        previewWebView?.evaluateJavaScript("window.__mw && __mw.scrollToLine(\(line));", completionHandler: nil)
    }

    /// 预览滚动 → 编辑区
    func previewDidScroll(toLine line: Int) {
        guard syncScrollEnabled, !readingMode else { return }
        NotificationCenter.default.post(name: .mwScrollEditorToLine, object: self, userInfo: ["line": line])
    }

    /// 大纲 / 其他跳转 → 编辑区（同步会带动预览）
    func navigate(toLine line: Int) {
        NotificationCenter.default.post(name: .mwScrollEditorToLine, object: self, userInfo: ["line": line])
    }

    /// 预览里点了相对链接（`[下一章](第二章.md)` 这类）。判断逻辑全在 `PreviewLink` 里，
    /// 这里只负责「打开」这一步；之所以要绕回原生侧，是因为壳页基址是 about:blank，
    /// 相对路径在 WebKit 那边根本没有意义。
    func openPreviewLink(_ href: String) {
        switch PreviewLink.resolve(href: href, docDir: fileURL?.deletingLastPathComponent()) {
        case .ignore:
            return
        case .openDocument(let url):
            guard !Self.sameFile(url, fileURL) else { return }
            // 与侧栏点文件同一条路：先确认未保存的改动，读失败时旧文档保持脏的
            guard confirmDiscard() else { return }
            load(url)
        case .openExternally(let url):
            NSWorkspace.shared.open(url)
        case .needsSavedDocument:
            presentError("链接指向的是相对路径",
                         "当前文档还没有保存，无法判断“\(href)”相对于哪个目录。先按 ⌘S 存一次即可正常跳转。")
        case .missing(let url):
            presentError("链接指向的文件不存在", url.path)
        }
    }

    // MARK: 视图调节

    func togglePreview() { showPreview.toggle() }

    func toggleSidebar() {
        sidebarVisible.toggle()
        if sidebarVisible { refreshSidebar() }
    }

    func toggleReadingMode() {
        readingMode.toggle()
        if readingMode { showPreview = true }
        // 编辑区现在只是收窄到 0 宽、保留实例（见 ContentView），它仍然是第一响应者：
        // 进阅读模式后敲键盘照样改文件，用户看着是「只读预览」却在悄悄改稿。
        // 退出时把焦点还回去，否则回到编辑区要先点一下才能继续写。
        if readingMode {
            DispatchQueue.main.async { _ = NSApp.keyWindow?.makeFirstResponder(nil) }
        } else {
            WindowManager.shared.focusActiveEditor()
        }
    }

    func toggleSyncScroll() { syncScrollEnabled.toggle() }

    /// 字号上下限与缩放换算（纯逻辑，可无头自检）。
    ///
    /// 这里以前有个自相矛盾的回路：`adjustFontSize` 每次按 ⌘= / ⌘- 都把当前字号写进
    /// `Prefs.defaultFontSize`，`resetFontSize`（⌘0）又原样读回来 —— 所谓「恢复默认字号」
    /// 恢复的是刚才那个字号，按了等于没按；顺带把设置里的「默认字号」也一起改掉了。
    /// 现在把两件事分开：⌘= / ⌘- 只调当前窗口，⌘0 回到偏好里配置的默认值。
    enum FontScale {
        static let standard: CGFloat = 14
        static let minSize: CGFloat = 10
        static let maxSize: CGFloat = 28

        static func clamp(_ size: CGFloat) -> CGFloat {
            min(maxSize, max(minSize, size))
        }

        /// 预览缩放跟着正文字号走：standard(14pt) 对应 1.0，范围 0.7–2.0
        static func zoom(for size: CGFloat) -> Double {
            max(0.7, min(2.0, Double(size) / Double(standard)))
        }
    }

    /// 只改当前窗口的字号：不写偏好，否则「恢复默认字号」无默认可恢复
    func adjustFontSize(_ delta: CGFloat) {
        fontSize = FontScale.clamp(fontSize + delta)
        previewZoom = FontScale.zoom(for: fontSize)
    }

    /// ⌘0：回到设置里配置的默认字号
    func resetFontSize() {
        fontSize = FontScale.clamp(Prefs.defaultFontSize)
        previewZoom = FontScale.zoom(for: fontSize)
    }

    // MARK: 文件侧栏

    func refreshSidebar() {
        // 同一目录的文件列表已经由工作区树承担（FileSidebarView 只读 workspaceTree），
        // 以前这里还会再扫一次目录、生成一份没人读的 sidebarFiles —— 每存一次盘扫两遍。
        // v3.0：树随文档目录联动刷新（后台执行）。
        // 以前没有 fileURL 时这里直接 return，于是 ⌘N 新建空白文档后，
        // 侧栏里挂着的还是上一篇文档所在文件夹的树 —— 点里面的文件会去加载
        // 一个「当前文档」根本不在的目录，看起来像是侧栏失灵。
        rescanWorkspace()
    }

    // MARK: 工作区（v3.0）

    private let workspaceQueue = DispatchQueue(label: "mw.workspace", qos: .userInitiated)
    /// 树扫描与全文检索各自独立代计数：互不丢弃对方的回传
    private var treeGeneration = 0
    private var searchGeneration = 0
    private var searchWork: DispatchWorkItem?
    @Published private(set) var treeSearching = false
    /// 树超过 2000 项、只显示了一部分（侧栏标题要据此说明，别让人以为文件不存在）
    @Published private(set) var treeTruncated = false
    /// 生效根目录在磁盘上已经不在（被改名 / 移走 / 外接盘没挂载）。
    /// 由 `rescanWorkspace` 在后台一并测出来，不在渲染时现查：
    /// 侧栏每次按键都会重绘，正文里每敲一个字 stat 一次网络卷，打字会一顿一顿的。
    @Published private(set) var workspaceMissing = false
    @Published private(set) var searchSearching = false
    var workspaceBusy: Bool { treeSearching || searchSearching }

    /// 生效根目录：显式工作区优先，否则当前文档目录
    var effectiveWorkspaceURL: URL? { workspaceURL ?? fileURL?.deletingLastPathComponent() }

    /// 目录是否真的在磁盘上（而不只是一个记下来的路径）。
    static func folderExists(_ url: URL?) -> Bool {
        guard let url else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 路径归属判断：按目录边界比，`/a/Book2/x.md` 不属于 `/a/Book`。
    /// 直接 hasPrefix 会把前缀相同的兄弟目录一起算进去。
    static func pathContains(_ dirPath: String, _ filePath: String) -> Bool {
        var dir = dirPath
        if !dir.hasSuffix("/") { dir += "/" }
        return filePath.hasPrefix(dir)
    }

    /// URL 版的包含判定：先把两侧的符号链接与 `/var` → `/private/var` 这类别名解掉再比。
    /// 工作区本身是软链（iCloud、网盘挂载点、自己建的链接目录都很常见）、
    /// 而文件是从真实路径打开的，按字面量比会把「明明在工作区里」判成「在外面」：
    /// 侧栏于是从整个工作区塌回单个文件所在目录，搜索词也一起被清掉。
    static func pathContains(_ dir: URL, _ file: URL) -> Bool {
        pathContains(dir.resolvingSymlinksInPath().standardizedFileURL.path,
                     file.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    func openWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择工作区文件夹（将递归收录 Markdown / 文本文件）"
        if panel.runModal() == .OK, let url = panel.url {
            setWorkspace(url)
        }
    }

    func setWorkspace(_ url: URL) {
        workspaceURL = url
        Prefs.workspacePath = url.path
        workspaceSearchQuery = ""
        clearSearchResults()
        rescanWorkspace()
    }

    /// 清除显式工作区，回落到当前文档目录
    func clearWorkspace() {
        workspaceURL = nil
        Prefs.workspacePath = nil
        workspaceSearchQuery = ""
        clearSearchResults()
        refreshSidebar()
    }

    /// 恢复上次工作区（仅当显式设置过）
    func restoreWorkspaceIfSet() {
        if workspaceURL == nil, let path = Prefs.workspacePath,
           !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            workspaceURL = url
            rescanWorkspace()
        }
    }

    func rescanWorkspace() {
        guard let root = effectiveWorkspaceURL else {
            // 生成号也要推进：否则上一个目录的后台扫描跑完时仍是「最新一代」，
            // 会把旧树写回到一个已经没有任何目录的窗口里（⌘N 新建后侧栏自己长出一棵树）。
            treeGeneration += 1
            workspaceTree = []
            treeTruncated = false
            workspaceMissing = false
            treeSearching = false
            return
        }
        treeGeneration += 1
        let gen = treeGeneration
        treeSearching = true
        workspaceQueue.async { [weak self] in
            let exists = Self.folderExists(root)
            let scan = exists ? Self.scanTree(root: root) : WorkspaceTreeScan(nodes: [], truncated: false)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.treeGeneration else { return }
                self.workspaceTree = scan.nodes
                self.treeTruncated = scan.truncated
                self.workspaceMissing = !exists
                self.treeSearching = false
            }
        }
    }

    static let workspaceSkipDirs: Set<String> = [
        "node_modules", ".git", ".build", "dist", "venv", ".venv", "__pycache__", ".obsidian"
    ]
    static let workspaceTextExts: Set<String> = ["md", "markdown", "mdown", "mkd", "txt"]
    private static let workspaceMaxNodes = 2000
    private static let workspaceMaxDepth = 8
    private static let workspaceMaxFileBytes = 2_000_000

    /// 目录树扫描结果。带上「有没有被上限截掉」：
    /// 以前超过 2000 项的目录会静默少掉一截，用户翻遍侧栏找不到某个文件，
    /// 又没有任何提示告诉他「这里本来就没显示全」。
    struct WorkspaceTreeScan {
        var nodes: [WorkspaceNode]
        var truncated: Bool
    }

    /// `maxNodes` 可传：自检要能用一个几十项的小目录验证截断标记，
    /// 不必真去造两千个文件。
    /// 默认值写成 `nil` 再在函数里取 `workspaceMaxNodes`，而不是直接写进默认参数：
    /// 默认参数在调用方上下文里求值，引用 `private` 常量会直接编不过。
    static func scanTree(root: URL, maxNodes: Int? = nil) -> WorkspaceTreeScan {
        var budget = maxNodes ?? workspaceMaxNodes
        // 已访问目录的真实路径：同 searchVault，符号链接成环时不该无限下钻。
        // 递归版更要紧 —— 这里没有队列长度兜底，环会让递归一直走到进程栈耗尽。
        var visited = Set<String>()
        visited.insert(root.resolvingSymlinksInPath().standardizedFileURL.path)
        var truncated = false
        let nodes = scanDir(root, depth: 0, budget: &budget, visited: &visited, truncated: &truncated)
            .sorted { $0.isDir && !$1.isDir || $0.isDir == $1.isDir && $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return WorkspaceTreeScan(nodes: nodes, truncated: truncated)
    }

    private static func scanDir(_ dir: URL, depth: Int, budget: inout Int,
                                visited: inout Set<String>, truncated: inout Bool) -> [WorkspaceNode] {
        guard depth <= workspaceMaxDepth else { return [] }
        guard budget > 0 else { truncated = true; return [] }
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var dirs: [(URL, String)] = []
        var files: [(URL, String)] = []
        for item in items {
            let name = item.lastPathComponent
            if workspaceSkipDirs.contains(name) { continue }
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                dirs.append((item, name))
            } else if workspaceTextExts.contains(item.pathExtension.lowercased()) {
                files.append((item, name))
            }
        }
        dirs.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        files.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }

        var nodes: [WorkspaceNode] = []
        nodes.reserveCapacity(dirs.count + files.count)
        for (item, name) in dirs {
            guard budget > 0 else { truncated = true; break }
            let real = item.resolvingSymlinksInPath().standardizedFileURL.path
            guard visited.insert(real).inserted else { continue }
            let kids = scanDir(item, depth: depth + 1, budget: &budget, visited: &visited, truncated: &truncated)
            if kids.isEmpty {
                if depth + 1 > workspaceMaxDepth {
                    if hasDirectText(item) { truncated = true }
                }
                continue
            }
            budget -= 1
            nodes.append(WorkspaceNode(url: item, name: name, isDir: true, children: kids, canonicalPath: real))
        }
        for (item, name) in files {
            guard budget > 0 else { truncated = true; break }
            budget -= 1
            nodes.append(WorkspaceNode(url: item, name: name, isDir: false, children: []))
        }
        return nodes
    }

    private static func hasDirectText(_ dir: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.contains { workspaceTextExts.contains($0.pathExtension.lowercased()) }
    }

    // 搜索（防抖 + 后台）
    func scheduleWorkspaceSearch() {
        let query = workspaceSearchQuery
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty, effectiveWorkspaceURL != nil else {
            // 把搜索框删空：列表要立刻干净，而且上一轮的后台检索不许再把结果贴回来
            clearSearchResults()
            return
        }
        searchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.runWorkspaceSearch()
        }
        searchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// 清空搜索结果并作废在途的那一次检索。
    /// 只把结果数组清空是不够的：上一轮的 searchVault 还在后台跑，跑完发现代计数没变，
    /// 照样把「旧关键词的命中」贴回空搜索框下面的列表里，用户已经删完关键字了却还看到结果。
    private func clearSearchResults() {
        searchWork?.cancel()
        searchGeneration += 1
        workspaceSearchResults = []
        searchResultQuery = ""
        searchTruncated = false
        searchSkippedFiles = 0
        searchSearching = false
    }

    private func runWorkspaceSearch() {
        guard let root = effectiveWorkspaceURL else { return }
        let query = workspaceSearchQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searchGeneration += 1
        let gen = searchGeneration
        searchSearching = true
        // 结果连同「用哪个关键词搜出来的」一起记下来。以前只存结果数组：
        // 用户把「第一章」改成「第二章」的瞬间，列表里还是上一轮的关键词命中，
        // 点进去跳到的是一个当前关键词根本不存在的位置 —— 看起来像搜索失灵。
        // 有 query 就能在渲染时认出「这份结果已经过期」，改为显示「正在搜索…」。
        searchResultQuery = query
        workspaceQueue.async { [weak self] in
            let exists = Self.folderExists(root)
            let result = exists ? Self.searchVault(root: root, query: query)
                                : VaultSearch(hits: [], truncated: false, skippedLargeFiles: 0)
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.searchGeneration else { return }
                self.workspaceMissing = !exists
                self.workspaceSearchResults = result.hits
                self.searchTruncated = result.truncated
                self.searchSkippedFiles = result.skippedLargeFiles
                self.searchSearching = false
            }
        }
    }

    /// 纯函数：对单文件文本按查询生成命中（行号从 1 起）——跳点检索，零整文拷贝与逐行切分，提速 30×–100×
    static func searchHits(in text: String, query: String, maxHits: Int = 8) -> [(line: Int, excerpt: String)] {
        guard !query.isEmpty, maxHits > 0 else { return [] }
        let ns = text as NSString
        let total = ns.length
        guard total > 0 else { return [] }

        var out: [(Int, String)] = []
        var searchFrom = 0
        var lastCountedPos = 0
        var currentLine = 1

        while searchFrom < total, out.count < maxHits {
            let hit = ns.range(of: query, options: [.caseInsensitive, .literal],
                               range: NSRange(location: searchFrom, length: total - searchFrom))
            guard hit.location != NSNotFound else { break }

            // 只统计上一次位置到当前命中之间经过了多少个 `\n`
            var scan = lastCountedPos
            while scan < hit.location {
                let nl = ns.range(of: "\n", options: [.literal],
                                  range: NSRange(location: scan, length: hit.location - scan))
                if nl.location == NSNotFound { break }
                currentLine += 1
                scan = nl.location + 1
            }
            lastCountedPos = hit.location

            // 取命中所在的整行（兼容 LF 与 CRLF）
            let lineRange = ns.lineRange(for: NSRange(location: hit.location, length: 0))
            var lineEnd = lineRange.location + lineRange.length
            while lineEnd > lineRange.location {
                let c = ns.character(at: lineEnd - 1)
                if c == 10 || c == 13 { lineEnd -= 1 } else { break }
            }
            let rawLine = ns.substring(with: NSRange(location: lineRange.location, length: lineEnd - lineRange.location))
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            out.append((currentLine, String(trimmed.prefix(120))))

            // 同一行只报一次命中：跳到下一行起点继续搜，并同步行号
            let nextStart = lineRange.location + lineRange.length
            if nextStart <= searchFrom { break }
            if nextStart <= total, lineRange.length > 0, ns.character(at: nextStart - 1) == 10 {
                currentLine += 1
            }
            lastCountedPos = nextStart
            searchFrom = nextStart
        }
        return out
    }

    struct VaultSearch {
        var hits: [WorkspaceSearchHit]
        /// 命中被 maxHits 截断了。侧栏标题要据此说「仅显示前 N 条」——
        /// 静默截断会让用户以为后面的章节里真的一次都没出现。
        var truncated: Bool
        /// 因为超过 2 MB 上限而被整份跳过、没参与检索的文本文件数
        var skippedLargeFiles: Int
    }

    /// 跨文档全文检索。
    ///
    /// 三个上限各管一件事：目录数（`maxDirs`）防符号链接成环时无限下钻、
    /// 文件数（`maxFiles`）防超大工作区拖死检索、命中数（`maxHits`）防结果列表撑爆侧栏。
    /// 以前只有后两个，且没有环检测：工作区里有一个指回上层的符号链接
    /// （备份目录、网盘挂载点常见），队列就会不断自我复制，
    /// `while cursor < queue.count` 永远追不上 queue.count —— 侧栏一直显示「正在搜索…」。
    static func searchVault(root: URL, query: String, maxHits: Int = 200,
                            maxFiles: Int = 1500, maxDirs: Int = 4000) -> VaultSearch {
        var files: [URL] = []
        var queue = [root]
        var cursor = 0
        // 记已访问目录的「真实路径」：符号链接解析之后是同一个目录就不该再进去一次。
        // 只看 URL.path 挡不住环（a/link -> a 的路径字面量每轮都在变长）。
        var visited = Set<String>()
        var truncatedDirs = false
        while cursor < queue.count, files.count < maxFiles {
            let dir = queue[cursor]
            cursor += 1
            guard visited.insert(dir.resolvingSymlinksInPath().standardizedFileURL.path).inserted else { continue }
            if visited.count > maxDirs { truncatedDirs = true; break }
            // 用游标走队首而不是 removeFirst()：后者每次都要把整个数组往前挪一格，
            // 扫描上千个目录时就是上百万次拷贝。
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? []
            for item in items {
                let name = item.lastPathComponent
                if workspaceSkipDirs.contains(name) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir { queue.append(item) }
                else if workspaceTextExts.contains(item.pathExtension.lowercased()) { files.append(item) }
            }
        }
        var hits: [WorkspaceSearchHit] = []
        // 被跳过的大文件要计数：它们里面有正文，却永远搜不到，
        // 不给个说法就成了「明明有这个词，搜索却说没有」。
        var skippedLarge = 0
        let q = query.lowercased()
        for f in files {
            guard hits.count < maxHits else { break }
            // 先看大小再读内容。以前是 `(try? Data(contentsOf: f))?.count <= 上限` ——
            // 那等于把 200 MB 的视频 / 数据文件整份读进内存之后才发现「太大了，跳过」，
            // 工作区里放几个大文件，检索就会吃掉几个 GB。
            let size = (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size > 0 else { continue }
            guard size <= workspaceMaxFileBytes else { skippedLarge += 1; continue }
            guard let data = try? Data(contentsOf: f) else { continue }
            // 与「打开文件」用同一套编码回退：UTF-8 解不出的 GB18030 中文稿，
            // 以前会被 String(decoding:) 弄成一串替换符，搜索永远搜不到。
            guard let text = decodeText(data) else { continue }
            let rel = relativePath(of: f, under: root)
            for (line, excerpt) in searchHits(in: text, query: q, maxHits: maxHits - hits.count) {
                hits.append(WorkspaceSearchHit(url: f, file: f.lastPathComponent,
                                               relPath: rel, line: line, excerpt: excerpt))
            }
        }
        // 命中数刚好等于上限时无法区分「正好这么多」和「还有更多」，
        // 但只要目录 / 文件被截断，或最后一个文件里仍有剩余命中，就按「可能还有」提示。
        let truncated = truncatedDirs || files.count >= maxFiles || hits.count >= maxHits
        return VaultSearch(hits: hits, truncated: truncated, skippedLargeFiles: skippedLarge)
    }

    /// `file` 相对 `root` 的路径；不在根目录下（或就是根本身）时退回文件名。
    /// 两侧都先解掉符号链接：工作区是软链时，树里的路径和根的字面量前缀对不上，
    /// 以前这种情况下所有结果都只剩「一.md」，目录信息全丢。
    static func relativePath(of file: URL, under root: URL) -> String {
        let dirPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard filePath != dirPath, pathContains(dirPath, filePath) else { return file.lastPathComponent }
        return String(filePath.dropFirst(dirPath.count + (dirPath.hasSuffix("/") ? 0 : 1)))
    }

    /// 打开搜索命中：载入文件并跳到对应行
    func openSearchHit(_ hit: WorkspaceSearchHit) {
        // 同 openSidebarFile：符号链接 / `..` 造成的路径字面量差异不该被当成「另一个文件」
        if Self.sameFile(hit.url, fileURL) {
            NotificationCenter.default.post(name: .mwScrollEditorToLine, object: self, userInfo: ["line": hit.line])
        } else {
            // 侧栏搜索结果直接 load 会跳过未保存确认：写着半篇稿子，点一下别的文件就没了。
            // 同目录的文件列表（openSidebarFile）一直是先确认的，这里必须一致。
            // 「不保存」由 load 在读取成功之后兑现，读失败时旧文档仍是脏的。
            guard confirmDiscard() else { return }
            load(hit.url)
            for delay in [0.3, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, Self.sameFile(self.fileURL, hit.url) else { return }
                    NotificationCenter.default.post(name: .mwScrollEditorToLine, object: self, userInfo: ["line": hit.line])
                }
            }
        }
    }

    func openSidebarFile(_ url: URL) {
        // 同一个文件可能以不同字面路径出现：侧栏扫的是工作区树里的路径，
        // 而当前文档可能是经符号链接 / `..` 打开的。直接比 path 会让「点自己」
        // 被当成「切换文档」，先弹一个「要保存更改吗」，用户点保存就白存一次，
        // 点不保存则把刚写的改动当成「已处理」—— 数据还在，但这一步完全不该发生。
        guard !Self.sameFile(url, fileURL) else { return }
        guard confirmDiscard() else { return }
        load(url)
    }

    /// 两个 URL 是否指向同一个文件（解析符号链接与 `.`/`..` 之后比较）。
    /// 任一方为 nil 时相等判为 false —— 「没有路径的空白文档」不该和任何文件相同。
    static func sameFile(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b else { return false }
        let pa = a.resolvingSymlinksInPath().standardizedFileURL.path
        let pb = b.resolvingSymlinksInPath().standardizedFileURL.path
        return pa == pb
    }

    // MARK: 文档操作

    /// 「清空当前文档」（⌘⇧N）：把这篇稿子从编辑器里拿走，回到一张白纸。
    ///
    /// 之前这个函数写好了却没有任何入口 —— 菜单里只有「新建窗口 / 新建标签页」，
    /// 想在同一扇窗口里开新稿，只能 ⌘N 再关掉旧窗口，或者全选删掉。
    /// （不接管 ⌘N：那是 macOS 上「新建窗口」的肌肉记忆，抢了反而别扭。）
    func newDocument() {
        guard confirmDiscard() else { return }
        commitDiscard()
        setContent("", url: nil)
        WindowManager.shared.focusActiveEditor(preferring: self)
    }

    func openDocument() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.message = "选择要打开的 Markdown 文件"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.plainText, .text]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        if let mkd = UTType(filenameExtension: "markdown") { types.append(mkd) }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url {
            load(url)
        }
    }

    /// 拖进窗口的文件 / 目录：目录只换工作区，不替换当前文档。
    /// 拖拽这条路径以前是 `confirmDiscard()` + `load()`，而 load 对目录只会 setWorkspace，
    /// 于是确认框把 isDirty 抹掉了、文档却还在编辑区 —— 丢稿。
    func openDropped(_ url: URL) {
        if Self.isDirectory(url) {
            setWorkspace(url)
            return
        }
        guard confirmDiscard() else { return }
        load(url)
    }

    /// 返回 false 表示这次没换成文档（读失败），旧文档原样保留、仍是脏的。
    @discardableResult
    func load(_ url: URL) -> Bool {
        if Self.isDirectory(url) {
            // 拖进来一个目录：当成工作区打开。
            // 这里**不能**兑现「不保存」：目录不会替换当前文档，用户点的是「打开工作区」，
            // 稿子还在编辑区里。以前确认框当场把 isDirty 抹掉，等于替用户丢弃了整篇稿子，
            // 之后关窗 / ⌘Q 都不再提示。
            setWorkspace(url)
            return true
        }
        do {
            let before = DiskStamp.read(url)
            let read = try readString(url)
            guard let before, before == DiskStamp.read(url) else {
                presentError("无法稳定读取文件", "文件已移动或在读取期间发生变化，请重试。")
                return false
            }
            // 「不保存」的意向到这里才兑现。以前调用方一律在 load 之前 commitDiscard，
            // 一旦读失败（编码不支持 / 没有权限 / 文件刚被删），旧文档已经被标成「已保存」，
            // 草稿也删了 —— 关窗和 ⌘Q 都不再提示，改了半天的内容就这么没了。
            commitDiscard()
            setContent(read.text, url: url, encoding: read.encoding)
            diskStamp = before
            RecentFiles.shared.push(url)
            return true
        } catch {
            presentError("无法打开文件", error.localizedDescription)
            return false
        }
    }

    /// 判断是不是目录（拖拽 / Finder 打开都可能传目录进来）
    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return exists && isDir.boolValue
    }

    // MARK: Finder「打开方式」/ 双击文档

    /// 访达 / 程序坞转过来的文件结果。
    /// 三种情形必须分开：`cancelled` 是用户自己说「先别开」，整批都该停；
    /// `failed` 是文件读不进来（编码不支持 / 权限 / 刚被删），该换一扇新窗口重试并让错误框说明原因。
    /// 以前只有一个 Bool，而且读失败也返回 true —— 调用方以为文件已经装好，双击文档毫无反应。
    enum OpenOutcome { case opened, cancelled, failed }

    func openFromFinder(_ url: URL) -> OpenOutcome {
        // 从访达拖进来的目录：只想换个工作区，不该弹「要保存更改吗」
        if Self.isDirectory(url) { setWorkspace(url); return .opened }
        guard confirmDiscard() else { return .cancelled }
        guard load(url) else { return .failed }
        WindowManager.shared.refreshTitle(for: self)
        return .opened
    }

    /// 统一的文本解码：UTF-8 →（BOM）UTF-16 → GB18030 → Latin-1。
    /// 打开、全文搜索、EPUB 导出必须走同一套：以前搜索和导出只认 UTF-8，
    /// Windows 上存的中文旧稿（GB18030）打开正常，但搜不到关键字、导出的电子书是乱码。
    static func decodeText(_ data: Data) -> String? {
        decodeTextDetectingEncoding(data).text
    }

    /// 同 decodeText，外加「用的是哪种编码」。
    /// 保存时要按原编码写回去（见 write(to:)），所以解码这一步必须把结论留下来，
    /// 不能等到保存时再重新猜一遍 —— 那时手上只剩字符串，猜不出来了。
    static func decodeTextDetectingEncoding(_ data: Data) -> (text: String?, encoding: FileEncoding) {
        if data.isEmpty { return ("", FileEncoding.utf8) }
        // UTF-8 BOM：String(data:encoding:.utf8) 会把它解成一个看不见的 U+FEFF，
        // 于是 Windows 记事本存的文件第一行 `# 标题` 变成 `\u{FEFF}# 标题`，被当成普通段落。
        // （BOM 只是「这里开始是 UTF-8」的提示，后面若不是合法 UTF-8 还得继续往下试，
        //   不能直接 return nil 把一份其实是 GB18030 的文件拒之门外。）
        if data.starts(with: FileEncoding.utf8BOM),
           let s = String(data: data.dropFirst(3), encoding: .utf8) {
            return (s, FileEncoding(.utf8, bom: FileEncoding.utf8BOM))
        }

        // UTF-16 只认 BOM。以前把 .utf16 塞进候选链里，它对任何偶数长度的字节都能
        // 「解码成功」，于是 UTF-8 解不开的 .docx / .zip / 图片全被解成一屏私用区乱码，
        // readString 里那句「不支持的文件编码」成了永远走不到的死代码。
        let head = [UInt8](data.prefix(2))
        if head.count == 2 {
            // 带 BOM 的 UTF-16 写回去时把 BOM 一并写回（见 FileEncoding.data）：
            // 排除 UTF-32LE BOM (FF FE 00 00) 以及解码后含内嵌 NUL 的二进制伪匹配。
            let isUTF32LE = data.count >= 4 && data[2] == 0 && data[3] == 0
            if head[0] == 0xFF, head[1] == 0xFE, !isUTF32LE,
               let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian),
               !s.unicodeScalars.contains(where: { $0.value == 0 }) {
                return (s, FileEncoding(.utf16LittleEndian, bom: [0xFF, 0xFE]))
            }
            if head[0] == 0xFE, head[1] == 0xFF,
               let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian),
               !s.unicodeScalars.contains(where: { $0.value == 0 }) {
                return (s, FileEncoding(.utf16BigEndian, bom: [0xFE, 0xFF]))
            }
        }

        // 先确认这份数据像文本，再谈用哪种编码解释它。
        // 关键：这道关必须排在 UTF-8 之前 —— UTF-8 本身接受 NUL 和一切控制字符，
        // 一个 .zip / .docx 前面几十个字节往往完全合法，以前能顺利「解码成功」，
        // 交给编辑器就是一屏二进制汤。GB18030 / Latin-1 更是几乎永不失败。
        // 少见的例外：没有 BOM 的 UTF-16 也满是 NUL，先单独认一下，别把老稿子当二进制拒了。
        guard looksLikeText(data) else {
            if let s = guessUTF16WithoutBOM(data) {
                // 没有 BOM 的 UTF-16：按 ASCII 字符的 NUL 落在哪一侧判断字节序，
                // 写回时不补 BOM（原来没有，保存也不该凭空多出来）
                let oddNUL = Self.nulOnOddPositions(data)
                return (s, FileEncoding(oddNUL ? .utf16LittleEndian : .utf16BigEndian))
            }
            return (nil, FileEncoding.utf8)
        }
        if let s = String(data: data, encoding: .utf8) { return (s, FileEncoding.utf8) }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) { return (s, FileEncoding(gb18030)) }
        // Latin-1 兜底：每个字节都有字符，不会失败，所以能不能用完全取决于上面那道关
        return (String(data: data, encoding: .isoLatin1), FileEncoding(.isoLatin1))
    }

    /// 无 BOM 的 UTF-16：NUL 是否更多落在奇数位（= 低字节在前 = 小端）。
    /// 抽出来是为了让 decodeTextDetectingEncoding 与 guessUTF16WithoutBOM 用同一套判据，
    /// 免得「能解码」和「用什么编码写回」两处各判一次、判出不同结果。
    static func nulOnOddPositions(_ data: Data) -> Bool {
        var evenNUL = 0, oddNUL = 0
        var count = 0
        // 注意计数要在**每个字节**上走，不能只在 NUL 上走：
        // `for byte in data where byte == 0` 写起来短，但那样 count 数的是「第几个 NUL」，
        // 奇偶全错，字节序会判反，无 BOM 的 UTF-16 保存之后就成乱码。
        for byte in data {
            if byte == 0 {
                if count % 2 == 0 { evenNUL += 1 } else { oddNUL += 1 }
            }
            count += 1
        }
        return oddNUL > evenNUL
    }

    /// 粗判一段字节是不是文本：出现 NUL 直接判否（压缩包 / 图片 / 可执行文件必有），
    /// 其余控制字符（除制表、换行、回车、换页）占比超过 2% 也判否。
    /// 纯 ASCII 的 .docx 头 `PK\u{3}\u{4}` 靠这条拦不住，但整包后面一定带 NUL。
    static func looksLikeText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            let count = raw.count
            // SIMD memchr 快速拦截含 NUL 的二进制文件
            if memchr(base, 0, count) != nil { return false }
            let ptr = raw.bindMemory(to: UInt8.self)
            var control = 0
            let maxControl = (count * 2) / 100
            for i in 0..<count {
                let byte = ptr[i]
                if byte < 0x20 && !(byte >= 0x09 && byte <= 0x0D) {
                    control += 1
                    if control > maxControl { return false }
                }
            }
            return true
        }
    }

    /// 没有 BOM 的 UTF-16（Windows 记事本偶尔会存成这样）：ASCII 字符每个都带一个 NUL 字节，
    /// 于是 `looksLikeText` 会把它当二进制拒掉。以前候选链里有 `.utf16` 能顺手收下它，
    /// 现在那条去掉了，这里单独认一下，免得原本能打开的老稿子变成「不支持的编码」。
    ///
    /// 判据是「NUL 只出现在同一侧」：UTF-16 里高字节（或低字节）要么是 0、要么是文本的一部分，
    /// 不会两侧都稀稀拉拉地冒 NUL —— 压缩包 / 图片恰恰是两侧都有。
    static func guessUTF16WithoutBOM(_ data: Data) -> String? {
        guard data.count >= 4, data.count % 2 == 0 else { return nil }
        var evenNUL = 0, oddNUL = 0
        var count = 0
        // 同 nulOnOddPositions：count 要在每个字节上走
        for byte in data {
            if byte == 0 {
                if count % 2 == 0 { evenNUL += 1 } else { oddNUL += 1 }
            }
            count += 1
        }
        let pairs = Double(data.count / 2)
        guard pairs > 0 else { return nil }
        let evenRate = Double(evenNUL) / pairs
        let oddRate = Double(oddNUL) / pairs
        let lopsided = min(evenRate, oddRate) <= 0.05 && max(evenRate, oddRate) >= 0.2
        guard lopsided else { return nil }
        // 低字节在前 → NUL 落在奇数位；高字节在前 → 落在偶数位
        let encoding: String.Encoding = oddRate > evenRate ? .utf16LittleEndian : .utf16BigEndian
        // 解出来再验一遍：真 UTF-16 解出的字符里不该还夹着 NUL 或成片的控制字符
        guard let s = String(data: data, encoding: encoding),
              !s.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        guard let back = s.data(using: .utf8), looksLikeText(back) else { return nil }
        return s
    }

    /// 读文件：一并把判定出的编码带回来，保存时按原编码写回（见 write(to:)）
    private func readString(_ url: URL) throws -> (text: String, encoding: FileEncoding) {
        let data = try Data(contentsOf: url)
        let result = Self.decodeTextDetectingEncoding(data)
        guard let s = result.text else {
            throw NSError(domain: "MarkWrite", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的文件编码"])
        }
        return (s, result.encoding)
    }

    @discardableResult
    func save() -> Bool {
        guard let url = fileURL else { return saveAs() }
        // 写之前最后问一次磁盘：切回窗口时的检测（checkExternalChange）是异步的、
        // 而且只在「窗口成为关键窗口 / App 被激活」时发生 —— 保存面板、⌘Q 的确认流程里
        // 都走不到。用户按 ⌘S 的这一刻才是唯一绝对正确的检查点：
        // 不查就写，等于把别人刚推下来的那一版整篇盖掉，连个提示都没有。
        guard confirmOverwriteIfChangedOnDisk(url) else { return false }
        return write(to: url)
    }

    /// 磁盘上那一版还是我们上次读 / 写时的样子吗？
    /// 返回 false 表示这次不该写（用户选了另存 / 载入 / 取消）。
    private func confirmOverwriteIfChangedOnDisk(_ url: URL) -> Bool {
        // 判断只认「被改过」：文件被删了照样要能存回去（⌘S 重建），
        // 新建文档没有基线，也不该拦。
        guard ExternalChange.overwriteRisk(recorded: diskStamp, current: DiskStamp.read(url)) else {
            return true
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(displayName)”在磁盘上已被其他程序修改"
        alert.informativeText = "覆盖保存会丢失磁盘上的新版。要保留两份，请取消后按 ⌘⇧S 另存。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "覆盖保存")
        alert.addButton(withTitle: "载入磁盘版本")
        let response = alert.runModal()
        // 同 confirmDiscard：模态框关掉后焦点落在窗口上，不还回去就得再点一下正文才写得了字
        WindowManager.shared.focusActiveEditor(preferring: self)
        switch response {
        case .alertSecondButtonReturn:
            return true
        case .alertThirdButtonReturn:
            // 载入会丢弃编辑器里的改动，得再确认一次 —— 这是「丢掉一整篇稿」的按钮，
            // 和「覆盖保存」不同，它不是默认项，也不该一次点击就生效。
            let sure = NSAlert()
            sure.alertStyle = .warning
            sure.messageText = "载入磁盘版本？"
            sure.informativeText = "编辑器里未保存的改动会全部丢弃，且不能撤销。"
            sure.addButton(withTitle: "取消")
            sure.addButton(withTitle: "丢弃并载入")
            let sureResponse = sure.runModal()
            WindowManager.shared.focusActiveEditor(preferring: self)
            guard sureResponse == .alertSecondButtonReturn else { return false }
            // load 内部自己会 commitDiscard（读成功才兑现），这里不必提前抹掉 isDirty
            _ = load(url)
            return false
        default:
            return false
        }
    }

    @discardableResult
    func saveAs() -> Bool {
        let panel = NSSavePanel()
        panel.message = "保存 Markdown 文件"
        panel.nameFieldStringValue = displayName
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(to: url)
    }

    private func write(to url: URL) -> Bool {
        do {
            // 原来接手的文件是什么编码，写回去还是什么编码。
            // 以前这里无条件 write(.utf8)：Windows 上用 GB18030 存的中文旧稿，
            // 墨写打开正常、改一个字一存，整个文件就变成 UTF-8 了 ——
            // 原编辑器再打开是一屏乱码，用户根本不知道是谁弄坏的。
            // 空白文档第一次保存仍写 UTF-8。
            // 沿用手上这份文档的编码（打开时判定出来的）；另存为到新路径也一样 ——
            // 那是同一篇稿子的副本，没道理只因为换了个文件名就改编码。
            // 空白文档 / 从草稿恢复且原文件已不在时 fileEncoding 为 nil，落到 UTF-8。
            var target = fileEncoding ?? FileEncoding.utf8
            // 原编码装不下新写的字（GB18030 装不了 emoji、Latin-1 装不了中文）：
            // 退回 UTF-8 存，并且**说出来**。静默改编码正是这次要修的那个毛病，
            // 只不过换了个方向 —— 用户得知道这个文件从这一版起变成 UTF-8 了。
            var encodingSwitched = false
            if !target.canRepresent(text) {
                target = FileEncoding.utf8
                encodingSwitched = true
            }
            let oldRoot = effectiveWorkspaceURL
            let oldDir = fileURL?.deletingLastPathComponent()
            try target.data(for: text).write(to: url, options: .atomic)
            fileEncoding = target
            if encodingSwitched {
                cursorInfo = "正文含当前编码无法表示的字符，已改用 UTF-8 保存"
            }
            fileURL = url
            isDirty = false
            pendingDiscard = false
            fileWritable = true
            restoredName = nil
            // 这一版是我们自己写下去的：磁盘戳跟着更新，否则下一次窗口获得焦点
            // 会把「自己刚存的盘」当成外部修改，弹一个莫名其妙的提示框。
            diskStamp = DiskStamp.read(url)
            externalPromptedStamp = nil
            externalMissingReported = false
            RecentFiles.shared.push(url)
            if !Self.sameFile(oldRoot, effectiveWorkspaceURL) {
                workspaceSearchQuery = ""
                clearSearchResults()
            }
            if !Self.sameFile(oldDir, url.deletingLastPathComponent()) {
                cacheLock.lock()
                imageDataURLCache.removeAll()
                cacheLock.unlock()
                schedulePreview()
            }
            refreshSidebar()
            clearAutosave()
            WindowManager.shared.refreshTitle(for: self)
            SuiteCoordinator.shared.recordSave(model: self)
            return true
        } catch {
            presentError("保存失败", error.localizedDescription)
            return false
        }
    }

    // MARK: 编码保持（读进来什么样，写出去还什么样）

    /// 打开时判定出的文件编码；nil 表示无从判断（空白文档 / 从草稿恢复），首次保存用 UTF-8
    private var fileEncoding: FileEncoding?

    // MARK: 外部修改检测

    /// 上次读 / 写这个文件时记下的磁盘戳；nil 表示无从比较（新建的空白文档）
    private(set) var diskStamp: DiskStamp?
    /// 每次都重新 stat 一次太啰嗦，也挡不住「读到一半文件又被改写」：用代计数作废过期的回传
    private var externalCheckGeneration = 0
    /// 正在弹「磁盘上的文件变了」的确认框时不再进第二个
    private var externalPromptInFlight = false
    /// 用户已经对「这一版磁盘内容」做过选择，不要每次窗口获得焦点都再问一遍
    private var externalPromptedStamp: DiskStamp?
    /// 已经就「文件不在了」提示过一次（同一篇稿子只提示一次）
    private var externalMissingReported = false

    /// 窗口重新成为关键窗口（从别的 App 切回来、从另一个窗口切回来）时比对一次磁盘。
    /// 以前墨写从不看磁盘：网盘推下来新版本、git 切了分支，编辑器里还是旧内容，
    /// 用户继续在上面改、⌘S 一存，对方那一版就被整篇覆写了，全程没有任何提示。
    func checkExternalChange() {
        guard let url = fileURL, let recorded = diskStamp else { return }
        externalCheckGeneration += 1
        let gen = externalCheckGeneration
        // stat 可能落在网络卷 / 同步盘上：放到后台读，主线程该干嘛干嘛。
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let current = DiskStamp.read(url)
            DispatchQueue.main.async {
                guard let self, gen == self.externalCheckGeneration else { return }
                // 后台这段时间里换了文档 / 存了盘：这一轮结果作废
                guard self.fileURL?.path == url.path, self.diskStamp == recorded else { return }
                self.handleExternal(ExternalChange.judge(recorded: recorded, current: current),
                                    url: url, current: current)
            }
        }
    }

    private func handleExternal(_ verdict: ExternalChange.Verdict, url: URL, current: DiskStamp?) {
        switch verdict {
        case .unchanged, .unknown:
            return

        case .missing:
            // 文件被删 / 被移走。没有未保存改动时不用拿弹窗糊用户一脸；
            // 有改动时提醒一次「⌘S 会重建这个文件」，否则用户按了保存
            // 却不知道文件其实已经不在原处了。
            guard isDirty, !externalMissingReported else { return }
            externalMissingReported = true
            presentError("原文件已不存在", "“\(displayName)”已经被删除或移动到别处。当前内容还在编辑器里，按 ⌘S 会在原路径重新创建，按 ⌘⇧S 可以另存到别处。")

        case .changed:
            if !isDirty {
                // 本地没有改动：磁盘上那一版就是唯一的新稿，直接换过来。
                // 若该磁盘版本不可读（例如被改权限或覆写为二进制），同一磁盘戳只报错一次，
                // 避免点完「好」后窗口重新成为 key 触发死循环弹窗。
                guard !externalPromptInFlight, externalPromptedStamp != current else { return }
                externalPromptInFlight = true
                let reloaded = load(url)
                externalPromptInFlight = false
                if reloaded {
                    cursorInfo = "已重新载入磁盘上的新版本"
                } else {
                    externalPromptedStamp = current
                }
                return
            }
            guard !externalPromptInFlight else { return }
            // 同一个磁盘版本只问一次：用户选过「保留我的内容」之后，
            // 每次切回窗口都再弹一遍就成了噪音；而选「稍后处理」应真正允许下次再问。
            guard externalPromptedStamp != current else { return }
            externalPromptInFlight = true
            defer {
                externalPromptInFlight = false
                WindowManager.shared.focusActiveEditor(preferring: self)
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "“\(displayName)”在磁盘上被其他程序修改了"
            alert.informativeText = "编辑器里还有未保存的改动。载入磁盘版本会丢弃这些改动；保留当前内容后，保存时会再次确认是否覆盖。"
            alert.addButton(withTitle: "保留我的内容")
            alert.addButton(withTitle: "载入磁盘版本")
            alert.addButton(withTitle: "稍后处理")
            let response = alert.runModal()
            switch response {
            case .alertFirstButtonReturn:
                // 仅去重弹窗，不能把“保留”视为同意覆盖。
                externalPromptedStamp = current
            case .alertSecondButtonReturn:
                let confirm = NSAlert()
                confirm.alertStyle = .warning
                confirm.messageText = "放弃当前未保存的改动并载入磁盘版本？"
                confirm.addButton(withTitle: "取消")
                confirm.addButton(withTitle: "放弃并载入")
                if confirm.runModal() == .alertSecondButtonReturn { _ = load(url) }
            default:
                break
            }
        }
    }

    /// 关窗时收掉登记表里的渲染器。
    ///
    /// 注意「还在跑的」不能拆：`OffscreenRenderer` 在投递之前由它自己的回调闭包
    /// 强引用着（`onRendered` 捕获了 renderer 自己），本来就是活到投递那一刻才释放；
    /// 这里若提前 tearDown，保存面板已经关掉、文件永远写不出来 ——
    /// 用户点了「导出 PDF」、随手关掉窗口，得到的是一次静默失败。
    /// 所以只回收「已经交付、只是还挂在登记表里」的那些。
    ///
    /// 已交付的为什么会留在表里？`defer { endExport(renderer) }` 里第一步就 tearDown，
    /// 第二步才摘表——中间若正好赶上关窗，`endExport` 会继续跑完，但模型已经不再被
    /// 任何界面持有，表本身要等模型释放才消失。这里补一刀，避免那段时间里
    /// 一个已经没用的 WKWebView 还挂在内存里。
    func cancelExports() {
        let finished = exportRendererBoxes.filter { !$0.value.isRunning }
        for (key, renderer) in finished {
            renderer.tearDown()
            exportRendererBoxes.removeValue(forKey: key)
        }
    }

    // MARK: 图片插入（粘贴 / 拖入）

    func insertPastedImage(_ data: Data) {
        guard editorEditable else { return }
        guard fileURL != nil else {
            presentError("先保存文档", "粘贴图片需要先把当前文档保存到磁盘（⌘S），图片会存放在文档旁的 images/ 目录。")
            return
        }
        do {
            // 剪贴板这条路在 EditorView 里已经统一转成 PNG 字节，扩展名就固定 .png
            let target = try saveImageData(data, ext: "png")
            let rel = relativePath(to: target)
            insertSnippet("![图片](\(rel))")
        } catch {
            presentError("图片保存失败", error.localizedDescription)
        }
    }

    func insertImageFile(at url: URL) {
        guard editorEditable else { return }
        guard fileURL != nil else {
            presentError("先保存文档", "插入图片需要先把当前文档保存到磁盘（⌘S），图片会存放在文档旁的 images/ 目录。")
            return
        }
        let ext = url.pathExtension.lowercased()
        guard Self.imageExts.contains(ext) else {
            presentError("不是图片", "\(url.lastPathComponent) 不是可插入的图片格式。")
            return
        }
        do {
            let data = try Data(contentsOf: url)
            // 扩展名必须跟着原文件走：以前一律写成 image-*.png，
            // 拖进一张 .jpg / .heic 时磁盘上是「jpg 字节 + .png 后缀」，
            // 预览靠 WebKit 猜内容还能显示，EPUB 里声明的 image/png 与真实数据不符，
            // 阅读器就只给一个破图标。
            let target = try saveImageData(data, ext: ext)
            let rel = relativePath(to: target)
            insertSnippet("![图片](\(rel))")
        } catch {
            presentError("图片插入失败", error.localizedDescription)
        }
    }

    private func saveImageData(_ data: Data, ext: String) throws -> URL {
        guard let docURL = fileURL else {
            throw NSError(domain: "MarkWrite", code: 2, userInfo: [NSLocalizedDescriptionKey: "文档尚未保存"])
        }
        let dir = docURL.deletingLastPathComponent().appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stem = "image-\(formatter.string(from: Date()))"
        let suffix = Self.imageFileSuffix(for: ext)
        // 同一毫秒内也可能撞名（批量拖图）：自增序号兜底，绝不覆盖已有图片
        var target = dir.appendingPathComponent(stem + "." + suffix)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(stem)-\(n).\(suffix)")
            n += 1
        }
        try data.write(to: target, options: .withoutOverwriting)
        return target
    }

    private func relativePath(to target: URL) -> String {
        guard let docDir = fileURL?.deletingLastPathComponent().path else { return target.lastPathComponent }
        let full = target.path
        if full.hasPrefix(docDir + "/") {
            return String(full.dropFirst(docDir.count + 1))
        }
        return target.lastPathComponent
    }

    func insertSnippet(_ text: String) {
        NotificationCenter.default.post(name: .mwInsertText, object: self, userInfo: ["text": text])
    }

    /// 导出 Word（.docx）：经渲染 HTML → NSAttributedString → 原生文档写出
    func exportWord() {
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? (displayName as NSString).deletingPathExtension
        let panel = NSSavePanel()
        panel.message = "导出为 Word 文档（.docx）"
        panel.nameFieldStringValue = baseName + ".docx"
        if let t = UTType(filenameExtension: "docx") { panel.allowedContentTypes = [t] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 以前直接拿渲染器的原始 HTML 转 Word：公式是 TeX 原文、Mermaid 是一段代码。
        // 现在统一走导出管线，拿 KaTeX / Mermaid 处理过的 DOM 再转。
        let rawBody = inlineLocalImages(MarkdownRenderer.render(text), docDir: fileURL?.deletingLastPathComponent())
        beginExportRender(body: rawBody) { [weak self] renderer, body in
            // 同 exportHTML：先写文件，再决定谁来收尾。
            // 以前 `defer { self?.endExport(renderer) }` 在窗口已经关掉时不摘表，
            // 渲染器连同它的 WKWebView 一直挂到模型释放为止。
            defer { if self == nil { renderer.tearDown() } }
            let html = HTMLTemplate.exportDocument(title: baseName, body: body)
            do {
                try Self.writeWord(html: html, to: url)
            } catch {
                self?.presentError("导出 Word 失败", "当前系统未能直接生成 .docx（\(error.localizedDescription)）。可先导出 HTML，用 Pages / Word 打开后另存。")
            }
            self?.endExport(renderer)
        }
    }

    static func writeWord(html: String, to url: URL) throws {
        // Word 不认识 macOS 的私有系统字体名，导入前在模板头改用可移植的字体。
        var compatible = html
        if let head = html.range(of: "</head>") {
            let style = String(html[..<head.lowerBound]).replacingOccurrences(
                of: "font-family: -apple-system, BlinkMacSystemFont, \"SF Pro Text\", ",
                with: "font-family: \"Helvetica Neue\", ")
            compatible = style + html[head.lowerBound...]
        }
        let attr = try NSAttributedString(
            data: Data(compatible.utf8),
            options: [.documentType: NSAttributedString.DocumentType.html],
            documentAttributes: nil
        )
        // AppKit 写入器接收 NSOfficeOpenXML，传入扩展名对应的 UTI 会报 66062。
        let data = try attr.data(from: NSRange(location: 0, length: attr.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        try data.write(to: url, options: .atomic)
    }

    /// 交互式截屏（⌘⌥V）：系统截图 → 自动入库 → 插入相对引用
    func insertScreenshot() {
        guard editorEditable else { return }
        guard let targetFile = fileURL else {
            presentError("先保存文档", "截图插入需要先把当前文档保存到磁盘（⌘S），截图会存放在文档旁的 images/ 目录。")
            return
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mw-shot-\(UUID().uuidString).png")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-i", tmp.path]
        proc.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                defer { try? FileManager.default.removeItem(at: tmp) }
                guard proc.terminationStatus == 0, FileManager.default.fileExists(atPath: tmp.path), let self else { return }
                guard Self.sameFile(self.fileURL, targetFile), self.editorEditable else { return }
                self.insertImageFile(at: tmp)
            }
        }
        do { try proc.run() } catch {
            presentError("截图失败", error.localizedDescription)
        }
    }

    /// 某一行落在哪个标题下（纯逻辑，可无头自检）。
    /// 滚动到第一个标题之前时返回 nil：旧的高亮要清掉，否则把光标移到文首时
    /// 侧栏里挂着的还是最后编辑时那个小节，看起来像是跳转失灵。
    static func outlineID(atLine line: Int, in entries: [OutlineEntry]) -> String? {
        var active: OutlineEntry?
        for e in entries where e.line <= line { active = e }
        return active?.id
    }

    /// 编辑区滚动 / 跳转时追踪当前所在标题（大纲高亮用）
    func updateActiveOutline(line: Int) {
        activeOutlineLine = line
        let newID = DocumentModel.outlineID(atLine: line, in: outline)
        if newID != activeOutlineID { activeOutlineID = newID }
    }

    /// 最近一次滚动所在的行。大纲是后台重算出来的（每敲一个字换一批条目），
    /// 条目身份又随行号 / 文字变化，所以大纲一换就得按这个行号重新认定一次高亮，
    /// 否则在标题上方插入几行之后，侧栏的高亮会停在旧条目上直至下一次滚动。
    private var activeOutlineLine: Int = 0

    /// 大纲整批换掉之后按上次的行号重新认定（只在已经滚动过时才有意义）
    private func revalidateActiveOutline() {
        guard activeOutlineLine > 0 || activeOutlineID != nil else { return }
        // 只在内容真的变了时才写 @Published：新大纲每敲一个字都会重算一次，
        // 无条件赋值会让整个侧栏（含文件树）每一帧都重排。
        let newID = DocumentModel.outlineID(atLine: activeOutlineLine, in: outline)
        if newID != activeOutlineID { activeOutlineID = newID }
    }

    /// 跳转之后键盘焦点要回到编辑区（大纲项、搜索结果、预览点击都走这里）。
    /// 只有「这个模型所在的窗口」才该被夺焦点：在 B 窗口的侧栏里跳转时
    /// 不能把 A 窗口的编辑器设成第一响应者。
    func focusEditorIfFrontmost() {
        guard let window = WindowManager.shared.controller(for: self)?.window else { return }
        guard window.isKeyWindow || window.isMainWindow else { return }
        WindowManager.shared.focusActiveEditor()
    }

    /// 渲染结果复制到剪贴板：富文本 HTML + Markdown 源码双通道
    func copyHTMLToClipboard() {
        // 两个通道必须来自同一份快照：HTML 是在渲染完成后才生成的（可能几十秒），
        // 这期间切了文档或继续改了字，以前会把 A 的富文本和 B 的 Markdown 一起放进剪贴板，
        // 对方软件取哪一个通道就粘出哪一篇，两边对不上。
        let snapshot = text
        let sourceDir = fileURL?.deletingLastPathComponent()
        let rawBody = inlineLocalImages(MarkdownRenderer.render(snapshot), docDir: sourceDir)
        let title = (displayName as NSString).deletingPathExtension
        beginExportRender(body: rawBody) { [weak self] renderer, body in
            // 剪贴板内容与模型无关：窗口关掉了，用户按 ⌥⌘C 想要的东西还是得进剪贴板
            defer { if self == nil { renderer.tearDown() } }
            let html = HTMLTemplate.exportDocument(title: title, body: body)
            let pb = NSPasteboard.general
            pb.clearContents()
            if let data = html.data(using: .utf8) {
                pb.setData(data, forType: .html)
            }
            pb.setString(snapshot, forType: .string)
            self?.cursorInfo = "已复制渲染后的 HTML"
            self?.endExport(renderer)
        }
    }

    /// 一键复制为微信公众号 / 知乎可直接粘贴的富文本排版（全内联样式，无需外部排版网站）
    func copyWeChatHTMLToClipboard(options: HTMLTemplate.WeChatStyleOptions = .init()) {
        let snapshot = text
        let sourceDir = fileURL?.deletingLastPathComponent()
        let rawBody = inlineLocalImages(MarkdownRenderer.render(snapshot), docDir: sourceDir)
        beginExportRender(body: rawBody) { [weak self] renderer, body in
            defer { if self == nil { renderer.tearDown() } }
            let wechatHTML = HTMLTemplate.wechatInlineHTML(from: body, options: options)
            let pb = NSPasteboard.general
            pb.clearContents()
            if let data = wechatHTML.data(using: .utf8) {
                pb.setData(data, forType: .html)
            }
            pb.setString(snapshot, forType: .string)
            let indentTag = options.indentFirstLine ? " · 首行缩进" : ""
            self?.cursorInfo = "已复制「\(options.glaze.title)\(indentTag)」公众号排版"
            self?.endExport(renderer)
        }
    }

    /// 导出 1080px 素瓷长图文卡片（PNG），适合直接发小红书、朋友圈与即刻
    func exportShareCardPNG() {
        let title = (displayName as NSString).deletingPathExtension
        guard let data = HTMLTemplate.renderShareCardPNG(title: title, markdown: text, author: Prefs.authorSignature) else {
            presentError("生成长图文卡片失败", "请确认当前文档包含可渲染内容。")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(title)-长图文.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            cursorInfo = "已导出长图文卡片：\(url.lastPathComponent)"
        } catch {
            presentError("保存长图文失败", error.localizedDescription)
        }
    }

    /// 导出小红书 3:4（1080×1440）自动分页组图 PNG 到指定文件夹（支持四色矿物釉主题与可选封面页）
    func exportXiaohongshuCarousel(theme: EpubExporter.EpubCoverTheme = .porcelain, includeCoverSlide: Bool = true) {
        let title = (displayName as NSString).deletingPathExtension
        let pages = HTMLTemplate.renderXiaohongshuCarouselPNGs(
            title: title,
            markdown: text,
            theme: theme,
            includeCoverSlide: includeCoverSlide,
            author: Prefs.authorSignature
        )
        guard !pages.isEmpty else {
            presentError("生成组图失败", "请确认当前文档包含可渲染内容。")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出 \(pages.count) 张「\(theme.title)」3:4 组图到此文件夹"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var written: [URL] = []
        do {
            for (idx, png) in pages.enumerated() {
                let filename = String(format: "%@-%02d.png", title, idx + 1)
                let dest = folder.appendingPathComponent(filename)
                try png.write(to: dest, options: .atomic)
                written.append(dest)
            }
            cursorInfo = "已导出 \(written.count) 张 3:4 组图至 \(folder.lastPathComponent)"
            if let first = written.first {
                NSWorkspace.shared.activateFileViewerSelecting([first])
            }
        } catch {
            presentError("保存组图失败", error.localizedDescription)
        }
    }

    /// 导出 3:4 书页金句签 PNG（优先使用当前选中文字，否则弹窗让用户确认摘录）
    func exportQuoteBookmarkPNG(theme: EpubExporter.EpubCoverTheme = .porcelain) {
        let title = (displayName as NSString).deletingPathExtension
        let cleaned = HTMLTemplate.plainReadingText(from: text, stripTitle: title)
        let defaultQuote = cleaned
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.count >= 8 }) ?? String(cleaned.prefix(120))

        let alert = NSAlert()
        alert.messageText = "制作书页金句签（3:4）"
        alert.informativeText = "修改或粘贴你想定格的一段话，落款自动沿用偏好设置中的作者署名。"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 110))
        scroll.hasVerticalScroller = true
        let tv = NSTextView(frame: scroll.bounds)
        tv.string = defaultQuote
        tv.font = .systemFont(ofSize: 13)
        scroll.documentView = tv
        alert.accessoryView = scroll
        alert.addButton(withTitle: "导出 PNG")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let quote = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let png = HTMLTemplate.renderQuoteBookmarkPNG(
            quote: quote,
            sourceTitle: title,
            author: Prefs.authorSignature,
            theme: theme
        ) else {
            presentError("生成金句签失败", "请输入至少一句正文内容。")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(title)-金句签.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try png.write(to: url, options: .atomic)
            cursorInfo = "已导出书页金句签：\(url.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            presentError("保存金句签失败", error.localizedDescription)
        }
    }

    /// 导出完稿里程碑「精装藏书票 Ex Libris」PNG
    func exportExLibrisMilestonePNG(theme: EpubExporter.EpubCoverTheme = .porcelain) {
        let title = effectiveWorkspaceURL?.lastPathComponent ?? (displayName as NSString).deletingPathExtension
        let chapters = max(1, workspaceTree.filter { !$0.isDir }.count)
        let cleaned = HTMLTemplate.plainReadingText(from: text, stripTitle: (displayName as NSString).deletingPathExtension)
        let quote = cleaned
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.count >= 10 && $0.count <= 90 }) ?? ""
        let focusEngraving = Self.loadActivityFocusEngraving()
        guard let png = HTMLTemplate.renderExLibrisMilestonePNG(
            bookTitle: title,
            totalWords: max(cachedWordCount, MarkdownRenderer.wordCount(text)),
            chapterCount: chapters,
            quote: quote,
            author: Prefs.authorSignature,
            theme: theme,
            focusEngraving: focusEngraving
        ) else {
            presentError("生成藏书票失败", "请稍后再试。")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(title)-完稿藏书票.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try png.write(to: url, options: .atomic)
            cursorInfo = "已导出完稿藏书票：\(url.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            presentError("保存藏书票失败", error.localizedDescription)
        }
    }

    /// 只读读取素时账本（ActivityLogger）脱敏专注快照，为完稿藏书票添上一行真实专注刻痕（不联网、绝不读备注）。
    static func loadActivityFocusEngraving(from url: URL? = nil) -> String {
        struct ActivitySnap: Decodable {
            let focusBlockCount: Int?
            let focusSeconds: Int?
        }
        let target: URL
        if let url {
            target = url
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            target = base.appendingPathComponent("ActivityLogger/widget-snapshot.json")
        }
        guard let data = try? Data(contentsOf: target),
              let snap = try? JSONDecoder().decode(ActivitySnap.self, from: data),
              let secs = snap.focusSeconds, secs >= 600 else {
            return ""
        }
        let hours = Double(secs) / 3600.0
        let hoursStr = hours >= 1 ? String(format: "%.1f 小时", hours) : "\(secs / 60) 分钟"
        let blocks = snap.focusBlockCount ?? 0
        return blocks > 0 ? "素时账本印记 · 近 7 天专注 \(hoursStr)（\(blocks) 段心流）" : "素时账本印记 · 近 7 天专注 \(hoursStr)"
    }

    /// 离线「听稿校对」：使用 macOS 原生语音朗读正文，听出拗口长句与重复用词，零网络不上传
    func toggleProofreadSpeech() {
        if isSpeakingProofread {
            proofreadSynthesizer?.stopSpeaking(at: .immediate)
            isSpeakingProofread = false
            cursorInfo = "已停止听稿朗读"
            return
        }
        let title = (displayName as NSString).deletingPathExtension
        let spoken = HTMLTemplate.plainReadingText(from: text, stripTitle: title)
        guard !spoken.isEmpty else {
            cursorInfo = "当前文稿暂无可朗读内容"
            return
        }
        let synth = proofreadSynthesizer ?? AVSpeechSynthesizer()
        let delegate = ProofreadSpeechDelegate { [weak self] in
            DispatchQueue.main.async {
                self?.isSpeakingProofread = false
                if self?.cursorInfo == "正在离线听稿校对…" {
                    self?.cursorInfo = "听稿朗读完成"
                }
            }
        }
        synth.delegate = delegate
        proofreadSynthesizer = synth
        proofreadDelegate = delegate

        let utterance = AVSpeechUtterance(string: spoken)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        isSpeakingProofread = true
        cursorInfo = "正在离线听稿校对…"
        synth.speak(utterance)
    }

    /// 中文成稿体检：中英文混排空格、引号统一、异常标点、段首重复、对照人物卡校对，并支持「一键自动修复」
    func runManuscriptHealthCheck() {
        let wsKey = effectiveWorkspaceURL?.path ?? fileURL?.deletingLastPathComponent().path ?? "__default__"
        let characterNames = CreatorCardStore.shared.load(workspaceKey: wsKey)
            .filter { $0.kind == "人物" }
            .map(\.title)
        let issues = ManuscriptHealthChecker.analyze(text: text, characterNames: characterNames)
        let title = (displayName as NSString).deletingPathExtension
        let report = ManuscriptHealthChecker.formatReport(
            title: title,
            wordCount: MarkdownRenderer.wordCount(text),
            issues: issues
        )
        let alert = NSAlert()
        alert.messageText = issues.isEmpty ? "成稿体检通过" : "成稿体检：发现 \(issues.count) 项建议"
        alert.informativeText = report
        if !issues.isEmpty {
            alert.addButton(withTitle: "一键自动修复")
            alert.addButton(withTitle: "复制体检报告")
            alert.addButton(withTitle: "好")
            let resp = alert.runModal()
            if resp == .alertFirstButtonReturn {
                let fixed = ManuscriptHealthChecker.autoFix(text: text)
                if fixed != text {
                    // 修复前先自动存一份时光机快照，100% 可回退
                    let key = fileURL?.path ?? "untitled-\(displayName)"
                    _ = try? ChapterSnapshotStore.shared.save(text: text, key: key, title: displayName, label: "成稿自动修复前")
                    text = fixed
                    isDirty = true
                    cursorInfo = "已完成成稿一键排版修复（已自动留存时光机快照）"
                } else {
                    cursorInfo = "未发现可自动替换项，人名或段首建议请手动审阅"
                }
            } else if resp == .alertSecondButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                cursorInfo = "已复制成稿体检报告"
            }
        } else {
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    /// 章节时光机：为当前文档留存一份本地快照（不依赖 Git）
    func saveChapterSnapshot(label: String = "手动快照") {
        let key = fileURL?.path ?? "untitled-\(displayName)"
        do {
            let entry = try ChapterSnapshotStore.shared.save(text: text, key: key, title: displayName, label: label)
            cursorInfo = "已留存快照（\(entry.shortTime)）"
        } catch {
            presentError("保存快照失败", error.localizedDescription)
        }
    }

    /// 章节时光机：列出当前文档的本地历史快照并一键恢复（恢复前自动先留一份安全快照）
    func promptRestoreChapterSnapshot() {
        let key = fileURL?.path ?? "untitled-\(displayName)"
        let list = ChapterSnapshotStore.shared.list(key: key)
        guard !list.isEmpty else {
            presentError("暂无历史快照", "在重大修改前点「文件 → 章节时光机 → 留存当前快照」，即可随时回到之前的版本。")
            return
        }
        let alert = NSAlert()
        alert.messageText = "恢复「\(displayName)」的历史快照"
        alert.informativeText = "选择一份快照恢复到编辑区。恢复前会自动把当前正文另存为一份安全快照，方便反悔。"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26), pullsDown: false)
        for item in list {
            popup.addItem(withTitle: "\(item.shortTime) · \(item.label)（\(item.wordCount) 字）")
        }
        alert.accessoryView = popup
        alert.addButton(withTitle: "恢复选中快照")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let idx = popup.indexOfSelectedItem
        guard idx >= 0 && idx < list.count,
              let content = ChapterSnapshotStore.shared.loadContent(list[idx]) else {
            presentError("读取快照失败", "该快照文件可能已被移除。")
            return
        }
        _ = try? ChapterSnapshotStore.shared.save(text: text, key: key, title: displayName, label: "恢复前自动备份")
        text = content
        isDirty = true
        cursorInfo = "已恢复至快照（\(list[idx].shortTime)）"
    }

    func revealInFinder() {
        guard let url = fileURL else {
            presentError("先保存文档", "保存后才能在访达中定位。")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: 导出

    /// v4.0：整书导出 EPUB（工作区 → 一本书）
    func unsavedChapters(in root: URL) -> [DocumentModel] {
        var dirty: [DocumentModel] = []
        WindowManager.shared.forEachModel { model in
            guard model.isDirty else { return }
            if let file = model.fileURL {
                if Self.pathContains(root, file) { dirty.append(model) }
            } else if model === self || Self.sameFile(model.workspaceURL, root) {
                dirty.append(model)
            }
        }
        return dirty
    }

    private var exportingBook = false

    func exportEpub() {
        guard !exportingBook else { return }
        guard let root = effectiveWorkspaceURL, Self.folderExists(root) else {
            presentError("无法导出 EPUB", "请先打开一个文件或设置工作区（⌘⇧O）。")
            return
        }
        let pending = unsavedChapters(in: root)
        if !pending.isEmpty {
            let prompt = NSAlert()
            prompt.messageText = "有 \(pending.count) 份文稿尚未保存"
            prompt.informativeText = "导出会读取磁盘内容。请将要收录的文稿保存到工作区内。\n\n" +
                pending.prefix(8).map { $0.fileURL?.path ?? $0.displayName }.joined(separator: "\n")
            prompt.addButton(withTitle: "保存并检查清单")
            prompt.addButton(withTitle: "取消")
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            for model in pending {
                guard model.save() else { return }
                guard let file = model.fileURL, Self.pathContains(root, file) else {
                    presentError("文稿已保存在工作区外", "请确认工作区范围后重新导出。")
                    return
                }
            }
        }
        exportingBook = true
        cursorInfo = "正在检查章节…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scan = Result { try EpubExporter.collectSources(root: root) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.exportingBook = false
                if self.cursorInfo == "正在检查章节…" { self.cursorInfo = "" }
                guard WindowManager.shared.controller(for: self) != nil else { return }
                do {
                    let sources = try scan.get()
                    guard !sources.isEmpty else { throw EpubExporter.ExportError("工作区中没有 Markdown 或文本文件。") }
                    self.confirmBook(root: root, sources: sources)
                } catch { self.presentError("检查工作区失败", error.localizedDescription) }
            }
        }
    }

    private func confirmBook(root: URL, sources: [EpubExporter.Source]) {
        let title = root.lastPathComponent
        let list = EpubSelection(sources)
        guard list.confirm(title: title) else { return }
        let chapters = list.selection
        let panel = NSSavePanel()
        panel.message = "将 \(chapters.count) 章导出为 EPUB"
        panel.nameFieldStringValue = title + ".epub"
        panel.allowedContentTypes = [UTType(filenameExtension: "epub") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Self.sameFile(effectiveWorkspaceURL, root), unsavedChapters(in: root).isEmpty else {
            presentError("工作区或文稿已更改", "请确认已保存最新内容，再重新导出。")
            return
        }
        let coverTheme = list.coverTheme
        let author = list.author
        exportingBook = true
        cursorInfo = "正在导出 EPUB…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = EpubExporter.export(
                root: root,
                output: url,
                bookTitle: title,
                selection: chapters,
                coverTheme: coverTheme,
                author: author
            )
            DispatchQueue.main.async { [weak self] in
                self?.exportingBook = false
                if self?.cursorInfo == "正在导出 EPUB…" { self?.cursorInfo = "" }
                let alert = NSAlert()
                switch result {
                case .success(let report):
                    alert.messageText = report.warnings.isEmpty ? "EPUB 导出完成" : "EPUB 已导出，部分图片未打包"
                    alert.informativeText = "共收录 \(report.chapterCount) 章。\n\(url.path)"
                    if !report.warnings.isEmpty {
                        alert.alertStyle = .warning
                        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 130))
                        scroll.hasVerticalScroller = true
                        let text = NSTextView(frame: scroll.bounds)
                        text.string = report.warnings.joined(separator: "\n")
                        text.isEditable = false
                        scroll.documentView = text
                        alert.accessoryView = scroll
                    }
                    alert.addButton(withTitle: "在访达中显示")
                    alert.addButton(withTitle: "好")
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                case .failure(let error):
                    alert.alertStyle = .warning
                    alert.messageText = "导出 EPUB 失败"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
                WindowManager.shared.focusActiveEditor(preferring: self)
            }
        }
    }

    func exportHTML() {
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? (displayName as NSString).deletingPathExtension
        let panel = NSSavePanel()
        panel.message = "导出为独立 HTML 文件"
        panel.nameFieldStringValue = baseName + ".html"
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 渲染是异步的（最长要等几十秒），正文快照必须在这里取走：
        // 导出期间换了文档、或者继续改稿，写出去的就该是点导出那一刻的内容。
        let snapshot = text
        let rawBody = inlineLocalImages(MarkdownRenderer.render(snapshot), docDir: fileURL?.deletingLastPathComponent())
        beginExportRender(body: rawBody) { [weak self] renderer, content in
            // 先把文件写出去，再管「谁来收尾」：窗口在渲染那几十秒里被关掉时
            // self 已经没了，以前这里直接 return —— 保存面板早关了，用户以为
            // 文件在目标位置，实际磁盘上什么都没有，连个错误都没有。
            // 正文和输出路径都在闭包里，这条路径根本不需要模型。
            defer { if self == nil { renderer.tearDown() } }
            let html = HTMLTemplate.exportDocument(title: baseName, body: content)
            do {
                try html.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self?.presentError("导出失败", error.localizedDescription)
            }
            self?.endExport(renderer)
        }
    }

    /// 导出用的离屏渲染器：按次持有，导出结束只拆自己那一个。
    /// 以前只有一个插槽，而且 beginExportRender 上来先 endExport()：
    /// 导出 HTML 还没渲染完就点导出 PDF，第一个渲染器被拆掉、它的回调永远不会来 ——
    /// 保存面板已经关掉了，文件没写出来，也没有任何报错。现在允许并发，各拆各的。
    private var exportRendererBoxes: [ObjectIdentifier: OffscreenRenderer] = [:]

    /// 起一个离屏 WebView 跑渲染管线（KaTeX / Mermaid / 浅色主题）。
    /// 不再借用预览视图：预览被关掉、处于阅读模式、或跟随深色时，以前的导出会失败或出黑底 PDF。
    /// 失败时回调里拿到的是原始正文（至少不丢内容）。
    private func beginExportRender(body: String, completion: @escaping (OffscreenRenderer, String) -> Void) {
        let renderer = OffscreenRenderer()
        let key = ObjectIdentifier(renderer)
        exportRendererBoxes[key] = renderer
        renderer.start(body: body) { [weak self] ok in
            // 只改状态栏会被下一次光标移动立刻覆盖，用户根本看不到；给了提示才说明「格式可能不全」。
            // 模型已经没了（窗口在渲染那几十秒里被关掉）时没人可提示，但**导出照样要完成**：
            // 各条 completion 都把正文 / 目标路径握在自己手里，不需要模型。
            // 以前这里 `guard let self else { tearDown; return }` —— 保存面板早关了，
            // 文件却没写出来，用户以为导出成功，磁盘上什么都没有。
            if !ok {
                self?.presentError("渲染未完成", "导出时公式 / 图表渲染超时，已改用原始内容导出（公式会显示为 TeX 原文）。")
            }
            completion(renderer, ok ? (renderer.bodyHTML ?? body) : body)
        }
    }

    /// 拆掉这一次导出用的渲染器并把它从登记表里摘掉。
    /// 只在导出回调结束时调用（各导出路径都写着 `defer { endExport(renderer) }`）。
    private func endExport(_ renderer: OffscreenRenderer) {
        renderer.tearDown()
        exportRendererBoxes.removeValue(forKey: ObjectIdentifier(renderer))
    }

    func exportPDF() {
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? (displayName as NSString).deletingPathExtension
        let panel = NSSavePanel()
        panel.message = "导出为 PDF 文件"
        panel.nameFieldStringValue = baseName + ".pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 独立的浅色离屏视图按 A4 分页，与预览的滚动位置无关。
        let rawBody = inlineLocalImages(MarkdownRenderer.render(text), docDir: fileURL?.deletingLastPathComponent())
        beginExportRender(body: rawBody) { [weak self] renderer, _ in
            renderer.makePDF { [weak self] data in
                // 窗口在渲染那几十秒里被关掉了（model 已经没人持有）：PDF 照样写出去。
                // 以前 `guard let self else { return }` 直接放弃 —— 保存面板早已关掉，
                // 用户以为文件在目标位置，实际什么也没写出来，连个错误都没有。
                guard let self else {
                    defer { renderer.tearDown() }
                    if let data { try? data.write(to: url, options: .atomic) }
                    return
                }
                defer { self.endExport(renderer) }
                guard let data else {
                    self.presentError("导出失败", "PDF 生成超时，请稍后再试。")
                    return
                }
                do {
                    try data.write(to: url, options: .atomic)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    self.presentError("导出失败", error.localizedDescription)
                }
            }
        }
    }

    /// 打印（⌘P）：走系统打印面板。
    ///
    /// 以前整个应用没有任何打印入口 —— 对一个 Markdown 编辑器来说这是硬缺口，
    /// 用户只能先「导出 PDF」再去预览里打印，多一步还容易导错版本。
    /// 打印和导出 PDF 走同一套离屏渲染（强制浅色、KaTeX / Mermaid 已处理），
    /// 但排版交给系统的 `WKPrintingView`：按纸张宽度重排，而不是把 794pt 宽的长纸硬塞进 A4。
    func printDocument() {
        let snapshot = text
        guard !snapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            presentError("没有可打印的内容", "当前文档是空白的。")
            return
        }
        let rawBody = inlineLocalImages(MarkdownRenderer.render(snapshot), docDir: fileURL?.deletingLastPathComponent())
        beginExportRender(body: rawBody) { [weak self] renderer, _ in
            guard let self else { renderer.tearDown(); return }
            // 作业结束（或用户在面板里取消）之后才拆渲染器：拆早了后面几页会是空白
            renderer.printPage { [weak self] printed in
                // 窗口在打印面板开着时被关掉：模型可能已经没了，渲染器仍然要收掉
                guard let self else { renderer.tearDown(); return }
                self.endExport(renderer)
                // 打印面板是模态的：关掉之后键盘焦点落在文档窗口上而不是编辑器里，
                // 不回焦就要先点一下正文才写得下去（导出/报错那几处也是这么处理的）
                WindowManager.shared.focusActiveEditor()
                // 面板上按「取消」时 op.run() 返回 false；给一句反馈，
                // 否则点了取消什么都没发生，用户会怀疑是不是卡住了
                if !printed { self.cursorInfo = "已取消打印" }
            }
        }
    }

    // MARK: 内部

    private func setContent(_ content: String, url: URL?, encoding: FileEncoding? = nil) {
        let oldRoot = effectiveWorkspaceURL
        // 文档真的被换掉了，这时候才兑现「不保存」
        pendingDiscard = false
        // 上一份文档的后台渲染可能还在队列里：它的 generation 早于这次换文，
        // 不清掉的话它的 HTML 可能在下面清空之后才写回来（预览里是上一篇的内容）。
        cancelRender()
        // fileURL 必须先于 text 赋值：text 的 didSet 会 schedulePreview()，
        // 而预览把相对图片路径按 fileURL 所在目录解析。反过来的话，刚打开的文档
        // 这一轮渲染用的是上一篇的目录，文中的 ![](images/x.png) 全部空白，
        // 要等到用户敲第一个字、再次触发渲染才恢复正常。
        fileURL = url
        isProgrammaticChange = true
        text = content
        isProgrammaticChange = false
        isDirty = false
        // 刚读完盘：这一版就是这个文件在磁盘上的样子，记下来供外部修改检测比对
        diskStamp = url.flatMap { DiskStamp.read($0) }
        externalPromptedStamp = nil
        externalMissingReported = false
        externalCheckGeneration += 1
        // 保存时按这个编码写回去；空白文档（url == nil）为 nil，第一次保存用 UTF-8
        fileEncoding = url == nil ? nil : (encoding ?? FileEncoding.utf8)
        restoredName = nil
        sessionBaseWords = nil
        sessionStartDate = nil
        sessionDeltaWords = 0
        writingMinutes = 0
        if let url {
            fileWritable = FileManager.default.isWritableFile(atPath: url.path)
        } else {
            fileWritable = true
        }
        // v4.1：装载不再在主线程渲染（大文档卡死根因）——清空旧状态，交给后台管线
        renderedHTML = ""
        outline = []
        // 大纲高亮的追踪状态属于上一份文档：不清掉的话，新文档的大纲到位时
        // 会按上一篇的行号去认领一个小节，侧栏一打开就亮在无关的标题上。
        activeOutlineID = nil
        activeOutlineLine = 0
        // 后台渲染线程会并发读写这个缓存，主线程清空同样要加锁
        cacheLock.lock()
        imageDataURLCache.removeAll()
        cacheLock.unlock()
        let len = (content as NSString).length
        if len < 200_000 {
            // 小文档：字数即时种子，避免状态栏短暂显示 0 字
            cachedWordCount = MarkdownRenderer.wordCount(content)
            cachedCharCount = MarkdownRenderer.charCount(content)
        } else {
            cachedWordCount = 0
            cachedCharCount = 0
        }
        // v4.1：显式工作区不包含新载入的文件时，回落到文档目录（侧栏始终与当前文件相关）。
        // 比较要带路径分隔符，否则 /x/Book 会把 /x/Book2/… 当成自己人，侧栏对着干目录。
        // 另外这里只清本窗口的工作区，不动全局偏好：别的窗口可能正用着那个工作区，
        // 在这个窗口随手打开一个外部文件不该把它们的记忆抹掉。
        if let ws = workspaceURL, let f = fileURL, !Self.pathContains(ws, f) {
            workspaceURL = nil
        }
        // 无论是显式工作区还是隐式目录，只要实际工作区根变了就清空上一轮搜索结果
        if !Self.sameFile(oldRoot, effectiveWorkspaceURL) {
            workspaceSearchQuery = ""
            clearSearchResults()
        }
        refreshSidebar()
        clearAutosave()
        WindowManager.shared.refreshTitle(for: self)
    }

    /// 「不保存」已经点过，但调用方还没真正换掉文档。
    /// 有了它，确认框就不必当场把 isDirty 抹掉：⌘O 点了「不保存」之后，
    /// 用户完全可能在打开面板里按取消 —— 以前这时文档已经被标成「干净」，
    /// 关窗、⌘Q 都不再提示，草稿也被删了，改了半天的稿子就这么没了。
    /// 现在只有调用方真正要丢弃文档时才 commitDiscard()。
    private var pendingDiscard = false

    /// 有未保存修改时弹窗询问；返回是否可以继续（保存成功/放弃/本来就不脏）
    func confirmDiscard() -> Bool {
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "要保存对“\(displayName)”的更改吗？"
        alert.informativeText = "如果不保存，所做的更改将丢失。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "不保存")
        alert.addButton(withTitle: "取消")
        let response = alert.runModal()
        // 模态框关掉后键盘焦点常常落在窗口上，用户接着打字会打不进去。
        // 明确指定「这一篇」：⇧⌘P 面板 / 设置面板成为关键窗口时，按候选顺序
        // 拿到的不一定是这个文档所在的窗口。
        WindowManager.shared.focusActiveEditor(preferring: self)
        switch response {
        case .alertFirstButtonReturn:
            let ok = save()
            if ok {
                pendingDiscard = false
                clearAutosave()
            }
            return ok
        case .alertSecondButtonReturn:
            // 只记账，不动状态：调用方若中途取消（打开面板按取消、载入失败），
            // 文档要原样保持「未保存」，确认框还会再出现。
            pendingDiscard = true
            return true
        default:
            return false
        }
    }

    /// 调用方确认要丢弃文档：这时候才真的清掉脏标记与恢复草稿
    func commitDiscard() {
        guard pendingDiscard else { return }
        pendingDiscard = false
        isDirty = false
        clearAutosave()
    }

    func presentError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
        // 模态框关掉后把焦点还给编辑器，否则键盘落在无处可去的窗口上，得再点一次才写得了字
        WindowManager.shared.focusActiveEditor(preferring: self)
    }

    static func jsonLiteral(_ s: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [s], options: []),
           var str = String(data: data, encoding: .utf8) {
            str.removeFirst()
            str.removeLast()
            return str
        }
        return "\"\""
    }

    // MARK: 首次运行的示例文档

    /// 新窗口的初始正文：只有第一次启动给欢迎页，之后都是空白。
    /// 以前每个新窗口都塞整篇欢迎文档，「新建」等于没新建，想从白纸开始还得先全选删掉。
    static var initialText: String {
        initialTextFor(shown: Prefs.welcomeShown,
                       // 老用户：已经有最近文件或工作区，说明这个版本之前就在用。
                       // 只看 welcomeShown 的话，升级后第一次启动会再弹一遍欢迎页 —— 像是丢了设置。
                       hadPriorUse: !Prefs.recentPaths.isEmpty || Prefs.workspacePath != nil,
                       // 先落标记：就算渲染欢迎页时崩了，下次启动也不该再来一遍。
                       // 已经是 true 就不重复写盘 —— 每个新窗口都会走到这里。
                       // 截图 / 冒烟自检（--screenshot / --apptest）也算一次启动，
                       // 但它们只是验证用的，不该把用户真正的「第一次」吃掉。
                       mark: { if !Prefs.welcomeShown && !isAutomationRun { Prefs.welcomeShown = $0 } })
    }

    /// 自动截图 / 冒烟自检：会创建窗口与文档模型，但不代表用户真的在用
    static var isAutomationRun: Bool {
        let args = CommandLine.arguments
        return args.contains("--screenshot") || args.contains("--apptest")
    }

    /// 「要不要给欢迎页」的全部逻辑，纯函数 + 一个落标记的闭包：
    /// 自检可以完整跑一遍，包括「读完标记就写回」这一步，又不碰真实 UserDefaults。
    static func initialTextFor(shown: Bool,
                               hadPriorUse: Bool,
                               mark: (Bool) -> Void) -> String {
        mark(true)
        return (shown || hadPriorUse) ? "" : welcomeText
    }

    /// 自检用的薄包装：不去碰真实的 UserDefaults
    /// （在 --selftest 里写这个键，会让用户第一次真正启动时看不到欢迎页）。
    static func initialTextWhen(welcomeAlreadyShown: Bool, hasPriorUse: Bool = false) -> String {
        initialTextFor(shown: welcomeAlreadyShown, hadPriorUse: hasPriorUse, mark: { _ in })
    }

    static let welcomeText = """
    # 欢迎使用 MarkWrite

    MarkWrite 是一款为 macOS 打造的原生 Markdown 编辑器：**左侧写作，右侧实时预览**，一切都在本地完成。

    ## 快速上手

    - ⌘N 新建窗口 · ⌘O 打开 · ⌘S 保存 · ⌘⇧S 另存为 · ⌘P 打印
    - ⇧⌘P 快速打开 · ⌘⇧B 文件列表 / 大纲 · ⌘⇧R 阅读模式 · ⌘, 偏好设置
    - ⌘B 加粗 · ⌘I 斜体 · ⌘K 链接 · ⌘E 行内代码 · ⌘0 恢复默认字号
    - 编辑区与预览区滚动自动同步；「显示」菜单可切换主题、打字机模式与拼写检查
    - 复制一张图片后直接 ⌘V，会自动存到文档旁并插入引用

    ## v2 语法一览

    数学公式：行内 $E = mc^2$，整行：

    $$\\int_0^1 x^2 \\, dx = \\frac{1}{3}$$

    图表（Mermaid）：

    ```mermaid
    graph LR
      A[写作 Markdown] --> B{实时预览}
      B --> C[导出 HTML / PDF]
    ```

    引用式链接：先给 [官网] 起个引用名，定义放文末即可。脚注也一样[^1]。

    [^1]: 角标指向文末说明，自动编号。

    ## 基础语法

    | 功能 | 说明 |
    | --- | --- |
    | 标题 / 加粗 / 斜体 | 常见行内样式 |
    | 表格 / 引用 / 分割线 | 块级元素 |
    | 任务列表 / 代码块 | 见下方示例 |

    - [x] 实时预览与滚动同步
    - [x] 多窗口 · 文件列表 · 大纲 · 最近文件
    - [x] 自动保存草稿 · 主题切换 · 粘贴图片
    - [ ] 写点属于你自己的东西

    > 写作，是把思考固化下来的过程。
    """

    /// 60 秒新手示例文稿：帮助大众用户打开即用轻排版、资料卡、公众号排版与小红书切图。
    func loadStarterSampleDocument() {
        let sample = """
        # 用墨写开始你的第一章

        欢迎使用 **墨写 MarkWrite**。你不需要背任何排版语法，用上方轻排版工具栏点几下就能写出干净的中文长文。

        ## 你可以立刻试试这四件事

        1. **一键复制公众号 / 知乎排版**：点工具栏右侧的「复制公众号排版」，直接去公众号后台粘贴即可。
        2. **小红书 3:4 自动分页组图**：点「小红书切图」，系统按段落自然分页，绝不拦腰截断文字。
        3. **章节时光机**：大幅修改前点一下「时光机 → 留存当前快照」，随时一键回到上一稿，无需学习 Git。
        4. **人物 / 设定资料卡**：把左侧栏切到「资料」，随手记下主角小传、世界观设定或灵感碎片，不污染书稿文件夹。

        > 所有文稿都是你电脑里的普通本地文件，放进「iCloud 云盘 / SuSuite / Books」即可在多台 Mac 间自然同步。
        """
        guard confirmDiscard() else { return }
        commitDiscard()
        setContent(sample, url: nil)
        cursorInfo = "已加载新手示例文稿"
        WindowManager.shared.focusActiveEditor(preferring: self)
    }
}

private final class ProofreadSpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    private let onFinish: () -> Void
    init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { onFinish() }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { onFinish() }
}
