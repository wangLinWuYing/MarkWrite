import AppKit
import WebKit

// MARK: - 离屏导出渲染器（HTML / PDF / Word / 剪贴板共用）
//
// 以前导出都直接借用「预览用」的那个 WKWebView：
//   • 预览关掉（⌘⇧V）或处于阅读模式时 previewWebView 为 nil 或不可见，导出直接失败；
//   • 预览跟随深色主题时，导出的 PDF 是黑底白字，打印一塌糊涂；
//   • Word / 剪贴板压根不走渲染管线，公式只剩 TeX 原文、Mermaid 只剩代码块。
// 现在导出一律开一个离屏 WebView，强制浅色主题，渲染完再取结果，互不影响。

final class OffscreenRenderer: NSObject, WKNavigationDelegate {

    private var webView: WKWebView?
    private var window: NSWindow?
    private var loaded = false
    private var pendingBody: String?
    private var onRendered: ((Bool) -> Void)?
    private var watchdog: DispatchWorkItem?
    /// 轮询代计数：tearDown / 一次投递之后自增，让还在排队的 poll 闭包认出自己过期。
    /// 以前只有一个「回调非空」的判断：20 秒兜底与轮询几乎同时到点，finish 会走两遍，
    /// 第一遍已经交付并把回调置空，第二遍仍会去 evaluateJavaScript —— 此时 tearDown 可能
    /// 已经把 webView 置 nil，日志里就是一堆 "JavaScript execution failed"。
    private var pollGeneration = 0

    /// 页面宽度：A4 @96dpi，保证导出的 PDF 行宽正常
    private static let pageWidth: CGFloat = 794

    /// 离屏窗口的身份标记：ThemeCenter 切主题时会遍历 NSApp.windows 把外观清成 nil，
    /// 必须凭这个标记把强制浅色的导出窗口排除在外。
    static let windowID = NSUserInterfaceItemIdentifier("com.alin.markwrite.offscreen-export")

    func start(body: String, completion: @escaping (Bool) -> Void) {
        pendingBody = body
        onRendered = completion

        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: Self.pageWidth, height: 1123),
                                configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView

        // 离屏窗口：不显示，但让 WebKit 认为视图在窗口里，排版 / 截图才稳定
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: Self.pageWidth, height: 1123),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = webView
        window.appearance = NSAppearance(named: .aqua)
        window.identifier = Self.windowID
        window.orderBack(nil)
        self.window = window

        webView.loadHTMLString(HTMLTemplate.previewShell(), baseURL: nil)

        // 兜底：壳页加载失败 / JS 卡住时回调永远不会来，用户会以为导出没反应。
        // 20 秒后无论如何交回结果（拿不到就给 false，调用方用原始正文导出）。
        let item = DispatchWorkItem { [weak self] in self?.finish(false) }
        watchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: item)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        flush()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(false)
    }

    private func flush() {
        guard loaded, let webView, let body = pendingBody else { return }
        pendingBody = nil
        // 强制浅色：导出的东西是给纸 / 别人看的，不能跟着本机深色模式走
        webView.evaluateJavaScript("window.__mw && __mw.setTheme('light');", completionHandler: nil)
        webView.evaluateJavaScript("window.__mw && __mw.setSync(false);", completionHandler: nil)
        webView.evaluateJavaScript("window.__mw && __mw.renderForExport(\(PreviewView.Coordinator.jsonLiteral(body)));",
                                   completionHandler: nil)
        // KaTeX / Mermaid 首次渲染可能很慢（大文档里几十张图），20 秒轮询常常直接超时，
        // 于是「导出 PDF」退化成原始内容。这里同时放宽轮询窗口。
        if let current = watchdog { current.cancel() }
        let item = DispatchWorkItem { [weak self] in self?.finish(false) }
        watchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: item)
        pollGeneration += 1
        poll(attemptsLeft: 300, generation: pollGeneration)
    }

    private func poll(attemptsLeft: Int, generation: Int) {
        guard generation == pollGeneration else { return }
        guard onRendered != nil else { return }      // 已经交付过了，别再空转
        guard let webView else { finish(false); return }
        if attemptsLeft <= 0 { finish(false); return }
        webView.evaluateJavaScript("(window.__mwExportDone === true) ? String(window.__mwExportResult == null ? '' : window.__mwExportResult) : null") { [weak self] result, _ in
            guard let self, generation == self.pollGeneration else { return }
            // 「渲染完成」由 __mwExportDone 单独标记：正文本来就可能是空串（空文档、
            // 只剩 front matter 的稿子），拿「结果非空」当完成信号会一直等到超时，
            // 用户点一次导出干等半分钟，还收到一句不成立的「渲染超时」。
            if let s = result as? String {
                self.finish(true, html: s)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.poll(attemptsLeft: attemptsLeft - 1, generation: generation)
                }
            }
        }
    }

    private var resultHTML: String?
    private var resultReady = false

    /// 交付一次且仅一次：watchdog 与轮询都会走到这里，第二个进门的人直接退出。
    private func finish(_ ok: Bool, html: String? = nil) {
        guard onRendered != nil else { return }
        // 先作废所有在途的轮询与兜底计时器，再取结果：取结果本身是异步的，
        // 期间若 tearDown 把 webView 拆了，回调回来必须还能认出「已经交付过」。
        pollGeneration += 1
        watchdog?.cancel()
        watchdog = nil
        resultReady = ok
        if let html {
            // 轮询那条路已经把结果带回来了；空串是合法结果（空文档），不再当失败
            resultHTML = html
            deliver()
        } else if ok, let webView {
            webView.evaluateJavaScript("(window.__mwExportDone === true) ? String(window.__mwExportResult == null ? '' : window.__mwExportResult) : null") { [weak self] value, _ in
                guard let self else { return }
                if let s = value as? String {
                    self.resultHTML = s
                    self.resultReady = true
                } else {
                    self.resultReady = false
                }
                self.deliver()
            }
        } else {
            deliver()
        }
    }

    private func deliver() {
        watchdog?.cancel()
        watchdog = nil
        let callback = onRendered
        onRendered = nil
        // 只要渲染真的完成就算成功 —— 空正文也是合法结果，别让调用方退回原始 Markdown
        callback?(resultReady)
    }

    /// 渲染后的正文（KaTeX / Mermaid 已处理）
    var bodyHTML: String? { resultHTML }

    /// 正在进行的后续异步操作数（如逐页生成 PDF / 打印），防止关窗时误拆 WebView
    private var activeOperations = 0

    /// 还没交付或仍在执行 PDF/打印 —— 关窗时据此决定「能不能拆」
    var isRunning: Bool { onRendered != nil || activeOperations > 0 }

    /// ⌘P 显示系统面板，分页与版式由用户的打印设置决定。
    func printPage(completion: @escaping (Bool) -> Void) {
        guard let webView else { completion(false); return }
        activeOperations += 1
        defer { activeOperations = max(0, activeOperations - 1) }
        // 用副本：直接改 NSPrintInfo.shared 会把页边距改成本次的值，下次打印 / 别的文档都受影响
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
        info.topMargin = 36
        info.bottomMargin = 36
        info.leftMargin = 36
        info.rightMargin = 36
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        info.horizontalPagination = .automatic
        info.verticalPagination = .automatic

        let op = webView.printOperation(with: info)
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        // 必须留在主线程：WKWebView 取页面数据要回主线程，放到后台打印线程上跑，
        // 长篇文档会在第 2 页之后开始出空白页。进度面板仍由 run() 自己转，界面不会僵住。
        op.canSpawnSeparateThread = false
        completion(op.run())
    }

    /// 逐页指定 WebKit 的取景范围，默认范围只含首屏。按行框避开文字，保留 PDF 文本层。
    func makePDF(completion: @escaping (Data?) -> Void) {
        guard let webView else { completion(nil); return }
        activeOperations += 1
        let finishPDF: (Data?) -> Void = { [weak self] data in
            self?.activeOperations = max(0, (self?.activeOperations ?? 1) - 1)
            completion(data)
        }
        let layout = """
        (function() {
            const content = document.getElementById('content');
            if (!content) return null;
            const style = document.createElement('style');
            style.textContent = '.markdown-body{padding:0!important;max-width:none!important} pre{white-space:pre-wrap!important;overflow-wrap:anywhere} img,svg{max-height:1080px;object-fit:contain} table{display:table;table-layout:fixed;width:100%;overflow-wrap:anywhere}';
            document.head.appendChild(style);
            const width = document.documentElement.clientWidth;
            const height = Math.ceil(content.getBoundingClientRect().bottom + window.scrollY);
            const limit = Math.floor(width * (841.89 - 72) / (595.28 - 72));
            if (limit < 100) return null;
            const spans = [];
            const walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
            const range = document.createRange();
            function add(r) {
                if (r.height > 0 && r.width > 0 && r.height < limit)
                    spans.push([Math.floor(r.top + window.scrollY), Math.ceil(r.bottom + window.scrollY)]);
            }
            while (walker.nextNode()) {
                range.selectNodeContents(walker.currentNode);
                for (const r of range.getClientRects()) add(r);
            }
            content.querySelectorAll('img,svg,tr,h1,h2,h3').forEach(el => add(el.getBoundingClientRect()));
            spans.sort((a,b) => a[0] - b[0]);
            let pages = [width, 0], start = 0, index = 0;
            while (start + limit < height) {
                let edge = start + limit;
                while (index < spans.length && spans[index][1] <= start) index++;
                let changed = true;
                while (changed) {
                    changed = false;
                    for (let k = index; k < spans.length && spans[k][0] < edge; k++) {
                        const [top, bottom] = spans[k];
                        if (bottom > edge && top > start) {
                            edge = top;
                            changed = true;
                        }
                    }
                }
                pages.push(edge);
                start = edge;
            }
            pages.push(Math.max(start+1,height));
            return pages;
        })()
        """
        webView.evaluateJavaScript(layout) { value, _ in
            guard let dimensions = value as? [NSNumber], dimensions.count >= 3,
                  let output = NSMutableData(capacity: 65536),
                  let consumer = CGDataConsumer(data: output) else { finishPDF(nil); return }
            let width = CGFloat(dimensions[0].doubleValue)
            var page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
            guard width > 0, let pdf = CGContext(consumer: consumer, mediaBox: &page, nil) else {
                finishPDF(nil); return
            }
            let scale = (page.width - 72) / width
            func render(_ index: Int) {
                if index + 1 == dimensions.count {
                    pdf.closePDF()
                    finishPDF(output as Data)
                    return
                }
                let top = CGFloat(dimensions[index].doubleValue)
                let height = CGFloat(dimensions[index + 1].doubleValue) - top
                let config = WKPDFConfiguration()
                config.rect = CGRect(x: 0, y: top, width: width, height: height)
                webView.createPDF(configuration: config) { result in
                    guard case .success(let data) = result, let provider = CGDataProvider(data: data as CFData),
                          let document = CGPDFDocument(provider), let slice = document.page(at: 1) else {
                        pdf.closePDF()
                        finishPDF(nil)
                        return
                    }
                    let box = slice.getBoxRect(.mediaBox)
                    pdf.beginPDFPage(nil)
                    pdf.saveGState()
                    pdf.translateBy(x: 36, y: page.height - 36 - height * scale)
                    pdf.scaleBy(x: scale, y: scale)
                    pdf.translateBy(x: -box.minX, y: -box.minY)
                    pdf.drawPDFPage(slice)
                    pdf.restoreGState()
                    pdf.endPDFPage()
                    render(index + 1)
                }
            }
            render(1)
        }
    }

    deinit { tearDown() }

    /// 用完必须拆掉离屏窗口，否则每导出一次泄漏一个 WebView（几十 MB）
    func tearDown() {
        // 先作废在途的轮询：它每 0.1 秒还会往 webView 发一次 JS，
        // 拆完之后这些调用全落在 nil 上，白白拖到 300 次跑完。
        pollGeneration += 1
        watchdog?.cancel()
        watchdog = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        webView = nil
    }
}
