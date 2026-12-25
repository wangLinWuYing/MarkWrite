import Foundation

// MARK: - 最近文件（菜单与程序坞共用；持久化到 UserDefaults）

final class RecentFiles: ObservableObject {
    static let shared = RecentFiles()
    @Published var paths: [String] = Prefs.recentPaths

    func push(_ url: URL) {
        var list = paths.filter { $0 != url.path }
        list.insert(url.path, at: 0)
        paths = Array(list.prefix(10))
        Prefs.recentPaths = paths
    }

    func remove(_ path: String) {
        paths.removeAll { $0 == path }
        Prefs.recentPaths = paths
    }

    func clear() {
        paths = []
        Prefs.recentPaths = paths
    }

    /// 菜单里怎么称呼这个文件。
    /// 只写文件名的话，`第一卷/序.md` 和 `第二卷/序.md` 在「打开最近」里是两行一模一样的
    /// 「序.md」，点哪个全凭运气。带上上一级目录即可区分，又不至于把整条路径塞进菜单。
    static func menuTitle(for path: String) -> String {
        // 没有路径分隔符时别让 URL 拿当前目录去补：`"序.md"` 会被补成进程工作目录下的文件，
        // 菜单上就会凭空多出一段目录名。
        guard path.contains("/") else { return path }
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent().lastPathComponent
        return dir.isEmpty ? url.lastPathComponent : "\(url.lastPathComponent) — \(dir)"
    }
}
