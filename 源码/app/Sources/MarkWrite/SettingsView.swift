import SwiftUI

// MARK: - 偏好设置窗口（⌘,）

struct SettingsView: View {
    // 主题在这里只是「视图」：真正的状态在 ThemeCenter，视图→主题菜单改的也是它。
    // 以前这里是 `@State private var theme = Prefs.themeMode` 的快照，
    // 菜单里切了深色、再打开设置窗口，下拉框还显示着「跟随系统」，
    // 用户以为自己切错了，再切一次才生效。
    @ObservedObject private var themeCenter = ThemeCenter.shared

    @State private var fontSize: Double = Double(Prefs.defaultFontSize)
    @State private var autosave: Bool = Prefs.autosaveEnabled
    @State private var syncScroll: Bool = Prefs.syncScrollDefault
    @State private var spellCheck: Bool = Prefs.spellCheckDefault
    // 这两项以前只存在偏好里，设置窗口里根本没有开关：
    // 用户想把行号关掉，只能去视图菜单逐个窗口点，而且下次新开窗口又回来了。
    @State private var lineNumbers: Bool = Prefs.lineNumbersDefault
    @State private var focusMode: Bool = Prefs.focusDefault
    @State private var suiteAutoFocus: Bool = Prefs.suiteAutoFocus
    @State private var suiteSnapshot: Bool = Prefs.suiteSnapshotEnabled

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
            Section("生态联动（LocalSuite）") {
                Toggle("CalendarTodo 开启专注时自动进入专注模式", isOn: Binding(
                    get: { suiteAutoFocus },
                    set: {
                        suiteAutoFocus = $0
                        Prefs.suiteAutoFocus = $0
                    }
                ))
                Toggle("保存时输出脱敏写作字数快照（不含正文）", isOn: Binding(
                    get: { suiteSnapshot },
                    set: {
                        suiteSnapshot = $0
                        Prefs.suiteSnapshotEnabled = $0
                    }
                ))
                Text("已支持 markwrite://open 与 markwrite://append，可接收 ClipStack 素材及 CalendarTodo 周报。")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        // @State 只在视图第一次构造时读一次偏好。而这个面板守着的几项偏好，
        // 别的入口也在改：视图菜单的「行号 / 专注模式 / 拼写检查」切换会写回
        // 同一组 Prefs，⌘= 之外的字号也可能在别的窗口里被调过 ——
        // 每次打开设置都重新对一遍，否则面板显示的是上次打开时的旧值，
        // 用户照着它再点一下，反而把刚设好的东西改回去。
        .onAppear {
            fontSize = Double(DocumentModel.FontScale.clamp(Prefs.defaultFontSize))
            autosave = Prefs.autosaveEnabled
            syncScroll = Prefs.syncScrollDefault
            spellCheck = Prefs.spellCheckDefault
            lineNumbers = Prefs.lineNumbersDefault
            focusMode = Prefs.focusDefault
            suiteAutoFocus = Prefs.suiteAutoFocus
            suiteSnapshot = Prefs.suiteSnapshotEnabled
        }
    }
}
