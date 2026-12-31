import AppKit
import SwiftUI

// MARK: - 偏好设置窗口（⌘,）

struct SettingsView: View {
    // 主题在这里只是「视图」：真正的状态在 ThemeCenter，视图→主题菜单改的也是它。
    // 以前这里是 `@State private var theme = Prefs.themeMode` 的快照，
    // 菜单里切了深色、再打开设置窗口，下拉框还显示着「跟随系统」，
    // 用户以为自己切错了，再切一次才生效。
    @ObservedObject private var themeCenter = ThemeCenter.shared

    @State private var fontSize: Double = Double(Prefs.defaultFontSize)
    @State private var fontStyle: EditorFontStyle = Prefs.editorFontStyle
    @State private var porcelainPaper: Bool = Prefs.porcelainPaperBackground
    @State private var authorSignature: String = Prefs.authorSignature
    @State private var autosave: Bool = Prefs.autosaveEnabled
    @State private var syncScroll: Bool = Prefs.syncScrollDefault
    @State private var spellCheck: Bool = Prefs.spellCheckDefault
    // 这两项以前只存在偏好里，设置窗口里根本没有开关：
    // 用户想把行号关掉，只能去视图菜单逐个窗口点，而且下次新开窗口又回来了。
    @State private var lineNumbers: Bool = Prefs.lineNumbersDefault
    @State private var focusMode: Bool = Prefs.focusDefault
    @State private var suiteAutoFocus: Bool = Prefs.suiteAutoFocus
    @State private var suiteSnapshot: Bool = Prefs.suiteSnapshotEnabled
    @State private var suiteSyncAppearance: Bool = Prefs.suiteSyncAppearance
    @State private var cloudHint: String = ""
    @State private var updateHint: String = ""
    @State private var checkingUpdate: Bool = false

    /// 把字号偏好同步给所有已经开着的窗口 —— 设置窗口里的「默认字号」说的是
    /// 「以后新建的窗口」，可用户拖完滑杆、回到当前窗口却纹丝不动，
    /// 第一反应是「设置没生效」。这里就地刷一遍，行为与文案一致：旧窗口也跟上。
    private func applyFontSizeToOpenWindows() {
        let size = DocumentModel.FontScale.clamp(Prefs.defaultFontSize)
        WindowManager.shared.forEachModel { model in
            model.fontSize = size
            model.previewZoom = DocumentModel.FontScale.zoom(for: size)
        }
    }

    /// 其余几个开关以前只写 `Prefs.*Default`，一个字都没送到已经开着的窗口：
    /// 用户把「显示行号」关掉、切回正文，行号还在；以为设置面板坏了，
    /// 只好去「视图」菜单逐个窗口再点一遍（而那一步又会把偏好一起改掉）。
    /// 现在与字号同一套行为：改了就立刻对所有窗口生效，偏好同时留给以后新建的窗口。
    private func applyToOpenWindows(_ body: (DocumentModel) -> Void) {
        WindowManager.shared.forEachModel(body)
    }

    var body: some View {
        Form {
            Section("编辑") {
                HStack {
                    Text("正文字号")
                    Slider(
                        value: Binding(
                            get: { fontSize },
                            set: {
                                fontSize = $0
                                Prefs.defaultFontSize = CGFloat($0)
                                applyFontSizeToOpenWindows()
                            }
                        ),
                        in: Double(DocumentModel.FontScale.minSize)...Double(DocumentModel.FontScale.maxSize),
                        step: 1
                    )
                    Text("\(Int(fontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                        .foregroundColor(.secondary)
                }
                Text("对所有窗口立即生效；单个窗口临时放大 / 缩小用 ⌘= / ⌘-，⌘0 回到这里设的字号。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Picker("写作字体", selection: Binding(
                    get: { fontStyle },
                    set: { next in
                        fontStyle = next
                        Prefs.editorFontStyle = next
                        applyToOpenWindows { $0.objectWillChange.send() }
                    }
                )) {
                    ForEach(EditorFontStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("素瓷宣纸暖底色（浅色模式护眼稿纸）", isOn: Binding(
                    get: { porcelainPaper },
                    set: { on in
                        porcelainPaper = on
                        Prefs.porcelainPaperBackground = on
                        applyToOpenWindows { $0.objectWillChange.send() }
                    }
                ))
                TextField("作者 / 专栏署名（用于小红书组图、金句卡与藏书票）", text: Binding(
                    get: { authorSignature },
                    set: { val in
                        authorSignature = val
                        Prefs.authorSignature = val
                    }
                ))
                Toggle("拼写检查", isOn: Binding(
                    get: { spellCheck },
                    set: { on in
                        spellCheck = on
                        Prefs.spellCheckDefault = on
                        applyToOpenWindows { $0.spellCheckEnabled = on }
                    }
                ))
                Toggle("显示行号", isOn: Binding(
                    get: { lineNumbers },
                    set: { on in
                        lineNumbers = on
                        Prefs.lineNumbersDefault = on
                        applyToOpenWindows { $0.showLineNumbers = on }
                    }
                ))
                Toggle("专注模式", isOn: Binding(
                    get: { focusMode },
                    set: { on in
                        focusMode = on
                        Prefs.focusDefault = on
                        applyToOpenWindows { $0.focusMode = on }
                    }
                ))
                Text("以上几项改动会立刻作用到所有窗口，单个窗口也仍可在「视图」菜单里临时切换。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Section("外观") {
                // 直接绑 ThemeCenter：菜单、设置窗口、新建窗口看到的是同一个值
                Picker("主题", selection: Binding(
                    get: { themeCenter.mode.rawValue },
                    set: { themeCenter.set(ThemeMode(rawValue: $0) ?? .auto) }
                )) {
                    Text("跟随系统").tag(ThemeMode.auto.rawValue)
                    Text("浅色").tag(ThemeMode.light.rawValue)
                    Text("深色").tag(ThemeMode.dark.rawValue)
                }
            }
            Section("保存") {
                Toggle("自动保存草稿（意外退出后可恢复）", isOn: Binding(
                    get: { autosave },
                    set: {
                        autosave = $0
                        Prefs.autosaveEnabled = $0
                        // 关掉开关只该「以后不再写新草稿」。
                        // 以前这里顺手 clearAll()，把所有窗口已有的恢复草稿当场删光——
                        // 用户只是嫌它写盘想临时关掉，之后一崩溃，那些没 ⌘S 的稿子再也找不回来，
                        // 而且全程没有任何提示。旧的草稿留着，下次启动照常问要不要恢复。
                    }
                ))
            }
            Section("预览") {
                Toggle("滚动同步", isOn: Binding(
                    get: { syncScroll },
                    set: { on in
                        syncScroll = on
                        Prefs.syncScrollDefault = on
                        applyToOpenWindows { $0.syncScrollEnabled = on }
                    }
                ))
            }
            Section("素序 · SuSuite 生态协同") {
                MarkWriteSuiteStripView()
                Toggle("同步素序外观模式（跟随系统 / 浅色 / 深色）", isOn: Binding(
                    get: { suiteSyncAppearance },
                    set: {
                        suiteSyncAppearance = $0
                        Prefs.suiteSyncAppearance = $0
                    }
                ))
                Toggle("随 CalendarTodo 专注番茄钟自动进入专注模式", isOn: Binding(
                    get: { suiteAutoFocus },
                    set: {
                        suiteAutoFocus = $0
                        Prefs.suiteAutoFocus = $0
                    }
                ))
                Toggle("保存时共享脱敏写作进度（不含稿件正文）", isOn: Binding(
                    get: { suiteSnapshot },
                    set: {
                        suiteSnapshot = $0
                        Prefs.suiteSnapshotEnabled = $0
                    }
                ))
                HStack(spacing: 8) {
                    Text("零服务器云盘同步")
                    Spacer()
                    Button("打开 iCloud 素序书稿目录") {
                        openICloudBooksFolder()
                    }
                    .controlSize(.small)
                }
                if !cloudHint.isEmpty {
                    Text(cloudHint)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else {
                    Text("把书稿放入「iCloud 云盘 / SuSuite / Books」，多台 Mac 自动同步，无需注册账号。")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 8) {
                    Text("当前版本 v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "4.8.0")")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    Spacer()
                    if !updateHint.isEmpty {
                        Text(updateHint)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Button(checkingUpdate ? "检查中…" : "检查新版本") {
                        checkLatestRelease()
                    }
                    .controlSize(.small)
                    .disabled(checkingUpdate)
                }
                DisclosureGroup("自动化与 URL Scheme") {
                    Text("markwrite://open?path=…  ·  markwrite://append?text=…&image=…")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .tint(Color(red: 0.784, green: 0.235, blue: 0.180))
        .frame(width: 480)
        // @State 只在视图第一次构造时读一次偏好。而这个面板守着的几项偏好，
        // 别的入口也在改：视图菜单的「行号 / 专注模式 / 拼写检查」切换会写回
        // 同一组 Prefs，⌘= 之外的字号也可能在别的窗口里被调过 ——
        // 每次打开设置都重新对一遍，否则面板显示的是上次打开时的旧值，
        // 用户照着它再点一下，反而把刚设好的东西改回去。
        .onAppear {
            fontSize = Double(DocumentModel.FontScale.clamp(Prefs.defaultFontSize))
            fontStyle = Prefs.editorFontStyle
            porcelainPaper = Prefs.porcelainPaperBackground
            authorSignature = Prefs.authorSignature
            autosave = Prefs.autosaveEnabled
            syncScroll = Prefs.syncScrollDefault
            spellCheck = Prefs.spellCheckDefault
            lineNumbers = Prefs.lineNumbersDefault
            focusMode = Prefs.focusDefault
            suiteAutoFocus = Prefs.suiteAutoFocus
            suiteSnapshot = Prefs.suiteSnapshotEnabled
            suiteSyncAppearance = Prefs.suiteSyncAppearance
        }
    }

    private func openICloudBooksFolder() {
        let icloudRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: icloudRoot.path) else {
            cloudHint = "本机尚未开启 iCloud 云盘。你也可以直接把书稿目录放到坚果云或任意同步文件夹中。"
            return
        }
        let booksDir = icloudRoot.appendingPathComponent("SuSuite/Books", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
            cloudHint = "已就绪：iCloud 云盘 / SuSuite / Books"
            WindowManager.shared.activeModel?.setWorkspace(booksDir)
            NSWorkspace.shared.activateFileViewerSelecting([booksDir])
        } catch {
            cloudHint = "无法创建目录：\(error.localizedDescription)"
        }
    }

    private func checkLatestRelease() {
        guard !checkingUpdate,
              let url = URL(string: "https://api.github.com/repos/wangLinWuYing/MarkWrite/releases/latest") else { return }
        checkingUpdate = true
        updateHint = ""
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { data, _, error in
            DispatchQueue.main.async {
                checkingUpdate = false
                guard error == nil, let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = obj["tag_name"] as? String else {
                    updateHint = "暂时无法连接 GitHub"
                    return
                }
                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                if latest.compare(current, options: .numeric) == .orderedDescending {
                    updateHint = "发现新版 \(tag)"
                    if let html = obj["html_url"] as? String, let page = URL(string: html) {
                        NSWorkspace.shared.open(page)
                    }
                } else {
                    updateHint = "已是最新版"
                }
            }
        }.resume()
    }
}

private struct MarkWriteSuiteStripView: View {
    private struct Member: Identifiable {
        let id: String
        let name: String
        let symbol: String
        let mineralColor: Color
    }

    @State private var resolvedApps: [String: (url: URL, icon: NSImage)] = [:]

    private let members: [Member] = [
        .init(id: "suworkbench", name: "工作台", symbol: "square.grid.2x2", mineralColor: Color(red: 0.169, green: 0.357, blue: 0.471)),
        .init(id: "clipstack", name: "ClipStack", symbol: "doc.on.clipboard", mineralColor: Color(red: 0.114, green: 0.435, blue: 0.886)),
        .init(id: "calendartodo", name: "CalendarTodo", symbol: "calendar", mineralColor: Color(red: 0.875, green: 0.420, blue: 0.153)),
        .init(id: "markwrite", name: "MarkWrite", symbol: "doc.text", mineralColor: Color(red: 0.784, green: 0.235, blue: 0.180)),
        .init(id: "activitylogger", name: "素时账本", symbol: "chart.bar.xaxis", mineralColor: Color(red: 0.118, green: 0.549, blue: 0.463))
    ]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(members) { m in
                let isSelf = m.id == "markwrite"
                let resolved = resolvedApps[m.id]
                let installed = isSelf || resolved != nil
                Button {
                    if let url = resolved?.url, !isSelf {
                        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    } else if !installed, let portal = URL(string: "https://wanglinwuying.github.io/SuSuite/") {
                        NSWorkspace.shared.open(portal)
                    }
                } label: {
                    VStack(spacing: 4) {
                        if let icon = resolved?.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 24, height: 24)
                        } else {
                            Image(systemName: m.symbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 24, height: 24)
                        }
                        Text(m.name)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(installed ? .primary : .secondary)
                            .lineLimit(1)
                        HStack(spacing: 3) {
                            Circle()
                                .fill(installed ? m.mineralColor : Color.secondary.opacity(0.32))
                                .frame(width: 5, height: 5)
                            Text(isSelf ? "本应用" : (installed ? "已就绪" : "未安装"))
                                .font(.system(size: 9.5))
                                .foregroundColor(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 4)
                    .background(
                        isSelf ? m.mineralColor.opacity(0.08) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isSelf ? m.mineralColor.opacity(0.28) : Color.primary.opacity(0.07), lineWidth: isSelf ? 0.8 : 0.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
        .onAppear(perform: refreshResolvedApps)
    }

    private func refreshResolvedApps() {
        var next: [String: (url: URL, icon: NSImage)] = [:]
        for m in members {
            if let url = URL(string: "\(m.id)://").flatMap({ NSWorkspace.shared.urlForApplication(toOpen: $0) }) {
                next[m.id] = (url, NSWorkspace.shared.icon(forFile: url.path))
            }
        }
        resolvedApps = next
    }
}
