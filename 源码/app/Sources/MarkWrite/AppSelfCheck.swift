import AppKit
import WebKit

// MARK: - 应用级自检（MarkWrite --apptest：多窗口 / 滚动同步桥；无头运行后退出）
// 说明：SwiftUI 场景窗口的创建时机受系统影响；本自检对主窗口就绪做自适应等待，
// 超时后使用自建窗口继续验证多窗口与滚动桥（两者都是产品真实路径）。

enum AppSelfCheck {
    static func maybeRun() {
        guard CommandLine.arguments.contains("--apptest") else { return }
        // 兜底超时
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            print("APPTEST RESULT: FAIL (timeout)")
            WindowManager.shared.markAllClean()
            exit(2)
        }
        let loadPath = launchArgumentValue("--load")
        // 阶段 A：等 SwiftUI 主窗口（最多 10 秒）；超时退化为自建窗口
        waitFor(tries: 25, interval: 0.4, condition: { WindowManager.shared.primaryModel != nil }) { hasMain in
            let mainModel: DocumentModel
            let mainSource: String
            if let existing = WindowManager.shared.primaryModel {
                mainModel = existing
                mainSource = "swiftui-scene"
            } else {
                mainModel = WindowManager.shared.openNewWindow()
                mainSource = "manual-window"
            }
            if let loadPath, mainModel.fileURL == nil {
                mainModel.load(URL(fileURLWithPath: loadPath))
            }
            print("APPTEST main=\(mainSource)")
            print("APPTEST theme=\(ThemeCenter.shared.mode) nsapp=\(NSApp.appearance?.name.rawValue ?? "nil")")
            for w in NSApp.windows where w.isVisible {
                print("APPTEST win: appearance=\(w.appearance?.name.rawValue ?? "nil") effective=\(w.effectiveAppearance.name)")
            }
            let second = WindowManager.shared.openNewWindow()
            // 阶段 B：等预览 WebView 注册
            waitFor(tries: 40, interval: 0.4, condition: { mainModel.previewWebView != nil }) { hasWeb in
                let visible = NSApp.windows.filter { $0.isVisible }.count
                let controllers = WindowManager.shared.controllers.count
                let distinct = mainModel !== second
                print("APPTEST windows=\(visible) controllers=\(controllers) distinctModels=\(distinct)")
                guard hasWeb, let webView = mainModel.previewWebView else {
                    finish(ok: false, note: "no preview webview")
                    return
                }
                // 阶段 C：滚动同步桥 + 大纲提取核验
                checkScrollBridge(webView: webView, attemptsLeft: 8) { y, max in
                    print("APPTEST outlineCount=\(mainModel.outline.count)")
                    // 阶段 D：工作区（树扫描 + 全文检索）
                    let wsDir = URL(fileURLWithPath: NSTemporaryDirectory())
                        .appendingPathComponent("mw-apptest-ws-\(Int(Date().timeIntervalSince1970))")
                    try? FileManager.default.createDirectory(at: wsDir.appendingPathComponent("notes"), withIntermediateDirectories: true)
                    try? "第1章 测试\n堤防查账 关键词XYZ 出现\n".write(to: wsDir.appendingPathComponent("notes/a.md"), atomically: true, encoding: .utf8)
                    try? "另一篇\n含 关键词XYZ 的行\n".write(to: wsDir.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)
                    mainModel.setWorkspace(wsDir)
                    waitFor(tries: 30, interval: 0.2, condition: { !mainModel.workspaceTree.isEmpty }) { treeOk in
                        let hits = DocumentModel.searchVault(root: wsDir, query: "关键词XYZ").hits
                        let hitFiles = Set(hits.map { $0.file }).sorted().joined(separator: ",")
                        print("APPTEST workspace nodes=\(mainModel.workspaceTree.count) hits=\(hits.count) files=\(hitFiles)")
                        // 阶段 E：整书导出 EPUB（构建 + 回读校验）
                        let epubURL = wsDir.appendingPathComponent("book.epub")
                        let epubResult = EpubExporter.export(root: wsDir, output: epubURL, bookTitle: "压测书")
                        var epubOk = false
                        var epubNote = "skipped"
                        if case .success(let report) = epubResult, let entries = MiniZip.read((try? Data(contentsOf: epubURL)) ?? Data()) {
                            let names = entries.map { $0.name }
                            let opf = entries.first { $0.name == "OEBPS/content.opf" }?.data ?? Data()
                            let opfStr = String(decoding: opf, as: UTF8.self)
                            epubOk = epubURL.path.hasSuffix(".epub")
                                && report.chapterCount == 2
                                && !report.truncated
                                && entries.first?.name == "mimetype"
                                && names.contains("OEBPS/content.opf")
                                && names.contains("OEBPS/nav.xhtml")
                                && names.contains("OEBPS/text/chap-001.xhtml")
                                && names.contains("OEBPS/text/chap-002.xhtml")
                                && opfStr.contains("<spine>") && opfStr.contains("chap-002.xhtml")
                            epubNote = "chapters=\(report.chapterCount) entries=\(names.count)"
                        } else if case .failure(let e) = epubResult {
                            epubNote = "error=\(e.localizedDescription)"
                        }
                        print("APPTEST epub \(epubNote)")

                        let ok = visible >= 2 && controllers >= 2 && distinct && y > 0
                            && !mainModel.outline.isEmpty && treeOk
                            && hits.count >= 2 && Set(hits.map { $0.file }).count == 2
                            && epubOk
                        finish(ok: ok, note: "scrollY=\(y) maxScroll=\(max) outline=\(mainModel.outline.count) ws=\(mainModel.workspaceTree.count) hits=\(hits.count) epub=\(epubNote)")
                    }
                }
            }
        }
    }

    private static func launchArgumentValue(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private static func waitFor(tries: Int, interval: Double, condition: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        var remaining = tries
        func tick() {
            if condition() {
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

    private static func checkScrollBridge(webView: WKWebView, attemptsLeft: Int, completion: @escaping (Double, Double) -> Void) {
        webView.evaluateJavaScript("""
        (function(){
          if (!window.__mw) return null;
          var max = document.documentElement.scrollHeight - window.innerHeight;
          window.__mw.scrollToLine(30);
          return JSON.stringify({ y: window.scrollY, max: max });
        })()
        """) { result, error in
            if let s = result as? String,
               let data = s.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let y = obj["y"] as? Double,
               let max = obj["max"] as? Double {
                if y > 0 || max <= 0 {
                    completion(y, max)
                    return
                }
            }
            if attemptsLeft > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    checkScrollBridge(webView: webView, attemptsLeft: attemptsLeft - 1, completion: completion)
                }
            } else {
                print("APPTEST scroll error: \(String(describing: error))")
                completion(-1, -1)
            }
        }
    }

    private static func captureWindow(to path: String) {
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
        print("APPTEST shot saved: \(path)")
    }

    private static func finish(ok: Bool, note: String) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--apptest-shot"), i + 1 < args.count {
            captureWindow(to: args[i + 1])
        }
        print(ok ? "APPTEST RESULT: OK (\(note))" : "APPTEST RESULT: FAIL (\(note))")
        WindowManager.shared.markAllClean()
        exit(ok ? 0 : 1)
    }
}
