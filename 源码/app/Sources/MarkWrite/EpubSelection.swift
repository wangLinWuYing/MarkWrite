import Foundation
import SwiftUI
import AppKit

extension EpubExporter {
    struct Source: Identifiable {
        let url: URL
        let path: String
        let stamp: DiskStamp?
        let issue: String?
        var id: String { path }

        // 仅按完整文件名或目录名建议排除，避免误伤“第一章 人物设定”等正文。
        private static let referenceNames: Set<String> = [
            "人物设定", "人物小传", "人物关系", "角色设定", "世界观", "世界观设定", "设定",
            "创作笔记", "笔记", "写作笔记", "大纲", "剧情大纲", "伏笔记录", "灵感碎片",
            "素材", "资料", "notes", "outline", "readme"
        ]
        var reference: Bool {
            (path as NSString).deletingPathExtension.split(separator: "/").contains {
                Self.referenceNames.contains($0.lowercased())
            }
        }
    }

    struct ExportError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = DocumentModel.decodeText(data),
              !text.unicodeScalars.contains(where: { $0.value < 32 && ![9,10,13].contains($0.value) }) else {
            throw ExportError("无法解码或含无效字符")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExportError("空文件")
        }
        return text
    }

    static func collectSources(root: URL) throws -> [Source] {
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        var queue = [(base, "")]
        var result = [Source]()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        while let (dir, prefix) = queue.popLast() {
            let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles])
            for file in items where !DocumentModel.workspaceSkipDirs.contains(file.lastPathComponent) {
                let path = prefix + file.lastPathComponent
                let values = try file.resourceValues(forKeys: Set(keys))
                if values.isSymbolicLink == true {
                    result.append(Source(url: file, path: path, stamp: nil, issue: "不跟随符号链接"))
                    continue
                }
                if values.isDirectory == true { queue.append((file, path + "/")); continue }
                guard DocumentModel.workspaceTextExts.contains(file.pathExtension.lowercased()) else { continue }
                var issue: String?
                let stamp = DiskStamp.read(file)
                do {
                    guard values.isRegularFile == true, stamp != nil else { throw ExportError("无法读取常规文件") }
                    _ = try autoreleasepool { try readText(file) }
                } catch { issue = error.localizedDescription }
                result.append(Source(url: file, path: path, stamp: stamp, issue: issue))
            }
        }
        return result.sorted {
            let order = $0.path.localizedStandardCompare($1.path)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    static func validate(_ selected: [Source]) throws {
        guard !selected.isEmpty else { throw ExportError("没有可收录的章节。请检查工作区和勾选的文件。") }
        for item in selected {
            if let issue = item.issue { throw ExportError("\(item.path) · \(issue)") }
            guard let stamp = item.stamp, DiskStamp.read(item.url) == stamp else {
                throw ExportError("清单确认后文件发生变化，请重新导出。\n\(item.path)")
            }
        }
    }
}

final class EpubSelection: ObservableObject {
    let sources: [EpubExporter.Source]
    let available: Set<String>
    let suggested: Set<String>
    @Published var chosen: Set<String>
    @Published var coverTheme: EpubExporter.EpubCoverTheme = .porcelain
    @Published var author: String = Prefs.authorSignature
    init(_ sources: [EpubExporter.Source]) {
        self.sources = sources
        available = Set(sources.filter { $0.issue == nil }.map(\.id))
        suggested = Set(sources.filter { $0.issue == nil && !$0.reference }.map(\.id))
        chosen = suggested
    }
    var selection: [EpubExporter.Source] { sources.filter { chosen.contains($0.id) && $0.issue == nil } }

    func confirm(title: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "确认《\(title)》的导出清单"
        alert.informativeText = "按路径自然排序。常见设定和笔记默认不选，可以手动勾选。灰色项目无法收录。"
        let view = NSHostingView(rootView: EpubChecklist(list: self))
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 388)
        alert.accessoryView = view
        let next = alert.addButton(withTitle: "选择保存位置…")
        alert.addButton(withTitle: "取消")
        let subscription = $chosen.sink { next.isEnabled = !$0.isEmpty }
        defer { subscription.cancel() }
        return alert.runModal() == .alertFirstButtonReturn && !chosen.isEmpty
    }
}

private struct EpubChecklist: View {
    @ObservedObject var list: EpubSelection
    @State private var filter = ""
    @State private var exceptionsOnly = false

    var body: some View {
        VStack(spacing: 9) {
            HStack {
                TextField("筛选文件名或目录", text: $filter)
                Toggle("只看异常（\(list.sources.count - list.available.count)）", isOn: $exceptionsOnly)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(list.sources.filter {
                        (!exceptionsOnly || $0.issue != nil) && (filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter))
                    }) { item in
                        HStack {
                            Toggle(isOn: Binding(get: { list.chosen.contains(item.id) }, set: { on in
                                if on { list.chosen.insert(item.id) } else { list.chosen.remove(item.id) }
                            })) {
                                Text(verbatim: item.path).lineLimit(2).truncationMode(.middle)
                            }
                            .disabled(item.issue != nil)
                            Spacer()
                            if let issue = item.issue {
                                Text(issue).foregroundColor(.orange).font(.caption)
                            } else if item.reference {
                                Text("参考资料").foregroundColor(.secondary).font(.caption)
                            }
                        }.help(item.path)
                    }
                }.padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 10) {
                Text("封面色调")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Picker("", selection: $list.coverTheme) {
                    ForEach(EpubExporter.EpubCoverTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
                TextField("作者署名（可选）", text: $list.author)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("已选 \(list.chosen.count) / \(list.available.count) 章").monospacedDigit()
                Spacer()
                Button("默认选择") { list.chosen = list.suggested }
                Button("全选") { list.chosen = list.available }
                Button("清空") { list.chosen = [] }
            }
        }.frame(width: 520, height: 388)
    }
}
