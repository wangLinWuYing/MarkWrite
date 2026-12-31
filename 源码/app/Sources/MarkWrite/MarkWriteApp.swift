import SwiftUI
import AppKit

// MARK: - 菜单动作（经通知总线转发给编辑器）

enum FormatAction: String {
    case bold, italic, strike, code, link
    case h1, h2, h3, ul, ol, quote

    static let notification = Notification.Name("mw.formatAction")

    static func post(_ action: FormatAction) {
        NotificationCenter.default.post(name: FormatAction.notification, object: nil, userInfo: ["action": action.rawValue])
    }
}

// MARK: - App 入口

struct MarkWriteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var mainModel = DocumentModel()

    var body: some Scene {
        Window("MarkWrite", id: "main") {
            ContentView(model: mainModel)
                .onAppear { WindowManager.shared.registerMainModel(mainModel) }
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "markwrite" {
                        _ = SuiteCoordinator.shared.handleURL(url)
                    } else if url.isFileURL {
                        appDelegate.application(NSApp, open: [url])
                    }
                }
        }
        .handlesExternalEvents(matching: Set(["markwrite", "open", "append", "focus", "card"]))
        .defaultSize(width: 1180, height: 760)
        .commands {
            MarkWriteCommands()
        }
        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        installURLEventHandler()
        DispatchQueue.global(qos: .utility).async { _ = MwAssets.shared }
        applyLaunchArguments(retriesLeft: 60)
        ThemeCenter.shared.apply()
        ThemeCenter.shared.startObservingSuiteAppearance()
        SuiteCoordinator.shared.startObserving()
        ScreenshotMode.maybeSchedule()
        AppSelfCheck.maybeRun()
        if !DocumentModel.isAutomationRun { promptRecoveryIfAny() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        installURLEventHandler()
        if CommandLine.arguments.contains("--apptest") {
            print("MW: applicationWillFinishLaunching")
        }
    }

    private func installURLEventHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: raw) else { return }
        if url.scheme?.lowercased() == "markwrite" {
            _ = SuiteCoordinator.shared.handleURL(url)
        } else if url.isFileURL {
            application(NSApp, open: [url])
        }
    }

    /// 从别的 App 切回来：比对一次当前文档在磁盘上有没有被改过。
    /// windowDidBecomeKey 覆盖不了所有情况（关键窗口可能是一块面板），这里兜底。
    func applicationDidBecomeActive(_ notification: Notification) {
        WindowManager.shared.activeModel?.checkExternalChange()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// 访达「打开方式」/ 双击 .md / markwrite:// 协议联动
    func application(_ application: NSApplication, open urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            if url.scheme?.lowercased() == "markwrite" {
                _ = SuiteCoordinator.shared.handleURL(url)
            } else if url.isFileURL {
                files.append(url)
            }
        }
        guard !files.isEmpty else { return }
        openFilesFromFinder(files, retriesLeft: 40)
    }

    private func openFilesFromFinder(_ urls: [URL], retriesLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard let model = WindowManager.shared.activeModel else {
                if retriesLeft > 0 { self.openFilesFromFinder(urls, retriesLeft: retriesLeft - 1) }
                return
            }
            // 当前窗口还是空白（没文件、没改过）就装载第一个；其余各开新窗口
            var currentStillFree = model.fileURL == nil && !model.isDirty
            for url in urls {
                if currentStillFree {
                    // 装不进去（编码不支持 / 权限）时要落到新窗口那条路上：
                    // 以前这里不看返回值，双击文档只弹一个错误框、什么也不打开。
                    switch model.openFromFinder(url) {
                    case .opened:
                        currentStillFree = false
                        continue
                    case .cancelled:
                        // 用户点了「取消」：这一批都不该再往下开窗，否则会连着追问好几遍
                        return
                    case .failed:
                        // 错误框已经说明原因了。换新窗口再试一次只会把同一个框再弹一遍，
                        // 所以放过这一个文件，后面的照常处理。
                        continue
                    }
                }
                WindowManager.shared.openNewWindow(load: url)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        WindowManager.shared.confirmTerminateAll() ? .terminateNow : .terminateCancel
    }

    /// 程序坞菜单：新建窗口 + 最近文件
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let newItem = NSMenuItem(title: "新建窗口", action: #selector(WindowManager.dockNewWindow), keyEquivalent: "")
        newItem.target = WindowManager.shared
        menu.addItem(newItem)
        for path in RecentFiles.shared.paths.prefix(5) {
            let item = NSMenuItem(title: RecentFiles.menuTitle(for: path),
                                  action: #selector(WindowManager.dockOpenPath(_:)), keyEquivalent: "")
            item.toolTip = path
            item.target = WindowManager.shared
            item.representedObject = path
            menu.addItem(item)
        }
        return menu
    }

    /// 启动参数（自动化 / 演示）：--load <file.md>、--reading、--nosidebar、--outline、--typewriter、--theme <auto|light|dark>
    private func applyLaunchArguments(retriesLeft: Int = 60) {
        let args = CommandLine.arguments
        var loadPath: String?
        if let index = args.firstIndex(of: "--load"), index + 1 < args.count {
            loadPath = args[index + 1]
        }
        let reading = args.contains("--reading")
        let hideSidebar = args.contains("--nosidebar")
        let outline = args.contains("--outline")
        let typewriter = args.contains("--typewriter")
        var themeSet = false
        if retriesLeft == 60, let ti = args.firstIndex(of: "--theme"), ti + 1 < args.count {
            let persist = !DocumentModel.isAutomationRun
            switch args[ti + 1] {
            case "light":
                ThemeCenter.shared.set(.light, broadcast: persist)
                themeSet = true
            case "dark":
                ThemeCenter.shared.set(.dark, broadcast: persist)
                themeSet = true
            case "auto":
                ThemeCenter.shared.set(.auto, broadcast: persist)
                themeSet = true
            default: break
            }
        }
        guard loadPath != nil || reading || hideSidebar || outline || typewriter || themeSet else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard let model = WindowManager.shared.primaryModel else {
                if retriesLeft > 0 {
                    self.applyLaunchArguments(retriesLeft: retriesLeft - 1)
                }
                return
            }
            if let loadPath, model.fileURL == nil { model.load(URL(fileURLWithPath: loadPath)) }
            if hideSidebar { model.sidebarVisible = false }
            if outline { model.sidebarMode = 1 }
            if typewriter { model.typewriterMode = true }
            if reading { model.toggleReadingMode() }
        }
    }

    /// 崩溃恢复：检测自动保存草稿并提示
    private func promptRecoveryIfAny() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            let drafts = Autosave.shared.pendingDrafts()
            guard !drafts.isEmpty else { return }
            let names = drafts.prefix(3).map { "\($0.draft.name)" }.joined(separator: "、")
            let more = drafts.count > 3 ? " 等" : ""
            let alert = NSAlert()
            alert.messageText = drafts.count == 1 ? "检测到 1 份未保存的草稿" : "检测到 \(drafts.count) 份未保存的草稿"
            alert.informativeText = "上次可能未正常退出，检测到：\(names)\(more)。要恢复这些草稿吗？"
            if drafts.contains(where: { $0.draft.originalPath != nil && $0.draft.safeOriginal == nil }) {
                alert.informativeText += "\n原文已变化、已移走或缺少版本信息的草稿会恢复为副本。"
            }
            alert.addButton(withTitle: "恢复")
            alert.addButton(withTitle: "稍后处理")
            alert.addButton(withTitle: "丢弃…")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                for (url, draft) in drafts {
                    let model = WindowManager.shared.openNewWindow()
                    model.restore(from: draft, recoveryFile: url)
                }
            case .alertThirdButtonReturn:
                let confirm = NSAlert()
                confirm.alertStyle = .warning
                confirm.messageText = "确定丢弃这 \(drafts.count) 份未保存的草稿？"
                confirm.informativeText = "此操作无法撤销，原文档不会被修改。"
                confirm.addButton(withTitle: "取消")
                confirm.addButton(withTitle: "丢弃草稿")
                if confirm.runModal() == .alertSecondButtonReturn {
                    for (url, _) in drafts { Autosave.shared.remove(url) }
                }
            default: break
            }
        }
    }
}

// MARK: - 菜单栏

struct MarkWriteCommands: Commands {
    @ObservedObject private var recents = RecentFiles.shared
    private var activeModel: DocumentModel? { WindowManager.shared.activeModel }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建窗口") { WindowManager.shared.openNewWindow() }
                .keyboardShortcut("n", modifiers: .command)
            Button("新建标签页") { WindowManager.shared.openTabbedWindow() }
                .keyboardShortcut("t", modifiers: .command)
            // 同一扇窗口里回到白纸。⌘N 留给「新建窗口」（macOS 的肌肉记忆），
            // 这里用 ⌘⇧N —— 想清空重写时不用再开窗关窗。
            Button("清空当前文档") { activeModel?.newDocument() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("打开工作区…") { activeModel?.openWorkspaceFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("打开…") { activeModel?.openDocument() }
                .keyboardShortcut("o", modifiers: .command)
            Menu("打开最近") {
                if recents.paths.isEmpty {
                    Text("暂无最近文件")
                } else {
                    ForEach(recents.paths, id: \.self) { path in
                        Button(RecentFiles.menuTitle(for: path)) {
                            WindowManager.shared.openPath(URL(fileURLWithPath: path))
                        }
                    }
                    Divider()
                    Button("清空最近列表") { RecentFiles.shared.clear() }
                }
            }
            Divider()
            Button("快速打开…") {
                if let m = activeModel {
                    QuickOpenController.shared.toggle(in: m)
                } else {
                    WindowManager.shared.openNewWindow()
                }
            }
                // ⌘P 让给「打印」（全平台的肌肉记忆，不能抢）。
                // 快速打开退到 ⇧⌘P —— 和 Sublime 的 command palette 同一个位置，顺手。
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("在访达中显示") { activeModel?.revealInFinder() }
        }
        CommandGroup(replacing: .saveItem) {
            Button("保存") { _ = activeModel?.save() }
                .keyboardShortcut("s", modifiers: .command)
            Button("另存为…") { _ = activeModel?.saveAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Divider()
            Button("导出 HTML…") { activeModel?.exportHTML() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("导出 PDF…") { activeModel?.exportPDF() }
            Divider()
            Button("导出 Word…") { activeModel?.exportWord() }
            Button("导出 EPUB（整书）…") { activeModel?.exportEpub() }
            Button("导出长图文卡片（PNG）…") { activeModel?.exportShareCardPNG() }
            Button("导出小红书 3:4 组图（PNG）…") { activeModel?.exportXiaohongshuCarousel() }
            Button("导出 3:4 书页金句签（PNG）…") { activeModel?.exportQuoteBookmarkPNG() }
            Button("导出完稿藏书票 Ex Libris（PNG）…") { activeModel?.exportExLibrisMilestonePNG() }
            Divider()
            Button("中文成稿体检 & 一键修复") { activeModel?.runManuscriptHealthCheck() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("离线语音听稿校对") { activeModel?.toggleProofreadSpeech() }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Menu("章节时光机（本地快照）") {
                Button("留存当前快照") { activeModel?.saveChapterSnapshot() }
                Button("从历史快照恢复…") { activeModel?.promptRestoreChapterSnapshot() }
            }
            Divider()
            Button("复制为 HTML") { activeModel?.copyHTMLToClipboard() }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("复制为公众号 / 知乎排版") { activeModel?.copyWeChatHTMLToClipboard() }
                .keyboardShortcut("w", modifiers: [.command, .option, .shift])
            Button("收藏选中内容到 ClipStack 信息卡") { SuiteCoordinator.sendSelectionToClipStack() }
            Button("从 ClipStack 检索工作区素材…") { SuiteCoordinator.openClipStackWorkspaceSearch() }
                .keyboardShortcut("v", modifiers: [.command, .option, .shift])
        }
        // 关窗 / 关闭全部：replacing: .saveItem 会把系统自带的「关闭 ⌘W」整组换掉，
        // 不补回来就只剩标题栏那个红点可点，⌘W 完全没反应。
        CommandGroup(replacing: .undoRedo) {
            // 编辑器用的是自己的 undoManager（见 MarkTextView.undoManager），
            // 菜单必须直接问第一响应者要，不能走窗口级 undo: 派发，否则撤销的是别的编辑器实例。
            Button("撤销") { WindowManager.shared.performUndo() }
                .keyboardShortcut("z", modifiers: .command)
            Button("重做") { WindowManager.shared.performRedo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        // ⌘F：编辑区早就开了 usesFindBar，但菜单里没有这一项，快捷键无从触发。
        // 查找栏自己处理「下一处 / 上一处」，菜单只需要把动作送进第一响应者。
        CommandGroup(replacing: .textEditing) {
            Button("查找…") { WindowManager.shared.performFind(.showFindInterface) }
                .keyboardShortcut("f", modifiers: .command)
            Button("查找并替换…") { WindowManager.shared.performFind(.showReplaceInterface) }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("查找下一个") { WindowManager.shared.performFind(.nextMatch) }
                .keyboardShortcut("g", modifiers: .command)
            Button("查找上一个") { WindowManager.shared.performFind(.previousMatch) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(after: .saveItem) {
            Divider()
            // 不能直接对 NSApp.keyWindow 调 performClose：关键窗口常常是 ⇧⌘P 面板 /
            // 保存面板 / 导出用的离屏窗口，那样按 ⌘W 关掉的是面板，文档窗口还开着，
            // 用户会以为「⌘W 没反应」。
            Button("关闭窗口") { WindowManager.shared.closeKeyDocumentWindow() }
                .keyboardShortcut("w", modifiers: .command)
            Button("关闭全部窗口") { WindowManager.shared.closeAllWindows() }
                .keyboardShortcut("w", modifiers: [.command, .option])
        }
        // 打印：以前整个应用没有任何打印入口。系统默认的 .printItem 会直接把
        // print: 派发给第一响应者 —— 在 MarkTextView 上印出来的是**源码**（还带行号），
        // 不是排版后的稿子。这里整组换掉，走离屏渲染 + 系统打印面板。
        CommandGroup(replacing: .printItem) {
            Button("打印…") { activeModel?.printDocument() }
                .keyboardShortcut("p", modifiers: .command)
        }
        CommandMenu("格式") {
            Button("加粗") { FormatAction.post(.bold) }
                .keyboardShortcut("b", modifiers: .command)
            Button("斜体") { FormatAction.post(.italic) }
                .keyboardShortcut("i", modifiers: .command)
            Button("删除线") { FormatAction.post(.strike) }
            Button("行内代码") { FormatAction.post(.code) }
                .keyboardShortcut("e", modifiers: .command)
            Button("链接") { FormatAction.post(.link) }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("标题 1") { FormatAction.post(.h1) }
                .keyboardShortcut("1", modifiers: .command)
            Button("标题 2") { FormatAction.post(.h2) }
                .keyboardShortcut("2", modifiers: .command)
            Button("标题 3") { FormatAction.post(.h3) }
                .keyboardShortcut("3", modifiers: .command)
            Divider()
            Button("无序列表") { FormatAction.post(.ul) }
                .keyboardShortcut("8", modifiers: [.command, .shift])
            Button("有序列表") { FormatAction.post(.ol) }
                .keyboardShortcut("7", modifiers: [.command, .shift])
            Button("引用块") { FormatAction.post(.quote) }
            Divider()
            Menu("插入") {
                Button("表格") { insertSnippet("| 列 1 | 列 2 | 列 3 |\n| --- | --- | --- |\n|  |  |  |\n") }
                Button("代码块") { insertSnippet("```\n\n```") }
                Button("分割线") { insertSnippet("\n---\n") }
            }
        }
        CommandGroup(after: .sidebar) {
            Divider()
            Button("切换预览区") { activeModel?.togglePreview() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
            Button("切换侧栏") { activeModel?.toggleSidebar() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("切换阅读模式") { activeModel?.toggleReadingMode() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("切换滚动同步") { activeModel?.toggleSyncScroll() }
            Divider()
            Menu("主题") {
                Button("跟随系统") { ThemeCenter.shared.set(.auto) }
                Button("浅色") { ThemeCenter.shared.set(.light) }
                Button("深色") { ThemeCenter.shared.set(.dark) }
            }
            Button("打字机模式") { activeModel?.typewriterMode.toggle() }
            Button("拼写检查") { activeModel?.spellCheckEnabled.toggle() }
            Divider()
            Button("行号") { activeModel?.showLineNumbers.toggle() }
            Button("专注模式") { activeModel?.focusMode.toggle() }
            Divider()
            Button("截图插入…") { activeModel?.insertScreenshot() }
                .keyboardShortcut("v", modifiers: [.command, .option])
            Divider()
            Button("放大文字") { activeModel?.adjustFontSize(1) }
                .keyboardShortcut("=", modifiers: .command)
            Button("缩小文字") { activeModel?.adjustFontSize(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("恢复默认字号") { activeModel?.resetFontSize() }
                .keyboardShortcut("0", modifiers: .command)
        }
    }

    private func insertSnippet(_ text: String) {
        NotificationCenter.default.post(name: .mwInsertText, object: WindowManager.shared.activeModel, userInfo: ["text": text])
    }
}

// MARK: - 冒烟截图模式（--screenshot <path>：启动后截取真实窗口再退出）

enum ScreenshotMode {
    static func maybeSchedule() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--screenshot"), index + 1 < args.count else { return }
        let path = args[index + 1]
        var scrollLine: Int?
        if let sIndex = args.firstIndex(of: "--shot-scroll"), sIndex + 1 < args.count {
            scrollLine = Int(args[sIndex + 1])
        }
        var loadPath: String?
        if let lIndex = args.firstIndex(of: "--load"), lIndex + 1 < args.count {
            loadPath = args[lIndex + 1]
        }
        // 等窗口出现；场景窗口迟迟不现时自建窗口兜底（CLI 启动时序波动）
        waitForWindow(tries: 14, interval: 0.4) { found in
            if !found {
                print("SCREENSHOT: scene window slow, open fallback window")
                _ = WindowManager.shared.openNewWindow()
            }
            waitForWindow(tries: 25, interval: 0.4) { found2 in
                guard found2 else {
                    print("SCREENSHOT: window not found, abort; windows=\(NSApp.windows.count) visible=\(NSApp.windows.filter { $0.isVisible }.count)")
                    WindowManager.shared.markAllClean()
                    NSApp.terminate(nil)
                    return
                }
                if let loadPath, let model = WindowManager.shared.primaryModel, model.fileURL == nil {
                    model.load(URL(fileURLWithPath: loadPath))
                }
                if let qIndex = args.firstIndex(of: "--query"), qIndex + 1 < args.count,
                   let model = WindowManager.shared.primaryModel {
                    model.workspaceSearchQuery = args[qIndex + 1]
                    model.scheduleWorkspaceSearch()
                }
                if args.contains("--query"), args.contains("--qprobe") {
                    for delay in [3.0, 6.5] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        if let model = WindowManager.shared.primaryModel {
                            let wsPath = model.workspaceURL?.path ?? "nil"
                            let hit0 = model.workspaceSearchResults.first?.excerpt ?? "-"
                            print("QPROBE@\(delay) query=\(model.workspaceSearchQuery) results=\(model.workspaceSearchResults.count) tree=\(model.workspaceTree.count) ws=\(wsPath) hit0=\(hit0)")
                        }
                    }
                    }
                }
                // 给渲染（含 KaTeX / Mermaid 异步处理）留出时间
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                    prepareWindow()
                    Self.applyScroll(scrollLine)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        Self.applyScroll(scrollLine)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            capture(to: path)
                            WindowManager.shared.markAllClean()
                            NSApp.terminate(nil)
                        }
                    }
                }
            }
        }
    }

    private static func applyScroll(_ line: Int?) {
        guard let line else { return }
        WindowManager.shared.primaryModel?.previewWebView?.evaluateJavaScript("window.__mw && __mw.scrollToLine(\(line));", completionHandler: nil)
    }

    private static func waitForWindow(tries: Int, interval: Double, completion: @escaping (Bool) -> Void) {
        var remaining = tries
        func tick() {
            if NSApp.windows.contains(where: { $0.isVisible && $0.contentView != nil }) {
                completion(true)
                return
            }
            remaining -= 1
            if remaining <= 0 {
                completion(false)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { tick() }
        }
        DispatchQueue.main.async { tick() }
    }

    private static func prepareWindow() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        let visible = window.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetWidth = min(1280, visible.width - 60)
        let targetHeight = min(860, visible.height - 60)
        var frame = window.frame
        if frame.width < targetWidth || frame.height < targetHeight {
            frame.size = NSSize(width: max(frame.width, targetWidth), height: max(frame.height, targetHeight))
            window.setFrame(frame, display: true)
        }
    }

    private static func capture(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return }
        let target: NSView?
        if let frameView = window.contentView?.superview, frameView.bounds.width >= 400 {
            target = frameView
        } else {
            target = window.contentView
        }
        guard let view = target, view.bounds.width >= 400 else { return }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
