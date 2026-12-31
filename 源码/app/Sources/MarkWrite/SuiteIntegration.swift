import AppKit
import Foundation

// MARK: - LocalSuite 跨应用协议实现（markwrite:// + 脱敏写作快照 + 专注联动）

enum MarkWriteURLCommand: Equatable {
    case open(path: String, line: Int?)
    case append(text: String?, image: String?, file: String?, source: String?)
    case focus(enabled: Bool?)
    case saveCard(kind: String, title: String, body: String)

    static func parse(_ url: URL) -> MarkWriteURLCommand? {
        guard url.scheme?.lowercased() == "markwrite" else { return nil }
        let host = (url.host ?? "").lowercased()
        let pathSegment = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let action = host.isEmpty ? pathSegment : host
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary(
            (components?.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name.lowercased(), value)
            },
            uniquingKeysWith: { _, last in last }
        )

        switch action {
        case "open":
            guard let rawPath = query["path"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPath.isEmpty else { return nil }
            let expanded = (rawPath as NSString).expandingTildeInPath
            let line = query["line"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            return .open(path: expanded, line: line)
        case "append":
            let rawText = query["text"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanText = (rawText?.isEmpty == false) ? rawText : nil
            let rawImage = query["image"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let expandedImage = (rawImage?.isEmpty == false) ? (rawImage! as NSString).expandingTildeInPath : nil
            guard cleanText != nil || expandedImage != nil else { return nil }
            let file = query["file"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let expandedFile = (file?.isEmpty == false) ? (file! as NSString).expandingTildeInPath : nil
            let source = query["source"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .append(
                text: cleanText,
                image: expandedImage,
                file: expandedFile,
                source: (source?.isEmpty == false) ? source : nil
            )
        case "focus":
            let raw = query["enabled"]?.lowercased()
            let enabled: Bool?
            if raw == "1" || raw == "true" || raw == "on" {
                enabled = true
            } else if raw == "0" || raw == "false" || raw == "off" {
                enabled = false
            } else {
                enabled = nil
            }
            return .focus(enabled: enabled)
        case "card":
            let rawTitle = query["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawBody = query["body"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawTitle.isEmpty || !rawBody.isEmpty else { return nil }
            let rawKind = query["kind"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "灵感"
            let kind = ["人物", "设定", "灵感"].contains(rawKind) ? rawKind : "灵感"
            let title = rawTitle.isEmpty ? String(rawBody.prefix(18)) : String(rawTitle.prefix(40))
            return .saveCard(kind: kind, title: title, body: String(rawBody.prefix(2000)))
        default:
            return nil
        }
    }
}

/// 脱敏只读写作快照（0o600），绝不包含任何稿件正文。
struct SuiteWritingSnapshot: Codable, Equatable {
    let version: Int
    let updatedAt: String
    let today: String
    let workspaceName: String
    let activeDocumentName: String
    let todayWordsDelta: Int
    let activeDocumentWords: Int
    let writingMinutes: Int

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("墨写/widget-snapshot.json")
    }

    static func write(_ snapshot: SuiteWritingSnapshot, to url: URL = defaultURL) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func remove(at url: URL = defaultURL) {
        try? FileManager.default.removeItem(at: url)
    }
}

struct WorkbenchFolderOffer: Equatable {
    let name: String
    let url: URL
}

final class SuiteCoordinator: ObservableObject {
    static let shared = SuiteCoordinator()

    enum EventName {
        static let projectActivated = Notification.Name("com.wanglinwuying.suite.project.activated")
        static let focusStarted = Notification.Name("com.wanglinwuying.suite.focus.started")
        static let focusEnded = Notification.Name("com.wanglinwuying.suite.focus.ended")
        static let writingMilestone = Notification.Name("com.wanglinwuying.suite.writing.milestone")
        static let presetApplied = Notification.Name("com.wanglinwuying.suite.preset.applied")
    }

    @Published var pendingWorkbenchFolder: WorkbenchFolderOffer?
    private var observers: [NSObjectProtocol] = []
    private weak var focusTargetModel: DocumentModel?
    private var lastReportedDay: String = ""
    private var todayAccumulatedDelta: Int = 0
    private var lastSessionDeltaByDoc: [String: Int] = [:]

    private init() {}

    func startObserving() {
        guard observers.isEmpty else { return }
        let dnc = DistributedNotificationCenter.default()
        let startObs = dnc.addObserver(forName: EventName.focusStarted, object: nil, queue: .main) { [weak self] _ in
            guard let self, Prefs.suiteAutoFocus else { return }
            guard let model = WindowManager.shared.activeModel else { return }
            if !model.focusMode {
                model.setFocusMode(true, persist: false)
                self.focusTargetModel = model
            }
        }
        let endObs = dnc.addObserver(forName: EventName.focusEnded, object: nil, queue: .main) { [weak self] _ in
            guard let self, let target = self.focusTargetModel else { return }
            self.focusTargetModel = nil
            target.setFocusMode(false, persist: false)
        }
        let presetObs = dnc.addObserver(forName: EventName.presetApplied, object: nil, queue: .main) { note in
            guard let mode = note.userInfo?["mode"] as? String else { return }
            Self.applyScenePreset(mode)
        }
        let projectObs = dnc.addObserver(forName: EventName.projectActivated, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            guard let rawName = note.userInfo?["projectName"] as? String,
                  let rawPath = note.userInfo?["rootPath"] as? String else { return }
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, path.hasPrefix("/") else { return }
            let folderURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard Self.directoryContainsWritingFiles(folderURL) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let current = WindowManager.shared.activeModel?.effectiveWorkspaceURL?.standardizedFileURL
                    if current != folderURL {
                        self.pendingWorkbenchFolder = WorkbenchFolderOffer(name: String(name.prefix(60)), url: folderURL)
                    }
                }
            }
        }
        observers = [startObs, endObs, presetObs, projectObs]
    }

    /// 轻量检测目录（最多扫描 2 层 / 200 项）是否包含 Markdown 或纯文本稿件，避免切到纯代码/媒体目录时打扰作者。
    static func directoryContainsWritingFiles(_ root: URL, maxEntries: Int = 200) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return false }
        let writingExts: Set<String> = ["md", "markdown", "mdown", "txt"]
        var checked = 0
        var queue: [(URL, Int)] = [(root, 0)]
        while !queue.isEmpty && checked < maxEntries {
            let (dir, depth) = queue.removeFirst()
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items {
                checked += 1
                if checked > maxEntries { return false }
                let ext = item.pathExtension.lowercased()
                if writingExts.contains(ext) { return true }
                if depth < 1,
                   let vals = try? item.resourceValues(forKeys: [.isDirectoryKey]),
                   vals.isDirectory == true {
                    let folderName = item.lastPathComponent
                    if folderName != "node_modules" && folderName != "target" && folderName != ".build" {
                        queue.append((item, depth + 1))
                    }
                }
            }
        }
        return false
    }

    static func applyScenePreset(_ mode: String) {
        switch mode.lowercased() {
        case "writer":
            Prefs.suiteAutoFocus = true
            Prefs.suiteSnapshotEnabled = true
        case "office":
            Prefs.suiteAutoFocus = false
            Prefs.suiteSnapshotEnabled = true
        case "quiet":
            Prefs.suiteAutoFocus = false
            Prefs.suiteSnapshotEnabled = false
        default:
            break
        }
    }

    private var lastHandledURL: (url: String, at: Date)?

    func handleURL(_ url: URL) -> Bool {
        guard let command = MarkWriteURLCommand.parse(url) else { return false }
        let now = Date()
        if let prev = lastHandledURL, prev.url == url.absoluteString,
           now.timeIntervalSince(prev.at) < 0.35 {
            return true
        }
        lastHandledURL = (url.absoluteString, now)
        DispatchQueue.main.async {
            self.execute(command, retriesLeft: 40)
        }
        return true
    }

    private func bringWindowToFront(for model: DocumentModel) {
        NSApp.activate(ignoringOtherApps: true)
        if let win = WindowManager.shared.controller(for: model)?.window {
            win.makeKeyAndOrderFront(nil)
        } else {
            NSApp.windows.first(where: { $0.canBecomeKey })?.makeKeyAndOrderFront(nil)
        }
    }

    private func openOrFocusFile(_ fileURL: URL, reloadIfOpen: Bool, fallbackModel model: DocumentModel) -> DocumentModel {
        if let existing = WindowManager.shared.controllers.first(where: { DocumentModel.sameFile($0.model.fileURL, fileURL) }) {
            if reloadIfOpen {
                _ = existing.model.load(fileURL)
            } else {
                existing.model.checkExternalChange()
            }
            bringWindowToFront(for: existing.model)
            return existing.model
        }
        if model.fileURL == nil && !model.isDirty {
            _ = model.load(fileURL)
            bringWindowToFront(for: model)
            return model
        }
        let opened = WindowManager.shared.openNewWindow(load: fileURL)
        bringWindowToFront(for: opened)
        return opened
    }

    private func execute(_ command: MarkWriteURLCommand, retriesLeft: Int) {
        guard let model = WindowManager.shared.activeModel else {
            if retriesLeft > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.execute(command, retriesLeft: retriesLeft - 1)
                }
            }
            return
        }

        switch command {
        case .open(let path, let line):
            let fileURL = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
            let targetModel = openOrFocusFile(fileURL, reloadIfOpen: false, fallbackModel: model)
            if let line {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    NotificationCenter.default.post(
                        name: .mwScrollEditorToLine,
                        object: targetModel,
                        userInfo: ["line": line]
                    )
                }
            }

        case .append(let text, let imagePath, let file, let source):
            let targetURL = resolveInboxURL(explicitPath: file, model: model)
            do {
                let relImagePath = try Self.importImageIfPresent(imagePath, nextTo: targetURL)
                guard relImagePath != nil || text != nil else { return }
                let formatted = Self.formatInboxBlock(text: text, imageRelativePath: relImagePath, source: source)
                // If an already-open window holds unsaved edits for targetURL, append in memory instead of wiping unsaved changes.
                let targetModel: DocumentModel
                if let existing = WindowManager.shared.controllers.first(where: { DocumentModel.sameFile($0.model.fileURL, targetURL) }),
                   existing.model.isDirty {
                    existing.model.text += formatted
                    bringWindowToFront(for: existing.model)
                    targetModel = existing.model
                } else {
                    try Self.appendText(formatted, to: targetURL)
                    targetModel = openOrFocusFile(targetURL, reloadIfOpen: true, fallbackModel: model)
                }
                let lastLine = max(1, targetModel.text.components(separatedBy: .newlines).count)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    NotificationCenter.default.post(
                        name: .mwScrollEditorToLine,
                        object: targetModel,
                        userInfo: ["line": lastLine]
                    )
                }
            } catch {
                NSLog("[MarkWrite] suite append failed: \(error.localizedDescription)")
            }

        case .focus(let enabled):
            if let enabled {
                model.focusMode = enabled
            } else {
                model.focusMode.toggle()
            }

        case .saveCard(let kind, let title, let body):
            let wsKey = model.effectiveWorkspaceURL?.path
                ?? model.fileURL?.deletingLastPathComponent().path
                ?? "__default__"
            var existing = CreatorCardStore.shared.load(workspaceKey: wsKey)
            let newCard = CreatorCard(kind: kind, title: title, body: body)
            existing.insert(newCard, at: 0)
            do {
                try CreatorCardStore.shared.save(existing, workspaceKey: wsKey)
                model.sidebarVisible = true
                model.sidebarMode = 2
                bringWindowToFront(for: model)
                model.cursorInfo = "已收入「\(kind)」资料卡：\(title)"
            } catch {
                NSLog("[MarkWrite] suite saveCard failed: \(error.localizedDescription)")
            }
        }
    }

    private func resolveInboxURL(explicitPath: String?, model: DocumentModel) -> URL {
        if let explicitPath, !explicitPath.isEmpty {
            return URL(fileURLWithPath: explicitPath)
        }
        if let ws = model.workspaceURL {
            return ws.appendingPathComponent("素材收集.md")
        }
        if let docDir = model.fileURL?.deletingLastPathComponent() {
            return docDir.appendingPathComponent("素材收集.md")
        }
        if let savedWS = Prefs.workspacePath, !savedWS.isEmpty {
            return URL(fileURLWithPath: savedWS, isDirectory: true).appendingPathComponent("素材收集.md")
        }
        let fallback = (("~/Documents/MarkWrite") as NSString).expandingTildeInPath
        return URL(fileURLWithPath: fallback, isDirectory: true).appendingPathComponent("素材收集.md")
    }

    static func importImageIfPresent(_ imagePath: String?, nextTo targetMarkdown: URL, date: Date = Date()) throws -> String? {
        guard let imagePath, !imagePath.isEmpty else { return nil }
        let srcURL = URL(fileURLWithPath: imagePath)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: srcURL.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        let allowed = Set(["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff"])
        let rawExt = srcURL.pathExtension.lowercased()
        let ext = allowed.contains(rawExt) ? rawExt : "png"
        let assetsDir = targetMarkdown.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyyMMdd-HHmmss"
        let shortID = String(UUID().uuidString.prefix(6)).lowercased()
        let fileName = "clip-\(df.string(from: date))-\(shortID).\(ext)"
        let dstURL = assetsDir.appendingPathComponent(fileName)
        try fm.copyItem(at: srcURL, to: dstURL)
        return "assets/\(fileName)"
    }

    static func formatInboxBlock(
        text: String?,
        imageRelativePath: String? = nil,
        source: String?,
        date: Date = Date()
    ) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let stamp = df.string(from: date)
        let srcLabel = (source?.isEmpty == false) ? " · 来源：\(source!)" : ""
        var parts: [String] = ["\n\n---\n\n> 摘录于 \(stamp)\(srcLabel)"]
        if let rel = imageRelativePath, !rel.isEmpty {
            parts.append("![截图素材](\(rel))")
            if let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                let quoted = trimmed
                    .components(separatedBy: .newlines)
                    .map { "> \($0)" }
                    .joined(separator: "\n")
                parts.append("> **OCR 识别文字**\n>\n\(quoted)")
            }
        } else if let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            parts.append(trimmed)
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    static func appendText(_ block: String, to fileURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: fileURL.path) {
            let raw = try Data(contentsOf: fileURL)
            if raw.isEmpty {
                let initial = "# 素材收集\n" + block
                try initial.write(to: fileURL, atomically: true, encoding: .utf8)
            } else {
                guard let existing = String(data: raw, encoding: .utf8)
                        ?? String(data: raw, encoding: .utf16)
                        ?? String(data: raw, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                let combined = existing.isEmpty ? "# 素材收集\n" + block : existing + block
                try combined.write(to: fileURL, atomically: true, encoding: .utf8)
            }
        } else {
            let initial = "# 素材收集\n" + block
            try initial.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    /// 文档保存时刷新脱敏只读快照，并在有净增字数时广播写作里程碑（不含任何正文）。
    func recordSave(model: DocumentModel, now: Date = Date()) {
        guard !DocumentModel.isAutomationRun else { return }
        let dayKey = Self.dayKey(for: now)
        if lastReportedDay != dayKey {
            lastReportedDay = dayKey
            todayAccumulatedDelta = 0
            lastSessionDeltaByDoc.removeAll()
        }

        let docKey = "\(model.instanceID.uuidString)::\(model.fileURL?.path ?? "untitled")"
        let prev = lastSessionDeltaByDoc[docKey] ?? 0
        let incremental = max(0, model.sessionDeltaWords - prev)
        lastSessionDeltaByDoc[docKey] = max(prev, model.sessionDeltaWords)
        todayAccumulatedDelta += incremental

        let workspaceName = model.workspaceURL?.lastPathComponent
            ?? model.fileURL?.deletingLastPathComponent().lastPathComponent
            ?? "MarkWrite"

        if Prefs.suiteSnapshotEnabled {
            let snap = SuiteWritingSnapshot(
                version: 1,
                updatedAt: Self.iso8601(for: now),
                today: dayKey,
                workspaceName: workspaceName,
                activeDocumentName: model.displayName,
                todayWordsDelta: todayAccumulatedDelta,
                activeDocumentWords: model.cachedWordCount,
                writingMinutes: model.writingMinutes
            )
            try? SuiteWritingSnapshot.write(snap)
        }

        if incremental >= 50 {
            DistributedNotificationCenter.default().postNotificationName(
                EventName.writingMilestone,
                object: nil,
                userInfo: [
                    "project": workspaceName,
                    "wordsDelta": incremental,
                    "totalWords": model.cachedWordCount,
                    "minutes": max(1, model.writingMinutes),
                    "source": "MarkWrite",
                ],
                deliverImmediately: true
            )
        }
    }

    /// 将当前编辑器选中文本一键收藏为 ClipStack 常用短语。
    static func sendSelectionToClipStack() {
        guard let window = NSApp.keyWindow,
              let tv = WindowManager.findTextView(in: window.contentView) else {
            NSSound.beep()
            return
        }
        let range = tv.selectedRange()
        guard range.length > 0 else {
            NSSound.beep()
            return
        }
        let selected = (tv.string as NSString).substring(with: range)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else { return }
        let group = WindowManager.shared.activeModel?.workspaceURL?.lastPathComponent ?? "MarkWrite"
        var comps = URLComponents()
        comps.scheme = "clipstack"
        comps.host = "save-snippet"
        comps.queryItems = [
            URLQueryItem(name: "text", value: String(selected.prefix(4000))),
            URLQueryItem(name: "group", value: group),
        ]
        if let url = comps.url {
            NSWorkspace.shared.open(url)
        }
    }

    /// 构造从 ClipStack 检索当前工作区素材/短语的 URL。
    static func clipStackWorkspaceSearchURL(workspaceName: String?) -> URL? {
        let trimmed = workspaceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var comps = URLComponents()
        comps.scheme = "clipstack"
        if trimmed.isEmpty {
            comps.host = "quick"
        } else {
            comps.host = "search"
            comps.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        }
        return comps.url
    }

    /// 写作时一键唤起 ClipStack 检索当前工作区素材或短语。
    static func openClipStackWorkspaceSearch() {
        let workspaceName = WindowManager.shared.activeModel?.workspaceURL?.lastPathComponent
        guard let url = clipStackWorkspaceSearchURL(workspaceName: workspaceName) else { return }
        NSWorkspace.shared.open(url)
    }

    static func isSchemeInstalled(_ scheme: String) -> Bool {
        guard let url = URL(string: "\(scheme)://") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    }

    private static func dayKey(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func iso8601(for date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}
