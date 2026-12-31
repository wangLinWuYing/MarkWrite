import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主界面（文件侧栏 / 大纲 + 编辑区 + 预览区 + 状态栏）

struct ContentView: View {
    @ObservedObject var model: DocumentModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.readingMode && !model.focusMode {
                WritingFormatBar(model: model)
                Divider()
            }
            HSplitView {
                if model.sidebarVisible {
                    FileSidebarView(model: model)
                        .frame(minWidth: 170, idealWidth: 210, maxWidth: 300, maxHeight: .infinity)
                }
                // 阅读模式不再把编辑区从视图树里摘掉：摘掉会重建 NSTextView，
                // 撤销历史、滚动位置、插入点全部丢失，退出阅读模式后 ⌘Z 就 undo 不了刚才的修改。
                // 现在只把宽度收到 0 并挡住交互，视图实例保持存活。
                EditorView(model: model)
                    .frame(minWidth: model.readingMode ? 0 : 240,
                           idealWidth: model.readingMode ? 0 : 520,
                           maxWidth: model.readingMode ? 0 : .infinity,
                           maxHeight: .infinity)
                    .opacity(model.readingMode ? 0 : 1)
                    .allowsHitTesting(!model.readingMode)
                if model.showPreview || model.readingMode {
                    PreviewView(model: model)
                        .frame(minWidth: 240, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            StatusBarView(model: model)
        }
        .background(WindowAccessor { window in
            WindowManager.shared.attach(window, model: model)
        })
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .onChange(of: model.isDirty) { _ in WindowManager.shared.refreshTitle(for: model) }
        .onChange(of: model.fileURL) { _ in
            WindowManager.shared.refreshTitle(for: model)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            if let direct = item as? URL { url = direct }
            guard let target = url else { return }
            DispatchQueue.main.async {
                let ext = target.pathExtension.lowercased()
                // 用渲染器那份白名单判断，别再维护第二份副本：
                // 以前这里写死 png/jpg/jpeg/gif/webp，拖一张 .heic 截图或 .tiff 就走到
                // openDropped，把图片当文档去「打开」，编辑器里跳出一屏二进制。
                if DocumentModel.imageExts.contains(ext) {
                    model.insertImageFile(at: target)
                } else {
                    // 走 openDropped：拖进来的是目录时只换工作区，不能顺手把文档标成「已保存」
                    model.openDropped(target)
                }
            }
        }
        return true
    }
}

// MARK: - 轻排版工具栏（无需记忆 Markdown 语法，点击即可排版，阅读/专注模式自动隐藏）

private struct WritingFormatBar: View {
    @ObservedObject var model: DocumentModel
    @Environment(\.colorScheme) private var colorScheme

    private var adaptiveVermilion: Color {
        colorScheme == .dark
            ? Color(red: 0.910, green: 0.420, blue: 0.365)
            : Color(red: 0.784, green: 0.235, blue: 0.180)
    }

    var body: some View {
        HStack(spacing: 4) {
            formatButton("H1", help: "一级标题") { FormatAction.post(.h1) }
            formatButton("H2", help: "二级标题") { FormatAction.post(.h2) }
            formatButton("H3", help: "三级标题") { FormatAction.post(.h3) }

            Divider().frame(height: 14).padding(.horizontal, 4)

            iconButton("bold", help: "加粗（⌘B）") { FormatAction.post(.bold) }
            iconButton("italic", help: "斜体（⌘I）") { FormatAction.post(.italic) }
            iconButton("strikethrough", help: "删除线") { FormatAction.post(.strike) }
            iconButton("text.quote", help: "引用块") { FormatAction.post(.quote) }
            iconButton("list.bullet", help: "无序列表") { FormatAction.post(.ul) }
            iconButton("list.number", help: "有序列表") { FormatAction.post(.ol) }
            iconButton("link", help: "插入链接（⌘K）") { FormatAction.post(.link) }
            iconButton("chevron.left.forwardslash.chevron.right", help: "行内代码") { FormatAction.post(.code) }

            Spacer()

            Menu {
                ForEach(HTMLTemplate.WeChatStyleOptions.Glaze.allCases) { glaze in
                    Button("复制「\(glaze.title)」公众号排版") {
                        model.copyWeChatHTMLToClipboard(options: .init(glaze: glaze))
                    }
                }
                Divider()
                Button("复制「素瓷朱砂 · 首行缩进两字」") {
                    model.copyWeChatHTMLToClipboard(options: .init(glaze: .vermilion, indentFirstLine: true))
                }
                Button("复制「松烟青 · 首行缩进两字」") {
                    model.copyWeChatHTMLToClipboard(options: .init(glaze: .pine, indentFirstLine: true))
                }
            } label: {
                Label("公众号排版", systemImage: "doc.on.doc")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundColor(adaptiveVermilion)
            .help("复制带四色矿物釉、外链转文末注与图片图注的公众号富文本，直接粘贴即可")
            .padding(.trailing, 4)

            Menu {
                Button("导出 1080px 素瓷长图文…") { model.exportShareCardPNG() }
                Button("制作 3:4 书页金句签…") { model.exportQuoteBookmarkPNG() }
                Button("导出完稿藏书票 Ex Libris…") { model.exportExLibrisMilestonePNG() }
                Divider()
                Menu("导出小红书 3:4 组图（含封面页）…") {
                    ForEach(EpubExporter.EpubCoverTheme.allCases) { theme in
                        Button("\(theme.title)釉色组图…") { model.exportXiaohongshuCarousel(theme: theme, includeCoverSlide: true) }
                    }
                }
                Menu("导出小红书 3:4 组图（纯正文页）…") {
                    ForEach(EpubExporter.EpubCoverTheme.allCases) { theme in
                        Button("\(theme.title)釉色组图…") { model.exportXiaohongshuCarousel(theme: theme, includeCoverSlide: false) }
                    }
                }
            } label: {
                Label("出图", systemImage: "photo.on.rectangle.angled")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundColor(.primary.opacity(0.82))
            .help("导出素瓷长图文、书页金句签、完稿藏书票与小红书 3:4 分页组图")
            .padding(.trailing, 4)

            Menu {
                Button("留存当前快照") { model.saveChapterSnapshot() }
                Button("从历史快照恢复…") { model.promptRestoreChapterSnapshot() }
                Divider()
                Button("中文成稿体检 & 一键修复") { model.runManuscriptHealthCheck() }
            } label: {
                Label("时光机", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("无需 Git：留存章节快照，或进行中文成稿体检与一键修复")
            .padding(.trailing, 4)

            Button {
                model.togglePreview()
            } label: {
                Image(systemName: model.showPreview ? "rectangle.righthalf.inset.filled" : "rectangle.split.2x1")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("显示 / 隐藏实时预览（⌘⇧V）")
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.bar)
    }

    private func formatButton(_ label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .frame(minWidth: 24, minHeight: 22)
        }
        .buttonStyle(.borderless)
        .foregroundColor(.primary.opacity(0.82))
        .help(help)
    }

    private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.borderless)
        .foregroundColor(.primary.opacity(0.82))
        .accessibilityLabel(help)
        .help(help)
    }
}

// MARK: - 状态栏

struct StatusBarView: View {
    @ObservedObject var model: DocumentModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var dailyGoal: Int = Prefs.dailyWordGoal

    private var readingMinutes: Int {
        max(1, (model.cachedWordCount + 399) / 400)
    }

    private var adaptiveVermilion: Color {
        colorScheme == .dark
            ? Color(red: 0.910, green: 0.420, blue: 0.365)
            : Color(red: 0.784, green: 0.235, blue: 0.180)
    }

    private var adaptivePine: Color {
        colorScheme == .dark
            ? Color(red: 0.26, green: 0.78, blue: 0.66)
            : Color(red: 0.118, green: 0.549, blue: 0.463)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { model.toggleSidebar() } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("显示或隐藏侧栏")
            .help("显示 / 隐藏侧栏（⌘⇧B）")

            Circle()
                .fill(model.isDirty ? Color.orange : Color.secondary.opacity(0.35))
                .frame(width: 8, height: 8)
            if let error = model.autosaveError {
                Label("草稿保存失败，请手动保存", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.orange).help(error)
            }
            Text(model.displayName)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            if model.readingMode {
                Text("阅读模式")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                    .foregroundColor(.accentColor)
            }
            if !model.fileWritable {
                Text("只读")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                    .foregroundColor(.orange)
            }
            if !model.readingMode {
                CursorReadoutLabel(cursorState: model.cursorState)
            }
            Spacer()
            let goalStatus = DailyWordGoalStatus.evaluate(written: model.sessionDeltaWords, goal: dailyGoal)
            Menu {
                ForEach([0, 500, 1000, 2000, 3000], id: \.self) { target in
                    Button(target == 0 ? "关闭每日字数目标" : "每日目标 \(target) 字") {
                        dailyGoal = target
                        Prefs.dailyWordGoal = target
                    }
                }
                if goalStatus.isReached {
                    Divider()
                    Button("导出今日完稿藏书票 Ex Libris…") {
                        model.exportExLibrisMilestonePNG()
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: goalStatus.isReached ? "checkmark.seal.fill" : "target")
                        .font(.system(size: 10.5))
                    Text(goalStatus.label)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                }
                .foregroundColor(goalStatus.isReached ? adaptivePine : .secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("设置温和的每日码字目标，达成后可一键导出藏书票纪念")

            Button { model.toggleProofreadSpeech() } label: {
                Label(model.isSpeakingProofread ? "停止听稿" : "听稿", systemImage: model.isSpeakingProofread ? "stop.circle.fill" : "speaker.wave.2")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.borderless)
            .foregroundColor(model.isSpeakingProofread ? adaptiveVermilion : .secondary)
            .help("使用系统离线中文语音朗读正文，听出拗口长句与漏字，全程不联网")
            Text("\(model.cachedWordCount) 字 · \(model.cachedCharCount) 字符 · 约 \(readingMinutes) 分钟")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            if model.readingMode {
                Button("退出阅读模式") { model.toggleReadingMode() }
                    .font(.system(size: 12))
                    .buttonStyle(.link)
            } else if !model.showPreview {
                Button("显示预览") { model.togglePreview() }
                    .font(.system(size: 12))
                    .buttonStyle(.link)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(.bar)
    }
}

private struct CursorReadoutLabel: View {
    @ObservedObject var cursorState: CursorState

    var body: some View {
        if !cursorState.info.isEmpty {
            Text(cursorState.info)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - 窗口接入

struct WindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow) -> Void

    final class ProbeView: NSView {
        var onResolve: ((NSWindow) -> Void)?
        private weak var resolvedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window !== resolvedWindow else { return }
            resolvedWindow = window
            onResolve?(window)
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onResolve = onResolve
    }
}
