import AppKit
import AppIntents
import Foundation

// MARK: - MarkWrite Apple Shortcuts / AppIntents（素序 · SuSuite 原生快捷指令支持）

@available(macOS 13.0, *)
struct OpenMarkWriteDocumentIntent: AppIntent {
    static var title: LocalizedStringResource = "在 MarkWrite 中打开文稿"
    static var description = IntentDescription("按本地文件路径打开一篇 Markdown 文稿，可选定位到指定行。")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "文件路径")
    var filePath: String

    @Parameter(title: "行号（可选）")
    var line: Int?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "文件路径不能为空。")
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return .result(dialog: "未找到文件：\(url.lastPathComponent)")
        }
        var comps = URLComponents()
        comps.scheme = "markwrite"
        comps.host = "open"
        var items = [URLQueryItem(name: "path", value: url.path)]
        if let line { items.append(URLQueryItem(name: "line", value: String(line))) }
        comps.queryItems = items
        if let openURL = comps.url {
            _ = SuiteCoordinator.shared.handleURL(openURL)
        }
        return .result(dialog: "已在 MarkWrite 中打开 \(url.lastPathComponent)")
    }
}

@available(macOS 13.0, *)
struct AppendMarkWriteInboxIntent: AppIntent {
    static var title: LocalizedStringResource = "向 MarkWrite 素材箱追加内容"
    static var description = IntentDescription("将灵感、摘录或剪贴板文字附时间戳追加至 MarkWrite 素材收集.md。")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "素材正文")
    var text: String

    @Parameter(title: "来源标注（可选）")
    var source: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "素材内容为空，未写入。")
        }
        var comps = URLComponents()
        comps.scheme = "markwrite"
        comps.host = "append"
        var items = [URLQueryItem(name: "text", value: trimmed)]
        if let src = source?.trimmingCharacters(in: .whitespacesAndNewlines), !src.isEmpty {
            items.append(URLQueryItem(name: "source", value: src))
        }
        comps.queryItems = items
        if let url = comps.url {
            _ = SuiteCoordinator.shared.handleURL(url)
        }
        return .result(dialog: "已写入 MarkWrite 素材箱。")
    }
}

@available(macOS 13.0, *)
struct ToggleMarkWriteFocusIntent: AppIntent {
    static var title: LocalizedStringResource = "切换 MarkWrite 专注模式"
    static var description = IntentDescription("开启或关闭 MarkWrite 当前窗口的专注写作模式。")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "开启专注模式", default: true)
    var enabled: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var comps = URLComponents()
        comps.scheme = "markwrite"
        comps.host = "focus"
        comps.queryItems = [URLQueryItem(name: "enabled", value: enabled ? "1" : "0")]
        if let url = comps.url {
            _ = SuiteCoordinator.shared.handleURL(url)
        }
        return .result(dialog: enabled ? "已开启 MarkWrite 专注模式。" : "已关闭 MarkWrite 专注模式。")
    }
}

@available(macOS 13.0, *)
struct MarkWriteAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AppendMarkWriteInboxIntent(),
            phrases: [
                "记一条素材到 \(.applicationName)",
                "Append note to \(.applicationName)"
            ],
            shortTitle: "写入素材箱",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: ToggleMarkWriteFocusIntent(),
            phrases: [
                "开启 \(.applicationName) 专注模式",
                "Focus mode in \(.applicationName)"
            ],
            shortTitle: "专注模式",
            systemImageName: "sparkles"
        )
    }
}
