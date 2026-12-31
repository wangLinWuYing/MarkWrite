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
