import SwiftUI
import AppKit

// MARK: - 侧栏（文件 / 大纲 双模式）

struct FileSidebarView: View {
    @ObservedObject var model: DocumentModel
    @ObservedObject private var suite = SuiteCoordinator.shared

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.sidebarMode) {
                Label("文件", systemImage: "doc.on.doc").tag(0)
                Label("大纲", systemImage: "list.bullet.indent").tag(1)
                Label("资料", systemImage: "note.text").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            if model.sidebarMode == 1 {
                outlineList
            } else if model.sidebarMode == 2 {
                CreatorCardsSidebarView(model: model)
            } else {
                filesContent
            }
        }
    }

    // MARK: 文件模式（v3.0 工作区：文件夹树 + 全文搜索）

    @State private var expandedDirs: Set<String> = []
    /// 上次「自动展开顶层目录」时的根路径。树每保存一次就会被重扫一遍
    /// （保存、切换文件、点刷新都会），如果每次新树都无条件展开顶层，
    /// 用户刚折起一个文件夹、一按 ⌘S 又自己弹开，侧栏永远收不住。
    @State private var autoExpandedRoot: String?

    @ViewBuilder
    private var filesContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text(model.effectiveWorkspaceURL?.lastPathComponent ?? "工作区")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if model.workspaceURL != nil {
                    Button { model.clearWorkspace() } label: {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help("清除工作区（回落到当前文档目录）")
                }
                Button { model.openWorkspaceFolder() } label: {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("打开工作区文件夹（⌘⇧O）")
                Button { model.refreshSidebar() } label: {
                    if model.workspaceBusy {
                        ProgressView().scaleEffect(0.5).frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11))
                    }
                }
                .buttonStyle(.borderless)
                .help("刷新")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 7)

            if let offer = suite.pendingWorkbenchFolder,
               offer.url.standardizedFileURL != model.effectiveWorkspaceURL?.standardizedFileURL {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 10.5))
                        .foregroundColor(.accentColor)
                    Text("工作台：\(offer.name)")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button("切到此目录") {
                        model.setWorkspace(offer.url)
                        suite.pendingWorkbenchFolder = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.accentColor)
                    Button {
                        suite.pendingWorkbenchFolder = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("忽略本次工作台目录提示")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.10)))
                .padding(.horizontal, 8)
                .padding(.bottom, 7)
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("搜索工作区", text: $model.workspaceSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onChange(of: model.workspaceSearchQuery) { _ in model.scheduleWorkspaceSearch() }
                if !model.workspaceSearchQuery.isEmpty {
                    Button { model.workspaceSearchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
            .padding(.horizontal, 8)
            .padding(.bottom, 7)

            Divider()

            let query = model.workspaceSearchQuery.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty {
                searchResults
            } else {
                workspaceTreeList
            }
        }
        // 挂在最外层，避免树为空时没有订阅者。
        // 第一份扫出来的树到达时没有订阅者，顶层目录就再也不会自动展开
        // （侧栏停在一排折起来的文件夹上，看起来像「工作区没打开」）。
        .onAppear { autoExpandTopLevel(model.workspaceTree) }
        .onReceive(model.$workspaceTree) { autoExpandTopLevel($0) }
    }

    /// 只在「换了根目录」时默认展开顶层：同一个根目录下的后续刷新
    /// （保存、切换文件、点刷新）不能动用户刚折起来的文件夹。
    private func autoExpandTopLevel(_ tree: [WorkspaceNode]) {
        guard !tree.isEmpty else { return }
        let root = model.effectiveWorkspaceURL?.path ?? ""
        guard autoExpandedRoot != root else { return }
        autoExpandedRoot = root
        for n in tree where n.isDir { expandedDirs.insert(n.url.path) }
    }

    // DisclosureGroup 在原生表格构建行时展开会重入 NSTableView delegate。
    // 普通滚动容器按需创建可见行，不在表格回调里改动层级。
    private func sidebarRows<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3, content: rows)
                .padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 工作区树

    @ViewBuilder
    private var workspaceTreeList: some View {
        if model.workspaceTree.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 22))
                    .foregroundColor(.secondary)
                Text(model.effectiveWorkspaceURL == nil
                     ? "尚未打开文件"
                     : (model.workspaceMissing
                        ? "工作区文件夹已不在原处（被改名、移走，或外接盘没挂载）"
                        : "目录中没有 Markdown / 文本文件"))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                HStack {
                    Button("打开文件…") { model.openDocument() }
                        .controlSize(.small)
                    Button("打开工作区…") { model.openWorkspaceFolder() }
                        .controlSize(.small)
                }
                Button("体验新手示例文稿") { model.loadStarterSampleDocument() }
                    .controlSize(.small)
                    .buttonStyle(.link)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            sidebarRows {
                // 超过 2000 项时只显示了一部分：不说出来的话，用户翻遍侧栏找不到
                // 某个文件，只会以为墨写把稿子弄丢了。
                if model.treeTruncated {
                    Text("目录超过 2000 项，仅显示一部分")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                ForEach(model.workspaceTree) { node in
                    WorkspaceNodeRow(node: node, model: model, expandedDirs: $expandedDirs)
                }
            }
        }
    }

    // MARK: 搜索结果

    /// 列表里这批结果是不是「上一个关键词」留下的。
    /// 用户每敲一个字都会重排一次检索（防抖 0.25 秒），期间列表里仍是旧结果；
    /// 以前没有任何提示，看起来像「搜索没反应 / 搜到的位置点进去不对」。
    /// 抽成纯函数，纯粹是为了让 `--selftest` 能钉住它：
    /// 判断写反了要么永远显示「正在搜索」、要么永远显示旧结果，两种都很难靠肉眼发现。
    ///
    /// 第一次开始搜（`resultFor` 还是空的）也算过期：防抖那 250 毫秒里
    /// 若判成「结果还算数」，侧栏会先闪一下「无结果」，然后才变成正在搜索。
    static func resultsAreStale(typed: String, resultFor: String) -> Bool {
        let t = typed.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        return t != resultFor
    }

    private var resultsAreStale: Bool {
        Self.resultsAreStale(typed: model.workspaceSearchQuery, resultFor: model.searchResultQuery)
    }

    @ViewBuilder
    private var searchResults: some View {
        if model.effectiveWorkspaceURL == nil {
            VStack(spacing: 8) {
                Spacer()
                Text("请先打开工作区或保存当前文档")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if model.searchSearching || resultsAreStale {
            VStack(spacing: 8) {
                Spacer()
                ProgressView().controlSize(.small)
                Text("正在搜索…").font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if model.workspaceMissing {
            // 根目录不在了：检索必然是零命中。说「无结果」等于告诉用户
            // 「稿子里确实没有这个词」，而真实原因是根本没搜到任何文件。
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "externaldrive.badge.questionmark")
                    .font(.system(size: 20))
                    .foregroundColor(.secondary)
                Text("工作区文件夹已不在原处，无法搜索")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if model.workspaceSearchResults.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "questionmark.folder")
                    .font(.system(size: 20))
                    .foregroundColor(.secondary)
                Text("无结果").font(.system(size: 12)).foregroundColor(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            sidebarRows {
                Section {
                    ForEach(model.workspaceSearchResults) { hit in
                        hitRow(hit)
                    }
                } header: {
                    // 被上限截断时要说出来：否则用户会以为后面几章里真的一次都没出现
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.searchTruncated
                             ? "\(model.workspaceSearchResults.count) 个结果（已达上限，仅显示一部分）"
                             : "\(model.workspaceSearchResults.count) 个结果")
                        // 超过 2 MB 的稿子不参与检索；不说出来的话，用户会以为里面真的没有这个词
                        if model.searchSkippedFiles > 0 {
                            Text("另有 \(model.searchSkippedFiles) 个文件超过 2 MB，未参与检索")
                                .foregroundColor(.secondary)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                }
            }
        }
    }

    @ViewBuilder
    private func hitRow(_ hit: WorkspaceSearchHit) -> some View {
        let current = model.canonicalFilePath != nil && hit.canonicalPath == model.canonicalFilePath
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: current ? "doc.text.fill" : "doc.text")
                    .font(.system(size: 11))
                    .foregroundColor(current ? Color.accentColor : .secondary)
                Text(hit.relPath)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(hit.url.path)
                Text("L\(hit.line)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
            }
            Text(hit.excerpt.isEmpty ? "（空行）" : hit.excerpt)
                .font(.system(size: 11))
                .foregroundColor(.primary.opacity(0.75))
                .lineLimit(2)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 5)
        .contentShape(Rectangle())
        .onTapGesture { model.openSearchHit(hit) }
        .contextMenu {
            Button("在新窗口中打开") { WindowManager.shared.openNewWindow(load: hit.url) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([hit.url]) }
        }
    }

    @ViewBuilder
    private func fileRow(_ file: SidebarFile, canonicalPath: String? = nil) -> some View {
        let current = model.canonicalFilePath != nil && (canonicalPath ?? file.url.resolvingSymlinksInPath().standardizedFileURL.path) == model.canonicalFilePath
        HStack(spacing: 6) {
            Image(systemName: current ? "doc.text.fill" : "doc.text")
                .font(.system(size: 12))
                .foregroundColor(current ? Color.accentColor : Color.secondary)
            Text(file.name)
                .font(.system(size: 12, weight: current ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if current && model.isDirty {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 5)
        .contentShape(Rectangle())
        .onTapGesture { model.openSidebarFile(file.url) }
        .background(current ? Color.accentColor.opacity(0.12) : Color.clear)
        .contextMenu {
            Button("在新窗口中打开") { WindowManager.shared.openNewWindow(load: file.url) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Divider()
            Button("刷新列表") { model.refreshSidebar() }
        }
    }

    // MARK: 大纲模式

    @ViewBuilder
    private var outlineList: some View {
        if model.outline.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "list.bullet.indent")
                    .font(.system(size: 22))
                    .foregroundColor(.secondary)
                Text("暂无标题")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("用 # 开头写作标题，会出现在这里")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            sidebarRows {
                ForEach(model.outline) { entry in
                    outlineRow(entry)
                }
            }
        }
    }

    @ViewBuilder
    private func outlineRow(_ entry: OutlineEntry) -> some View {
        let active = entry.id == model.activeOutlineID
        HStack(spacing: 6) {
            if entry.level <= 2 {
                Image(systemName: "number")
                    .font(.system(size: 10))
                    .foregroundColor(active ? Color.accentColor : Color.secondary)
            }
            Text(entry.text)
                .font(.system(size: entry.level <= 1 ? 12.5 : 12, weight: active || entry.level <= 1 ? .semibold : .regular))
                .foregroundColor(active ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
        }
        .padding(.leading, CGFloat((entry.level - 1) * 14))
        .padding(.vertical, 4)
        .padding(.horizontal, 5)
        .contentShape(Rectangle())
        .onTapGesture {
            model.navigate(toLine: entry.line)
            // 点完大纲项之后键盘焦点还停在侧栏上：接着打字没有落点，得先用鼠标点一下正文。
            // 只在前台窗口里夺焦点，别把另一个窗口的编辑器设成第一响应者。
            model.focusEditorIfFrontmost()
        }
        .background(active ? Color.accentColor.opacity(0.10) : Color.clear)
        .help("跳转到第 \(entry.line) 行")
    }
}

private struct WorkspaceNodeRow: View {
    let node: WorkspaceNode
    @ObservedObject var model: DocumentModel
    @Binding var expandedDirs: Set<String>

    var body: some View {
        if node.isDir {
            DisclosureGroup(isExpanded: Binding(
                get: { expandedDirs.contains(node.url.path) },
                set: { on in
                    if on { expandedDirs.insert(node.url.path) } else { expandedDirs.remove(node.url.path) }
                }
            )) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(node.children) { child in
                        WorkspaceNodeRow(node: child, model: model, expandedDirs: $expandedDirs)
                    }
                }
                .padding(.leading, 12)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expandedDirs.contains(node.url.path) ? "folder.fill" : "folder")
                        .font(.system(size: 12))
                        .foregroundColor(Color.accentColor.opacity(0.8))
                    Text(node.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
        } else {
            let current = model.canonicalFilePath != nil && node.canonicalPath == model.canonicalFilePath
            HStack(spacing: 6) {
                Image(systemName: current ? "doc.text.fill" : "doc.text")
                    .font(.system(size: 12))
                    .foregroundColor(current ? Color.accentColor : .secondary)
                Text(node.name)
                    .font(.system(size: 12, weight: current ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if current && model.isDirty {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 5)
            .contentShape(Rectangle())
            .onTapGesture { model.openSidebarFile(node.url) }
            .background(current ? Color.accentColor.opacity(0.12) : Color.clear)
            .contextMenu {
                Button("在新窗口中打开") { WindowManager.shared.openNewWindow(load: node.url) }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                Divider()
                Button("刷新列表") { model.refreshSidebar() }
            }
        }
    }
}

// MARK: - 创作者资料卡侧栏（人物卡 / 设定卡 / 灵感便利贴）

private struct CreatorCardsSidebarView: View {
    @ObservedObject var model: DocumentModel
    @State private var cards: [CreatorCard] = []
    @State private var selectedKind: String = "全部"
    @State private var draftKind: String = "人物"
    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var showingComposer = false
    @State private var editingCardID: UUID? = nil

    private var workspaceKey: String {
        model.effectiveWorkspaceURL?.path ?? model.fileURL?.deletingLastPathComponent().path ?? "__default__"
    }

    private var filteredCards: [CreatorCard] {
        guard selectedKind != "全部" else { return cards }
        return cards.filter { $0.kind == selectedKind }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(["全部", "人物", "设定", "灵感"], id: \.self) { kind in
                    Button(kind) { selectedKind = kind }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: selectedKind == kind ? .semibold : .regular))
                        .foregroundColor(selectedKind == kind ? .white : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(
                                selectedKind == kind
                                    ? Color(red: 0.784, green: 0.235, blue: 0.180)
                                    : Color.secondary.opacity(0.12)
                            )
                        )
                }
                Spacer(minLength: 0)
                Button {
                    showingComposer.toggle()
                } label: {
                    Image(systemName: showingComposer ? "minus.circle" : "plus.circle")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .help("新建资料卡")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 7)

            if showingComposer {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("", selection: $draftKind) {
                        Text("人物").tag("人物")
                        Text("设定").tag("设定")
                        Text("灵感").tag("灵感")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    TextField("标题（如：林夏 / 世界观时间线）", text: $draftTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                    TextEditor(text: $draftBody)
                        .font(.system(size: 11.5))
                        .frame(height: 64)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                    HStack {
                        Spacer()
                        Button("取消") { showingComposer = false }
                            .controlSize(.small)
                        Button("保存卡片") { addCard() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .disabled(draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8)
                .background(Color.secondary.opacity(0.06))
                Divider()
            }

            if filteredCards.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "note.text")
                        .font(.system(size: 20))
                        .foregroundColor(.secondary)
                    Text("还没有资料卡")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                    Text("随手记人物小传、世界观设定与灵感碎片，只保存在本机，不污染书稿目录。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    Button("新建第一张卡片") { showingComposer = true }
                        .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredCards) { card in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(card.kind)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(Color(red: 0.784, green: 0.235, blue: 0.180))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color(red: 0.784, green: 0.235, blue: 0.180).opacity(0.11), in: Capsule())
                                    Text(card.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        model.sidebarMode = 0
                                        model.workspaceSearchQuery = card.title
                                        model.scheduleWorkspaceSearch()
                                    } label: {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 10.5))
                                    }
                                    .buttonStyle(.borderless)
                                    .help("在全书工作区中查找「\(card.title)」的所有出场位置")
                                    Button {
                                        editingCardID = card.id
                                        draftKind = card.kind
                                        draftTitle = card.title
                                        draftBody = card.body
                                        showingComposer = true
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 10.5))
                                    }
                                    .buttonStyle(.borderless)
                                    .help("编辑卡片")
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString("\(card.title)\n\(card.body)", forType: .string)
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 10.5))
                                    }
                                    .buttonStyle(.borderless)
                                    .help("复制卡片内容")
                                    Button {
                                        deleteCard(card)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help("删除卡片")
                                }
                                if !card.body.isEmpty {
                                    Text(card.body)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                        .lineLimit(4)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    .padding(8)
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: workspaceKey) { _ in reload() }
    }

    private func reload() {
        cards = CreatorCardStore.shared.load(workspaceKey: workspaceKey)
    }

    private func addCard() {
        let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let bodyText = draftBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editID = editingCardID, let idx = cards.firstIndex(where: { $0.id == editID }) {
            cards[idx].kind = draftKind
            cards[idx].title = title
            cards[idx].body = bodyText
            cards[idx].updatedAt = Date().timeIntervalSince1970
        } else {
            let card = CreatorCard(kind: draftKind, title: title, body: bodyText)
            cards.insert(card, at: 0)
        }
        try? CreatorCardStore.shared.save(cards, workspaceKey: workspaceKey)
        editingCardID = nil
        draftTitle = ""
        draftBody = ""
        showingComposer = false
    }

    private func deleteCard(_ card: CreatorCard) {
        cards.removeAll { $0.id == card.id }
        try? CreatorCardStore.shared.save(cards, workspaceKey: workspaceKey)
    }
}
