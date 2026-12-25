import Foundation

// MARK: - 磁盘戳（外部修改检测）
//
// 编辑器打开一篇稿子之后，文件完全可能在别处被改动：网盘 / 同步盘（iCloud、坚果云、Dropbox）
// 把另一台机器的版本推下来、git 切了分支、或者干脆是另一个编辑器存了一遍。
// 以前墨写完全不看磁盘：⌘S 直接整篇覆写，对方那一版连提示都没有就没了；
// 本地没有改动时也不会重新载入，屏幕上一直显示着过期内容，用户还以为那就是最新稿。
//
// 现在每次读 / 写都记一份「磁盘戳」（修改时间 + 字节数），窗口重新成为关键窗口时比对一次。

/// 文件在磁盘上的指纹。
/// 只用修改时间不够：`rsync -t` 之类会保留原时间却换了内容；
/// 只用大小也不够：把某个错字改掉，长度一模一样。
/// 两个都带上，代价仍然只是一次 stat。
struct DiskStamp: Equatable, Codable {
    let modificationDate: Date
    let size: Int
    var fileNumber: UInt64? = nil

    /// 取不到文件信息（不存在 / 无权限 / 是目录）时返回 nil
    static func read(_ url: URL) -> DiskStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              (attrs[.type] as? FileAttributeType) != .typeDirectory,
              let date = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else { return nil }
        return DiskStamp(modificationDate: date, size: size.intValue,
                         fileNumber: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value)
    }
}

/// 「磁盘上的文件是否被别的程序改过」的判定（纯逻辑，可无头自检）。
enum ExternalChange {
    enum Verdict: Equatable {
        /// 磁盘上还是我们上次读 / 写时那一版
        case unchanged
        /// 文件被删掉或移走了
        case missing
        /// 被别的程序改过
        case changed
        /// 没有记过磁盘戳（新建的空文档、从草稿恢复出来的稿子），无从比较
        case unknown
    }

    static func judge(recorded: DiskStamp?, current: DiskStamp?) -> Verdict {
        guard let recorded else { return .unknown }
        guard let current else { return .missing }
        return recorded == current ? .unchanged : .changed
    }

    /// 存盘前的判定：这一写下去会不会把别人刚改的那一版整篇盖掉？
    ///
    /// 只有 `.changed` 才拦。文件已经不在了（在访达里删掉、再按 ⌘S 重建）属于正常流程，
    /// 拦下来只会让人没法把稿子写回去；`.unknown`（新建文档）本来就没有可覆盖的版本。
    /// 抽成纯函数是为了能在无头自检里把这三个分支钉住 —— 拦错了会打断正常保存，
    /// 漏拦了就是一次静默的丢稿，两头都比「多弹一次框」严重。
    static func overwriteRisk(recorded: DiskStamp?, current: DiskStamp?) -> Bool {
        judge(recorded: recorded, current: current) == .changed
    }
}
