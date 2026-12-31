import Foundation

// MARK: - 主题模式

enum ThemeMode: Int {
    case auto = 0
    case light = 1
    case dark = 2

    var label: String {
        switch self {
        case .auto: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var cssName: String {
        switch self {
        case .auto: return "auto"
        case .light: return "light"
        case .dark: return "dark"
        }
    }
}

// MARK: - 编辑区字体风格

enum EditorFontStyle: String, CaseIterable, Identifiable {
    case sans
    case serif
    case mono

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sans: return "苹方舒适"
        case .serif: return "宋体书卷"
        case .mono: return "等宽源码"
        }
    }
}

// MARK: - 偏好存取（UserDefaults 封装）

enum Prefs {
    // 窗口回归会切换工作区，不能污染用户的最近文件和首次启动状态。
    private static let d: UserDefaults = {
        if CommandLine.arguments.contains("--apptest") {
            let domain = "com.alin.markwrite.apptest"
            let defaults = UserDefaults(suiteName: domain)!
            defaults.removePersistentDomain(forName: domain)
            return defaults
        }
        return .standard
    }()

    static var defaultFontSize: CGFloat {
        get {
            let v = d.double(forKey: "mw.defaultFontSize")
            return v > 0 ? CGFloat(v) : 14
        }
        set { d.set(Double(newValue), forKey: "mw.defaultFontSize") }
    }

    static var themeMode: ThemeMode {
        get { ThemeMode(rawValue: d.integer(forKey: "mw.themeMode")) ?? .auto }
        set { d.set(newValue.rawValue, forKey: "mw.themeMode") }
    }

    static var autosaveEnabled: Bool {
        get { d.object(forKey: "mw.autosaveEnabled") == nil ? true : d.bool(forKey: "mw.autosaveEnabled") }
        set { d.set(newValue, forKey: "mw.autosaveEnabled") }
    }

    static var syncScrollDefault: Bool {
        get { d.object(forKey: "mw.syncScrollDefault") == nil ? true : d.bool(forKey: "mw.syncScrollDefault") }
        set { d.set(newValue, forKey: "mw.syncScrollDefault") }
    }

    static var spellCheckDefault: Bool {
        get { d.object(forKey: "mw.spellCheck") == nil ? false : d.bool(forKey: "mw.spellCheck") }
        set { d.set(newValue, forKey: "mw.spellCheck") }
    }

    static var lineNumbersDefault: Bool {
        get { d.object(forKey: "mw.lineNumbers") == nil ? true : d.bool(forKey: "mw.lineNumbers") }
        set { d.set(newValue, forKey: "mw.lineNumbers") }
    }

    static var workspacePath: String? {
        get { let v = d.string(forKey: "mw.workspacePath"); return (v?.isEmpty ?? true) ? nil : v }
        set { 
            if let newValue { d.set(newValue, forKey: "mw.workspacePath") }
            else { d.removeObject(forKey: "mw.workspacePath") }
        }
    }

    static var focusDefault: Bool {
        get { d.object(forKey: "mw.focusMode") == nil ? false : d.bool(forKey: "mw.focusMode") }
        set { d.set(newValue, forKey: "mw.focusMode") }
    }

    /// 欢迎页只在第一次启动时作为初始正文出现；之后新窗口一律空白。
    /// 以前每个新窗口的初始正文都是整篇欢迎文档，「新建」等于没新建，
    /// 想从一张白纸开始还得先全选删掉。
    static var welcomeShown: Bool {
        get { d.bool(forKey: "mw.welcomeShown") }
        set { d.set(newValue, forKey: "mw.welcomeShown") }
    }

    static var recentPaths: [String] {
        get { d.stringArray(forKey: "mw.recentFiles") ?? [] }
        set { d.set(Array(newValue.prefix(10)), forKey: "mw.recentFiles") }
    }

    /// LocalSuite 生态联动：CalendarTodo 开启番茄钟时自动进入专注模式
    static var suiteAutoFocus: Bool {
        get { d.object(forKey: "mw.suiteAutoFocus") == nil ? true : d.bool(forKey: "mw.suiteAutoFocus") }
        set { d.set(newValue, forKey: "mw.suiteAutoFocus") }
    }

    /// SuSuite 生态联动：保存时输出不含正文的脱敏字数快照（widget-snapshot.json）
    static var suiteSnapshotEnabled: Bool {
        get { d.object(forKey: "mw.suiteSnapshotEnabled") == nil ? true : d.bool(forKey: "mw.suiteSnapshotEnabled") }
        set {
            d.set(newValue, forKey: "mw.suiteSnapshotEnabled")
            if !newValue { SuiteWritingSnapshot.remove() }
        }
    }

    /// SuSuite 生态联动：与其它素序应用同步浅色 / 深色 / 跟随系统外观
    static var suiteSyncAppearance: Bool {
        get { d.object(forKey: "mw.suiteSyncAppearance") == nil ? true : d.bool(forKey: "mw.suiteSyncAppearance") }
        set { d.set(newValue, forKey: "mw.suiteSyncAppearance") }
    }

    /// 编辑区字体风格（默认舒适无衬线，告别程序员等宽框）
    static var editorFontStyle: EditorFontStyle {
        get { EditorFontStyle(rawValue: d.string(forKey: "mw.editorFontStyle") ?? "") ?? .sans }
        set { d.set(newValue.rawValue, forKey: "mw.editorFontStyle") }
    }

    /// 素瓷宣纸暖底色（浅色模式下编辑区采用 #F7F5F0 护眼宣纸底）
    static var porcelainPaperBackground: Bool {
        get { d.object(forKey: "mw.porcelainPaperBg") == nil ? true : d.bool(forKey: "mw.porcelainPaperBg") }
        set { d.set(newValue, forKey: "mw.porcelainPaperBg") }
    }

    /// 创作者自定义落款（用于小红书组图、金句书签卡、藏书票与 EPUB 作者名）
    static var authorSignature: String {
        get { d.string(forKey: "mw.authorSignature") ?? "" }
        set { d.set(newValue, forKey: "mw.authorSignature") }
    }

    /// 每日温和码字目标（0 表示关闭；常见预设 500 / 1000 / 2000 / 3000）
    static var dailyWordGoal: Int {
        get { max(0, d.integer(forKey: "mw.dailyWordGoal")) }
        set { d.set(max(0, newValue), forKey: "mw.dailyWordGoal") }
    }
}

/// 每日温和码字目标纯计算器（不弹焦虑窗，达成后状态栏轻点即可导出藏书票）
struct DailyWordGoalStatus: Equatable {
    let written: Int
    let goal: Int

    var isEnabled: Bool { goal > 0 }
    var progress: Double { goal > 0 ? min(1.0, Double(max(0, written)) / Double(goal)) : 0 }
    var isReached: Bool { goal > 0 && written >= goal }
    var label: String {
        guard goal > 0 else { return "设目标" }
        return isReached ? "今日目标已达成（+\(written)）" : "今日 +\(max(0, written)) / \(goal) 字"
    }

    static func evaluate(written: Int, goal: Int) -> DailyWordGoalStatus {
        DailyWordGoalStatus(written: max(0, written), goal: max(0, goal))
    }
}
