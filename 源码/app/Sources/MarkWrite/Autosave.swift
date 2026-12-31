import CryptoKit
import Foundation

// MARK: - 自动保存草稿与崩溃恢复
// 脏文档经防抖后写入 Application Support/墨写/Autosave/<uuid>.json；
// 正常保存 / 放弃 / 关闭时清理；启动时若存在草稿则提示恢复。

struct RecoveryDraft: Codable {
    var name: String
    var originalPath: String?
    var date: Date
    var text: String
    var baseline: DiskStamp? = nil

    // 旧版草稿没有基线，或原文件已被替换时，按副本恢复，避免把别人的新稿覆盖。
    var safeOriginal: URL? {
        guard let path = originalPath, let baseline else { return nil }
        let url = URL(fileURLWithPath: path)
        return DiskStamp.read(url) == baseline ? url : nil
    }
}

final class Autosave {
    static let shared = Autosave()

    private let dir: URL
    /// 落盘与删除必须排在**同一条串行队列**上。
    /// 以前写草稿是丢给 global 队列、删除却在主线程直接删：刚按 ⌘S（清草稿）之后，
    /// 更早排队的那次自动保存才落地，又把草稿写回来了 —— 下次启动就会提示恢复一份
    /// 其实已经保存好的旧稿，点「恢复」还会用旧内容覆盖新存的文件。
    private let ioQueue = DispatchQueue(label: "mw.autosave", qos: .utility)

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        dir = base.appendingPathComponent("墨写/Autosave", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func fileURL(for id: UUID) -> URL {
        dir.appendingPathComponent(id.uuidString + ".json")
    }

    /// 每份草稿的写入代计数。clear() 之后，之前排队的那次写入必须认出自己已经过期。
    /// 只靠「同一条串行队列」还不够：队列保证的是执行顺序，而 clear 时若那次写入
    /// **已经进了队列但还没执行**，它照样会在删除之后落地，草稿又冒回来。
    private let stateLock = NSLock()
    private var writeGeneration: [UUID: Int] = [:]

    func save(model: DocumentModel) {
        // 必须在调用线程（主线程）里把快照取完：文档模型是 @MainActor 语义的，
        // 以前在后台队列里读 model.text / model.isDirty，既可能读到半新半旧的文本，也会被并发检查带走。
        guard Prefs.autosaveEnabled, model.isDirty else { return }
        let id = model.instanceID
        let draft = RecoveryDraft(
            name: model.displayName,
            originalPath: model.fileURL?.path,
            date: Date(),
            text: model.text,
            baseline: model.diskStamp
        )
        stateLock.lock()
        let generation = (writeGeneration[id] ?? 0) + 1
        writeGeneration[id] = generation
        stateLock.unlock()
        let dest = model.recoveryFile ?? fileURL(for: id)
        ioQueue.async { [weak self, weak model] in
            guard let self else { return }
            self.stateLock.lock()
            let current = self.writeGeneration[id] ?? 0
            self.stateLock.unlock()
            // 排队期间已经保存 / 换了文档：这份快照是对旧内容的，写下去等于复活一份旧稿
            guard current == generation else { return }
            let message: String?
            do {
                try FileManager.default.createDirectory(
                    at: dest.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try JSONEncoder().encode(draft)
                try data.write(to: dest, options: .atomic)
                message = nil
            } catch { message = error.localizedDescription }
            DispatchQueue.main.async { [weak model] in
                self.stateLock.lock()
                let valid = self.writeGeneration[id] == generation
                self.stateLock.unlock()
                if valid { model?.autosaveError = message }
            }
        }
    }

    func clear(for id: UUID, recoveryFile: URL? = nil) {
        stateLock.lock()
        writeGeneration[id, default: 0] += 1
        stateLock.unlock()
        let target = recoveryFile ?? fileURL(for: id)
        // 串行队列异步删除：writeGeneration 已同步递增作废排队写入，串行顺序保证先于它进队的写入先完成再删，不阻塞主线程 ⌘S
        ioQueue.async {
            try? FileManager.default.removeItem(at: target)
        }
    }

    func clearAll() {
        // 连同在途写入一起作废：设置里关掉自动保存时，排着队的快照不能再把草稿写回来
        stateLock.lock()
        // 先取一份 key 的快照再改字典：直接遍历 writeGeneration.keys 的同时写同一个字典，
        // 是标准的「集合在枚举中被修改」，长跑必崩。
        for key in Array(writeGeneration.keys) { writeGeneration[key, default: 0] += 1 }
        stateLock.unlock()
        ioQueue.sync {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension == "json" {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
    }

    /// 启动时枚举可恢复的草稿。
    /// 除了「能解码」，还要把已经没有意义的草稿剔掉：正常保存过、关窗、或在别的窗口里
    /// 已经存盘之后，草稿内容与磁盘上的文件一模一样 —— 这时再弹「要恢复这份草稿吗」，
    /// 用户点了「恢复」只会得到一份被标成「未保存」的同名文件，白白吓一跳。
    func pendingDrafts() -> [(url: URL, draft: RecoveryDraft)] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [(url: URL, draft: RecoveryDraft)] = []
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f),
                  let draft = try? JSONDecoder().decode(RecoveryDraft.self, from: data) else {
                // 读取失败可能是临时权限或版本问题，保留原始文件以便人工恢复。
                continue
            }
            if Self.isRedundant(draft) {
                try? FileManager.default.removeItem(at: f)
                continue
            }
            out.append((f, draft))
        }
        return out
    }

    /// 草稿是否已经没有必要恢复（纯逻辑，可无头自检）
    static func isRedundant(_ draft: RecoveryDraft) -> Bool {
        guard let path = draft.originalPath, !path.isEmpty else { return false }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return false }
        // 用打开文件那套解码（GB18030 / BOM …）比内容；解不出来就当不可判断，保留草稿
        guard let onDisk = DocumentModel.decodeText(data) else { return false }
        // 行尾差异不该让草稿「看起来还有救」：统一成 \n 再比
        func norm(_ s: String) -> String {
            s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        return norm(onDisk) == norm(draft.text)
    }

    func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - 章节时光机（零 Git 门槛的本地版本快照，按文档保留最近 20 份）

struct ChapterSnapshotEntry: Codable, Equatable {
    let id: String
    let fileName: String
    let title: String
    let label: String
    let wordCount: Int
    let createdAt: TimeInterval

    var shortTime: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm:ss"
        return fmt.string(from: Date(timeIntervalSince1970: createdAt))
    }
}

final class ChapterSnapshotStore {
    static let shared = ChapterSnapshotStore()
    let baseDirectory: URL
    let maxPerDocument: Int

    init(baseDirectory: URL? = nil, maxPerDocument: Int = 20) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.baseDirectory = appSup.appendingPathComponent("墨写/Snapshots", isDirectory: true)
        }
        self.maxPerDocument = max(1, maxPerDocument)
    }

    private func bucketDir(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return baseDirectory.appendingPathComponent(hex, isDirectory: true)
    }

    func save(text: String, key: String, title: String, label: String = "手动快照") throws -> ChapterSnapshotEntry {
        let dir = bucketDir(for: key)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date().timeIntervalSince1970
        let id = "\(Int(now * 1000))-\(UUID().uuidString.prefix(6))"
        let contentName = "\(id).md"
        let metaName = "\(id).json"
        let entry = ChapterSnapshotEntry(
            id: id,
            fileName: contentName,
            title: title,
            label: label,
            wordCount: MarkdownRenderer.wordCount(text),
            createdAt: now
        )
        try Data(text.utf8).write(to: dir.appendingPathComponent(contentName), options: .atomic)
        let meta = try JSONEncoder().encode(entry)
        try meta.write(to: dir.appendingPathComponent(metaName), options: .atomic)
        prune(in: dir)
        return entry
    }

    func list(key: String) -> [ChapterSnapshotEntry] {
        let dir = bucketDir(for: key)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        let decoder = JSONDecoder()
        var entries: [ChapterSnapshotEntry] = []
        for f in files where f.pathExtension == "json" {
            if let data = try? Data(contentsOf: f),
               let entry = try? decoder.decode(ChapterSnapshotEntry.self, from: data) {
                entries.append(entry)
            }
        }
        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    func loadContent(_ entry: ChapterSnapshotEntry) -> String? {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            let file = dir.appendingPathComponent(entry.fileName)
            if FileManager.default.fileExists(atPath: file.path),
               let data = try? Data(contentsOf: file) {
                return String(data: data, encoding: .utf8)
            }
        }
        return nil
    }

    private func prune(in dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let decoder = JSONDecoder()
        let metas: [(URL, ChapterSnapshotEntry)] = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let entry = try? decoder.decode(ChapterSnapshotEntry.self, from: data) else { return nil }
                return (url, entry)
            }
            .sorted { $0.1.createdAt > $1.1.createdAt }
        guard metas.count > maxPerDocument else { return }
        for (metaURL, entry) in metas.dropFirst(maxPerDocument) {
            try? FileManager.default.removeItem(at: metaURL)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(entry.fileName))
        }
    }
}

// MARK: - 创作者资料卡（人物卡 / 设定卡 / 灵感便利贴，按工作区本地持久化，不污染书稿目录）

struct CreatorCard: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var kind: String   // "人物" | "设定" | "灵感"
    var title: String
    var body: String
    var updatedAt: TimeInterval = Date().timeIntervalSince1970
}

final class CreatorCardStore {
    static let shared = CreatorCardStore()
    private let baseDirectory: URL

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent("墨写/CreatorCards", isDirectory: true)
        }
    }

    private func fileURL(for workspaceKey: String) -> URL {
        let digest = SHA256.hash(data: Data(workspaceKey.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return baseDirectory.appendingPathComponent("\(digest).json")
    }

    func load(workspaceKey: String) -> [CreatorCard] {
        let url = fileURL(for: workspaceKey)
        guard let data = try? Data(contentsOf: url),
              let cards = try? JSONDecoder().decode([CreatorCard].self, from: data) else {
            return []
        }
        return cards.sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ cards: [CreatorCard], workspaceKey: String) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(cards)
        try data.write(to: fileURL(for: workspaceKey), options: .atomic)
    }
}

// MARK: - 中文成稿体检（混排空格 / 引号统一 / 异常标点 / 段首重复 / 人物名一致性校对）

struct ManuscriptHealthIssue: Equatable {
    let category: String
    let message: String
}

enum ManuscriptHealthChecker {
    private static let cjkLatinRegex = try! NSRegularExpression(pattern: #"[\u4E00-\u9FFF][A-Za-z0-9]|[A-Za-z0-9][\u4E00-\u9FFF]"#)
    private static let dupPunctRegex = try! NSRegularExpression(pattern: #"[，。、；：]{2,}|[！？]{3,}"#)

    static func analyze(text: String, characterNames: [String] = []) -> [ManuscriptHealthIssue] {
        var issues: [ManuscriptHealthIssue] = []
        let lines = text.components(separatedBy: .newlines)

        // 1. 中英文/数字混排缺空格
        var spacingHits = 0
        var inCodeFence = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inCodeFence.toggle(); continue }
            if inCodeFence { continue }
            let ns = line as NSString
            spacingHits += cjkLatinRegex.numberOfMatches(in: line, range: NSRange(location: 0, length: ns.length))
        }
        if spacingHits > 0 {
            issues.append(ManuscriptHealthIssue(
                category: "中英文混排",
                message: "发现 \(spacingHits) 处中文与英文/数字之间缺少空格（建议加半角空格提升阅读呼吸感）。"
            ))
        }

        // 2. 引号风格混用（弯引号 vs 直引号/直角引号）
        let hasCurly = text.contains("“") || text.contains("”")
        let hasCorner = text.contains("「") || text.contains("」")
        let hasStraight = lines.contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.hasPrefix("```") && !t.hasPrefix(">") && line.contains("\"")
        }
        let quoteStyles = [hasCurly, hasCorner, hasStraight].filter { $0 }.count
        if quoteStyles >= 2 {
            issues.append(ManuscriptHealthIssue(
                category: "引号统一",
                message: "文稿中同时出现了多种引号风格（弯引号 / 直角引号「」 / 英文直引号），建议定稿前统一为一种。"
            ))
        }

        // 3. 连续异常标点
        var punctLines: [Int] = []
        inCodeFence = false
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inCodeFence.toggle(); continue }
            if inCodeFence { continue }
            let ns = line as NSString
            if dupPunctRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
                punctLines.append(idx + 1)
            }
        }
        if !punctLines.isEmpty {
            let sample = punctLines.prefix(5).map { "第 \($0) 行" }.joined(separator: "、")
            issues.append(ManuscriptHealthIssue(
                category: "标点检查",
                message: "发现 \(punctLines.count) 处连续重复标点（如 \(sample)）。"
            ))
        }

        // 4. 连续段首词重复（连续 3 段以上以相同 2 字开头）
        var prevPrefix = ""
        var runCount = 0
        var repeatedStarts: [String] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.count >= 4, !t.hasPrefix("#"), !t.hasPrefix("-"), !t.hasPrefix(">"), !t.hasPrefix("```") else {
                prevPrefix = ""; runCount = 0; continue
            }
            let prefix = String(t.prefix(2))
            if prefix == prevPrefix {
                runCount += 1
                if runCount == 3 && !repeatedStarts.contains(prefix) {
                    repeatedStarts.append(prefix)
                }
            } else {
                prevPrefix = prefix
                runCount = 1
            }
        }
        if !repeatedStarts.isEmpty {
            issues.append(ManuscriptHealthIssue(
                category: "段落节奏",
                message: "存在连续 3 段以上以「\(repeatedStarts.joined(separator: " / "))」开头，可适当变换句式。"
            ))
        }

        // 5. 对照人物资料卡检查疑似写错字的人名（同姓、等长、仅 1 字不同）
        let cleanNames = Set(characterNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 && $0.count <= 4 })
        if !cleanNames.isEmpty {
            var suspectHits: [String] = []
            for name in cleanNames.sorted() {
                let chars = Array(name)
                guard let surname = chars.first else { continue }
                let len = chars.count
                for (lineIdx, line) in lines.enumerated() {
                    let lineChars = Array(line)
                    guard lineChars.count >= len else { continue }
                    for i in 0...(lineChars.count - len) where lineChars[i] == surname {
                        let slice = Array(lineChars[i..<(i + len)])
                        guard slice.allSatisfy({ isCJK($0) }) else { continue }
                        let candidate = String(slice)
                        guard candidate != name, !cleanNames.contains(candidate) else { continue }
                        let diff = zip(chars, slice).filter { $0 != $1 }.count
                        if diff == 1 {
                            let hit = "第 \(lineIdx + 1) 行「\(candidate)」（疑似「\(name)」）"
                            if !suspectHits.contains(hit) { suspectHits.append(hit) }
                        }
                    }
                }
            }
            if !suspectHits.isEmpty {
                issues.append(ManuscriptHealthIssue(
                    category: "人物名校对",
                    message: "对照人物资料卡发现疑似笔误：\(suspectHits.prefix(5).joined(separator: "；"))。"
                ))
            }
        }

        return issues
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    static func formatReport(title: String, wordCount: Int, issues: [ManuscriptHealthIssue]) -> String {
        if issues.isEmpty {
            return "《\(title)》（共 \(wordCount) 字）成稿体检通过，未发现常见混排、标点或人名笔误问题。"
        }
        let body = issues.enumerated().map { "\($0.offset + 1). 【\($0.element.category)】\($0.element.message)" }.joined(separator: "\n")
        return "《\(title)》成稿体检（共 \(wordCount) 字 · \(issues.count) 项建议）\n\n\(body)"
    }

    enum QuoteStyle {
        case curly   // “”
        case corner  // 「」
    }

    /// 纯本地一键自动规范化：跳过围栏代码块与行内代码/URL，补全中英文混排空格、统一引号风格并收敛连续重复标点。
    static func autoFix(text: String, quoteStyle: QuoteStyle = .curly) -> String {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var inFence = false
        let cjkToLat = try! NSRegularExpression(pattern: #"([\u4E00-\u9FFF])([A-Za-z0-9])"#)
        let latToCjk = try! NSRegularExpression(pattern: #"([A-Za-z0-9])([\u4E00-\u9FFF])"#)
        let dupComma = try! NSRegularExpression(pattern: #"，{2,}"#)
        let dupPeriod = try! NSRegularExpression(pattern: #"。{2,}"#)
        let dupBang = try! NSRegularExpression(pattern: #"！{3,}"#)
        let dupQuest = try! NSRegularExpression(pattern: #"？{3,}"#)
        let urlOrCode = try! NSRegularExpression(pattern: #"`[^`]+`|https?://[^\s\)\]>]+"#)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                out.append(line)
                continue
            }
            if inFence {
                out.append(line)
                continue
            }
            // 保护行内代码与 URL 不被空格规则误伤
            var placeholders: [(String, String)] = []
            var working = line
            let matches = urlOrCode.matches(in: working, range: NSRange(location: 0, length: (working as NSString).length)).reversed()
            for (i, m) in matches.enumerated() {
                if let r = Range(m.range, in: working) {
                    let token = "\u{E000}P\(i)\u{E001}"
                    placeholders.append((token, String(working[r])))
                    working.replaceSubrange(r, with: token)
                }
            }

            let nsRange = { (s: String) in NSRange(location: 0, length: (s as NSString).length) }
            working = cjkToLat.stringByReplacingMatches(in: working, range: nsRange(working), withTemplate: "$1 $2")
            working = latToCjk.stringByReplacingMatches(in: working, range: nsRange(working), withTemplate: "$1 $2")
            working = dupComma.stringByReplacingMatches(in: working, range: nsRange(working), withTemplate: "，")
            working = dupPeriod.stringByReplacingMatches(in: working, range: nsRange(working), withTemplate: "。")
            working = dupBang.stringByReplacingMatches(in: working, range: nsRange(working), withTemplate: "！")
            working = dupQuest.stringByReplacingMatches(in: working, range: nsRange(working), withTemplate: "？")

            switch quoteStyle {
            case .curly:
                working = working.replacingOccurrences(of: "「", with: "“").replacingOccurrences(of: "」", with: "”")
            case .corner:
                working = working.replacingOccurrences(of: "“", with: "「").replacingOccurrences(of: "”", with: "」")
            }

            for (token, original) in placeholders {
                working = working.replacingOccurrences(of: token, with: original)
            }
            out.append(working)
        }
        return out.joined(separator: "\n")
    }
}
