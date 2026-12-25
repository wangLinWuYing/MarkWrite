import AppKit
import Foundation

// MARK: - 预览里的相对链接（`[下一章](第二章.md)`、`![](图/流程.png)`）
//
// 壳页把 WebKit 的基址当成 about:blank，`第二章.md` 这种相对 href 解析不出任何东西；
// PreviewView 的 navigationDelegate 只放行「带协议」与「带 # 片段」两种，
// 其余一律 `.cancel`。结果就是正文里章与章之间的链接点了完全没反应 ——
// 既不跳转、也不报错、也不打开访达，看起来像预览坏了。
//
// 这里只做纯解析（可在 --selftest 里无头钉死），真正的打开动作在 DocumentModel。

enum PreviewLink {

    enum Action: Equatable {
        /// 不用管：页内锚点、带协议的网址（都由 navigationDelegate 处理）
        case ignore
        /// 在墨写里打开（Markdown / 纯文本：同目录的下一章最典型）
        case openDocument(URL)
        /// 交给系统（图片、PDF、压缩包……）
        case openExternally(URL)
        /// 指向的文件不存在：要说出来，静默失败最像「软件坏了」
        case missing(URL)
        /// 相对路径但没有可解析的目录（还没保存过的新稿）
        case needsSavedDocument
    }

    /// href → 动作。`docDir` 是当前文档所在目录（空白文档为 nil）。
    static func resolve(href: String, docDir: URL?) -> Action {
        let raw = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return .ignore }
        // 页内锚点：交给 navigationDelegate 做 fragment 跳转
        if raw.hasPrefix("#") { return .ignore }

        let lower = raw.lowercased()
        // 带协议的（http/https/mailto/…）一律交给 navigationDelegate。
        // `file:` / `javascript:` 根本到不了这里：渲染器的 sanitizeURL 会把它们原样留成文本，
        // 页面上压根没有可点的 <a>。
        if schemePrefix(lower) != nil { return .ignore }
        // 协议相对地址（`//cdn.example.com/a.png`）没有协议前缀，却也不是本地路径。
        // 当成路径去拼会得到「/cdn.example.com/a.png 不存在」，提示牛头不对马嘴；
        // WebKit 那边以 about:blank 为基址也解析不出 http(s)。按 https 补全交给系统，
        // 与浏览器在 https 页面上的做法一致。
        if raw.hasPrefix("//") {
            guard let remoteURL = URL(string: "https:" + raw) else { return .ignore }
            return .openExternally(remoteURL)
        }

        var path = raw
        // 去掉 `?查询` 与 `#片段`：`第二章.md#小节` 主要意图是打开第二章
        if let cut = path.firstIndex(where: { $0 == "#" || $0 == "?" }) {
            path = String(path[path.startIndex..<cut])
        }
        // 中文 / 空格文件名在 Markdown 里常写成百分号编码
        path = path.removingPercentEncoding ?? path
        guard !path.isEmpty else { return .ignore }

        let url: URL
        if path.hasPrefix("~/") {
            url = URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL
        } else if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path).standardizedFileURL
        } else {
            guard let docDir else { return .needsSavedDocument }
            url = docDir.appendingPathComponent(path).standardizedFileURL
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .missing(url)
        }
        if isDir.boolValue { return .openExternally(url) }
        let ext = url.pathExtension.lowercased()
        return DocumentModel.workspaceTextExts.contains(ext) ? .openDocument(url) : .openExternally(url)
    }

    /// `https:` 这样的协议前缀；没有协议（含 Windows 盘符式的 `C:` 单字符）时返回 nil
    private static func schemePrefix(_ lower: String) -> String? {
        guard let colon = lower.firstIndex(of: ":") else { return nil }
        let head = lower[lower.startIndex..<colon]
        guard head.count > 1 else { return nil }
        guard head.first?.isLetter == true else { return nil }
        guard head.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) else { return nil }
        return String(head)
    }
}
