import AppKit
import SwiftUI

// MARK: - 快速打开（⇧⌘P：最近文件 + 当前目录，模糊匹配浮层）

struct QuickFile: Identifiable, Hashable {
    let url: URL
    let name: String
    let dir: String
    let nameLower: String
    let pathLower: String
    var id: String { url.path }

    init(url: URL) {
        self.url = url
        let n = url.lastPathComponent
        self.name = n
        self.dir = url.deletingLastPathComponent().lastPathComponent
        self.nameLower = n.lowercased()
        self.pathLower = url.path.lowercased()
    }
}

final class QuickOpenController: NSObject, ObservableObject {
    static let shared = QuickOpenController()

    @Published var query: String = "" {
        didSet {
            selected = 0
            recomputeFiltered()
        }
    }
    @Published var selected: Int = 0
    @Published private(set) var files: [QuickFile] = [] {
        didSet { recomputeFiltered() }
    }
    @Published private(set) var filtered: [QuickFile] = []

    private var panel: NSPanel?
    private var monitor: Any?
    private weak var model: DocumentModel?
    /// 打开面板时所属的窗口：面板是浮动的，用户可能中途切窗口
    private weak var ownerWindow: NSWindow?

    private func recomputeFiltered() {
        let q = query.lowercased()
        guard !q.isEmpty else {
            filtered = files
            return
        }
        filtered = files.filter { fuzzyMatchLower($0.nameLower, queryLower: q) || fuzzyMatchLower($0.pathLower, queryLower: q) }
    }

    private func fuzzyMatchLower(_ target: String, queryLower: String) -> Bool {
        var idx = target.startIndex
        for ch in queryLower {
            guard let f = target[idx...].firstIndex(of: ch) else { return false }
            idx = target.index(after: f)
        }
        return true
    }

    private func availableFiles(in model: DocumentModel) -> [QuickFile] {
        var out: [QuickFile] = []
        // 去重按「真实路径」：最近文件里记的是打开时那条路径，目录扫描给出的是另一条，
        // 同一份稿子经符号链接出现两次时会在面板里列成两行，选中哪一行都一样。
        var seen = Set<String>()
        func add(_ u: URL) {
            let real = u.resolvingSymlinksInPath().standardizedFileURL.path
            guard seen.insert(real).inserted else { return }
            out.append(QuickFile(url: u))
        }

        for p in RecentFiles.shared.paths {
            let u = URL(fileURLWithPath: p)
            if FileManager.default.fileExists(atPath: u.path) { add(u) }
        }

        if let dir = model.fileURL?.deletingLastPathComponent(),
           let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for u in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
            where DocumentModel.workspaceTextExts.contains(u.pathExtension.lowercased()) {
                add(u)
            }
        }

        // 工作区里的稿子：以前只收「当前文件所在目录」这一层，
        // 打开的是 /书/序章.md 时，写了 ⇧⌘P 也只能看到序章旁边那几个文件，
        // 正文全在 chapters/ 子目录里 —— 面板上明明写着「搜索文件」，却搜不到。
        // 树是模型早就扫好的，这里只是摊平，不额外读盘。
        if model.effectiveWorkspaceURL != nil {
            flatten(model.workspaceTree, into: add)
        }
        return out
    }

    private func flatten(_ nodes: [WorkspaceNode], into add: (URL) -> Void) {
        for n in nodes {
            if n.isDir { flatten(n.children, into: add) } else { add(n.url) }
        }
    }

    func toggle(in model: DocumentModel) {
        // 面板是全局单例：如果它属于另一个窗口，先关掉再给当前窗口开一个，
        // 否则在 B 窗口按 ⇧⌘P 只会把 A 的面板关掉，看起来像「⇧⌘P 没反应」。
        if panel?.isVisible == true {
            // 面板自己是可成关键窗口的，所以它在的时候 NSApp.keyWindow 就是面板本身，
            // 拿它和 ownerWindow 比永远不相等 —— 于是再按一次 ⇧⌘P 会「关掉又立刻打开」，
            // 搜索词被清空、看起来像没反应。这里改成按「是哪个文档」判断。
            let sameOwner = (self.model === model)
            close()
            if !sameOwner { show(in: model) }
            return
        }
        show(in: model)
    }

    /// borderless 面板默认不可成为 key window（⇧⌘P 面板打不了字的根因）
    private final class KeyablePanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    func show(in model: DocumentModel) {
        self.model = model
        self.ownerWindow = WindowManager.shared.controller(for: model)?.window ?? NSApp.keyWindow
        files = availableFiles(in: model)
        query = ""
        selected = 0

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 360),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = true

        let hosting = NSHostingView(rootView: QuickOpenView(controller: self))
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel
        installMonitor()
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        ownerWindow = nil
        model = nil
        removeMonitor()
    }

    deinit { removeMonitor() }

    /// 面板是否开着（⌘F 之类要回到正文的快捷键据此先收面板）
    var isVisible: Bool { panel?.isVisible == true }

    func confirm(at index: Int) {
        guard index >= 0, index < filtered.count else { return }
        let file = filtered[index]
        // 面板可能是在别的窗口打开的：以面板打开时的模型为准，但那个文档窗口
        // 已经关掉时不要再把文件装进看不见的窗口里。
        // 注意面板自己会成为 key window，不能拿 keyWindow 去比「还是同一个窗口」。
        if let owner = ownerWindow, !owner.isVisible, !owner.isMiniaturized { close(); return }
        guard let m = model else { close(); return }
        // 选中的就是当前这篇：直接收面板，不重新读盘。
        // 以前会走 load()，光标跳回开头、撤销栈清空 —— 用户只是想关掉面板，
        // 稿子却被「重打开」了一次；没有未保存改动时内容看着一样，所以一直没人发现。
        // （有未保存改动时会先弹「要保存吗」，那一步同样不该发生，这里一并挡掉。）
        if DocumentModel.sameFile(file.url, m.fileURL) { close(); return }
        // 确认框是模态的，关掉之后 DocumentModel 会把焦点还给文档编辑器 ——
        // 面板虽然还浮在上面，搜索框却打不进字了（要继续输入只能重新按 ⇧⌘P）。
        // 这里先记下确认框弹出来之前面板里的第一响应者，取消后就原样还回去。
        let previousResponder = panel?.firstResponder
        guard m.confirmDiscard() else {
            refocusPanel(restoring: previousResponder)
            return
        }
        // 「不保存」由 load 在读取成功后兑现：文件读不进来时文档还得保持脏的。
        // 读失败（编码不支持 / 权限 / 刚被删）时**别关面板**：错误框已经说明原因，
        // 面板留着重选一个就行。以前无条件 close()，用户点了个打不开的文件，
        // 面板消失、编辑器还是原来那篇，看起来像「⇧⌘P 选了没反应」。
        if m.load(file.url) {
            close()
        } else {
            DispatchQueue.main.async { self.refocusPanel(restoring: previousResponder) }
        }
    }

    /// 模态确认框关掉之后把面板重新拿回键盘（见 confirm 里的说明）。
    private func refocusPanel(restoring previous: NSResponder?) {
        guard let panel, panel.isVisible else { return }
        panel.makeKey()
        // 优先把确认框弹出前的那一个第一响应者还回去（通常就是搜索框的 field editor）；
        // 它已经不在了（面板被重建过）就退到面板本体 —— 此时 ↑/↓/Enter/Esc 仍由
        // 本地键盘监视器处理，键盘不会「死在上面」。
        if let previous = previous as? NSView, previous.window === panel {
            panel.makeFirstResponder(previous)
        } else {
            panel.makeFirstResponder(panel.contentView)
        }
    }

    private func installMonitor() {
        // 面板是全局单例、close() 之后还可能再 show()：不先摘掉旧的，
        // 每开关一次就多挂一个本地监视器，事件挨个过一遍（它们都会发现面板不在了再放行，
        // 白白多一次派发；关闭状态下面板为 nil 的那些则永远摘不掉）。
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isVisible == true, event.window === self.panel else { return event }
            // 本地监视器跑在输入法之前：组合态下 Enter/↑/↓/Esc 必须交还给输入法，
            // 否则拼音输入法里按回车选词会直接打开文件、按 Esc 取消拼音会关掉整个面板。
            if let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            switch event.keyCode {
            case 125: // 下
                if selected < filtered.count - 1 { selected += 1 }
                return nil
            case 126: // 上
                if selected > 0 { selected -= 1 }
                return nil
            case 36: // 回车
                confirm(at: selected)
                return nil
            case 53: // Esc
                close()
                return nil
            default:
                return event
            }
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: - 浮层界面

struct QuickOpenView: View {
    @ObservedObject var controller: QuickOpenController
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("搜索文件（最近 + 当前目录）…", text: $controller.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($searchFocused)
            }
            .padding(12)
            .onAppear {
                DispatchQueue.main.async { searchFocused = true }
            }
            Divider()
            if controller.files.isEmpty {
                // 列表整个是空的（最近列表被清空、当前文档还没存过）：说清楚怎么开始。
                // 以前这里显示「无匹配文件」，可用户一个字都还没输，看着像面板坏了。
                VStack(spacing: 8) {
                    Text("还没有可选的最近文件")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                    Text("先保存一下当前文档，或从「打开最近」里选一个")
                        .font(.system(size: 11))
                        .foregroundColor(Color.secondary.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if controller.filtered.isEmpty {
                VStack(spacing: 8) {
                    Text("无匹配文件")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 用 ↓ 走过一屏后必须跟着滚动：以前选中项跑到列表外，用户看不见自己选的是哪个
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(controller.filtered.enumerated()), id: \.offset) { idx, file in
                            let active = idx == controller.selected
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 12))
                                    .foregroundColor(active ? Color.accentColor : Color.secondary)
                                Text(file.name)
                                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                                    .lineLimit(1)
                                Spacer()
                                if !file.dir.isEmpty {
                                    Text(file.dir)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .id(idx)
                            .onTapGesture { controller.confirm(at: idx) }
                            .listRowBackground(active ? Color.accentColor.opacity(0.12) : Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onChange(of: controller.selected) { value in
                        withAnimation(.easeOut(duration: 0.08)) {
                            proxy.scrollTo(value, anchor: .center)
                        }
                    }
                    .onChange(of: controller.query) { _ in
                        // 查询变了列表整体重排，回到顶部第一项
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
            }
        }
        .frame(width: 580, height: 360)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
    }
}
