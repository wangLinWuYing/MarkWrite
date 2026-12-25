import Foundation

/// 用临时文件验证 4.3.1 的导出和草稿保护，不读取用户的工作区或偏好。
func checkRelease431(_ report: (Bool, String, String) -> Void) {
    func check(_ ok: Bool, _ name: String) { report(ok, name, "") }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mw431-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    do {
        let vol = root.appendingPathComponent("下卷")
        try fm.createDirectory(at: vol, withIntermediateDirectories: true)
        let original = root.appendingPathComponent("第1章.md")
        for i in 1...305 {
            let url = (i <= 300 ? root : vol).appendingPathComponent("第\(i)章.md")
            try "# 第\(i)章\n\n正文".write(to: url, atomically: true, encoding: .utf8)
        }
        let all = try EpubExporter.collectSources(root: root)
        check(all.count == 305 && all.allSatisfy { $0.issue == nil }, "EPUB：300 章后继续收录子目录")
        check(all.filter { !$0.path.contains("/") }.prefix(3).map(\.path) == ["第1章.md", "第2章.md", "第3章.md"],
              "EPUB：相对路径自然排序")
        let file = root.appendingPathComponent("书.epub")
        let result = try EpubExporter.export(root: root, output: file, selection: all).get()
        check(result.chapterCount == 305 && result.warnings.isEmpty, "EPUB：305 章无截断或误报")
        let book = try Data(contentsOf: file)
        let names = MiniZip.read(book)?.map(\.name) ?? []
        check(names.contains("OEBPS/text/chap-305.xhtml"), "EPUB：末章确实存在于压缩包")
        let old = RecoveryDraft(name: "第1章.md", originalPath: original.path, date: Date(), text: "恢复稿")
        let legacy = try JSONDecoder().decode(RecoveryDraft.self, from: JSONEncoder().encode(old))
        check(legacy.safeOriginal == nil, "恢复：4.3.0 草稿缺少版本信息时另存副本")
        var draft = old
        draft.baseline = DiskStamp.read(original)
        let decoded = try JSONDecoder().decode(RecoveryDraft.self, from: JSONEncoder().encode(draft))
        check(decoded.safeOriginal?.path == original.path, "恢复：磁盘基线写入、读回后仍可关联原文")
        let attrs = try fm.attributesOfItem(atPath: original.path)
        try "# 第1章\n\n改稿".write(to: original, atomically: true, encoding: .utf8)
        if let time = attrs[.modificationDate] { try fm.setAttributes([.modificationDate: time], ofItemAtPath: original.path) }
        check(decoded.safeOriginal == nil, "恢复：同大小、保留时间的原子替换也不能直接覆盖")
        if case .failure = EpubExporter.export(root: root, output: file, selection: all) {
            let unchanged = try Data(contentsOf: file)
            check(unchanged == book, "EPUB：清单确认后文件变化时保留旧书")
        } else { check(false, "EPUB：文件发生变化时应停止导出") }
        try fm.removeItem(at: original)
        check(decoded.safeOriginal == nil, "恢复：文件移走时按副本恢复")
        let invalid = MiniZip.Entry(name: String(repeating: "a", count: 65_536), data: Data())
        check(MiniZip.archive([invalid]).isEmpty, "ZIP：文件名过长时拒绝写出残缺包")
        let small = MiniZip.Entry(name: "f", data: Data())
        check(MiniZip.archive(Array(repeating: small, count: 65_535)).isEmpty, "ZIP：条目数超限不静默跳过")
    } catch { report(false, "4.3.1 回归检查", error.localizedDescription) }
}
