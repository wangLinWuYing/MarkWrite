import SwiftUI
import WebKit

// MARK: - 预览（WKWebView 封装：壳页一次加载，内容经 JS 注入；滚动同步桥；链接走系统浏览器）

struct PreviewView: NSViewRepresentable {
    @ObservedObject var model: DocumentModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "mwSync")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsMagnification = false
        webView.underPageBackgroundColor = .textBackgroundColor
        context.coordinator.loadShell(into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.model = model
        context.coordinator.push(html: model.renderedHTML, zoom: model.previewZoom, syncEnabled: model.syncScrollEnabled)
    }

    /// 预览被关掉（⌘⇧V / 切阅读模式重排）时 SwiftUI 会把 WKWebView 从视图树里拿掉。
    /// 以前没有这一步：WKUserContentController 强引用着 Coordinator，Coordinator 又强引用
    /// 文档模型，每开关一次预览就永久留下一份模型 + 一个 WebView。
    /// 关预览后 model.previewWebView（weak）也该断掉，否则主题推送 / 滚动同步
    /// 还在往一个已经不在窗口里的 WebView 发 JS。
    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "mwSync")
        webView.navigationDelegate = nil
        webView.stopLoading()
        coordinator.detach(webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var model: DocumentModel
        private weak var webView: WKWebView?
        private var pendingHTML = ""
        private var pendingZoom: Double = 1
        private var pendingSync = true
        private var lastHTML: String?
        private var lastZoom: Double = -1
        private var lastSync: Bool?
        private var lastTheme: String?
        private var loaded = false

        init(model: DocumentModel) { self.model = model }

        /// 与 dismantleNSView 配套：把这个 WebView 从模型上摘掉，
        /// 之后主题推送 / 滚动同步不会再有指针指向已经销毁的预览。
        func detach(_ webView: WKWebView) {
            if model.previewWebView === webView { model.previewWebView = nil }
            if self.webView === webView { self.webView = nil }
            loaded = false
        }

        func loadShell(into webView: WKWebView) {
            self.webView = webView
            // 壳页体积较大（内联 KaTeX/Mermaid），放到后台组装，避免阻塞窗口创建。
            // 组装期间预览可能已经被关掉（⌘⇧V / 切阅读模式）：dismantleNSView 会把
            // self.webView 置 nil 并 stopLoading，这里必须认这个状态，否则壳页会在
            // 视图已经从窗口里摘掉之后才 load，白占一份几十 MB 的内联资源。
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak webView] in
                let shell = HTMLTemplate.previewShell()
                DispatchQueue.main.async {
                    guard let self, let webView, self.webView === webView else { return }
                    webView.loadHTMLString(shell, baseURL: nil)
                }
            }
        }

        func push(html: String, zoom: Double, syncEnabled: Bool) {
            pendingHTML = html
            pendingZoom = zoom
            pendingSync = syncEnabled
            if loaded { apply() }
        }

        private func apply() {
            guard loaded, let webView else { return }
            let themeName = ThemeCenter.shared.mode.cssName
            if lastTheme != themeName {
                lastTheme = themeName
                webView.evaluateJavaScript("window.__mw && __mw.setTheme('\(themeName)');", completionHandler: nil)
            }
            if lastZoom != pendingZoom {
                lastZoom = pendingZoom
                webView.evaluateJavaScript("window.__mw && __mw.setZoom(\(pendingZoom));", completionHandler: nil)
            }
            if lastSync != pendingSync {
                lastSync = pendingSync
                let literal = pendingSync ? "true" : "false"
                webView.evaluateJavaScript("window.__mw && __mw.setSync(\(literal));", completionHandler: nil)
            }
            if lastHTML != pendingHTML {
                lastHTML = pendingHTML
                webView.callAsyncJavaScript(
                    "window.__mw && __mw.render(html);",
                    arguments: ["html": pendingHTML],
                    in: nil,
                    in: .page,
                    completionHandler: nil
                )
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            lastHTML = nil
            lastZoom = -1
            lastSync = nil
            lastTheme = nil
            model.registerPreview(webView: webView)
            apply()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "mwSync",
                  let body = message.body as? [String: Any] else { return }
            if let line = body["line"] as? Int {
                DispatchQueue.main.async { [weak self] in
                    self?.model.previewDidScroll(toLine: line)
                }
            } else if let clickLine = body["clickLine"] as? Int {
                DispatchQueue.main.async { [weak self] in
                    self?.model.navigate(toLine: clickLine)
                }
            } else if let href = body["linkHref"] as? String {
                DispatchQueue.main.async { [weak self] in
                    self?.model.openPreviewLink(href)
                }
            }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                let scheme = url.scheme?.lowercased() ?? ""
                if scheme == "http" || scheme == "https" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                // 仅允许壳页自身（about:blank#...）的页内锚点跳转；
                // 带 #fragment 的外部自定义协议（如 obsidian://...#sec）应交给系统打开。
                if scheme == "about", url.fragment != nil {
                    decisionHandler(.allow)
                    return
                }
                // 明确拦截危险协议，避免 file:/javascript:/vbscript:/data: 透传给系统打开
                if ["file", "javascript", "vbscript", "data"].contains(scheme) {
                    decisionHandler(.cancel)
                    return
                }
                if !scheme.isEmpty {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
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
    }
}
