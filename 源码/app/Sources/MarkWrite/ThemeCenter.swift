import AppKit
import WebKit

// MARK: - 主题中心（跟随系统 / 浅色 / 深色；编辑区外观、预览 CSS 与素序 SuSuite 跨应用联动）

final class ThemeCenter: ObservableObject {
    static let shared = ThemeCenter()
    static let suiteAppearanceNotification = Notification.Name("com.wanglinwuying.suite.appearance.changed")

    @Published var mode: ThemeMode = Prefs.themeMode
    private var suiteObserver: NSObjectProtocol?

    func startObservingSuiteAppearance() {
        guard suiteObserver == nil else { return }
        suiteObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.suiteAppearanceNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, Prefs.suiteSyncAppearance else { return }
            if let source = note.userInfo?["source"] as? String, source == "MarkWrite" { return }
            guard let raw = note.userInfo?["mode"] as? String else { return }
            let mapped: ThemeMode
            switch raw {
            case "light": mapped = .light
            case "dark": mapped = .dark
            case "system", "auto": mapped = .auto
            default: return
            }
            if self.mode != mapped {
                self.set(mapped, broadcast: false)
            }
        }
    }

    func set(_ newMode: ThemeMode, broadcast: Bool = true) {
        mode = newMode
        Prefs.themeMode = newMode
        apply()
        if broadcast && Prefs.suiteSyncAppearance && !DocumentModel.isAutomationRun {
            let suiteMode: String
            switch newMode {
            case .auto: suiteMode = "system"
            case .light: suiteMode = "light"
            case .dark: suiteMode = "dark"
            }
            DistributedNotificationCenter.default().postNotificationName(
                Self.suiteAppearanceNotification,
                object: nil,
                userInfo: ["mode": suiteMode, "source": "MarkWrite"],
                deliverImmediately: true
            )
        }
    }

    /// 应用到整个应用（含后续新建窗口）与已注册的预览 WebView
    func apply() {
        let appearance: NSAppearance?
        switch mode {
        case .auto: appearance = nil
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        }
        NSApp.appearance = appearance
        // 只清「跟随应用」的窗口。离屏导出窗口是显式 .aqua 的 —— 导出跑到一半切主题，
        // 以前这里会把它的外观一并抹成 nil，离屏 WebView 跟着变深色，导出的 PDF 就是黑底白字。
        for window in NSApp.windows where window.identifier != OffscreenRenderer.windowID {
            window.appearance = nil
        }
        let name = mode.cssName
        WindowManager.shared.forEachModel { model in
            model.previewWebView?.evaluateJavaScript("window.__mw && __mw.setTheme('\(name)');", completionHandler: nil)
        }
    }
}
