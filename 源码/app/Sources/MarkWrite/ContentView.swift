import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主界面（文件侧栏 / 大纲 + 编辑区 + 预览区 + 状态栏）

struct ContentView: View {
    @ObservedObject var model: DocumentModel

    var body: some View {
        VStack(spacing: 0) {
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

// MARK: - 状态栏

struct StatusBarView: View {
    @ObservedObject var model: DocumentModel

    private var readingMinutes: Int {
        max(1, (model.cachedWordCount + 399) / 400)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { model.toggleSidebar() } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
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
