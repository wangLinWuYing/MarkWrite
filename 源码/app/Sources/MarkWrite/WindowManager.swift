import AppKit
import SwiftUI

// MARK: - 窗口管理（多窗口：每窗独立文档模型；标题 / 关闭拦截 / 退出确认）

final class WindowManager: NSObject {
    static let shared = WindowManager()

    private(set) var controllers: [WindowController] = []
    private weak var mainModel: DocumentModel?
    private static var frameCounter = 0

    /// 所有主窗口共享的标签组标识（原生窗口标签页 / 拖拽合并）
    static let tabID = "com.alin.markwrite.main"

    /// 主窗口（SwiftUI Window scene）在 onAppear 时登记自己的模型。
    /// 上次的工作区只由主窗口接管 —— 用户新开的空白窗口（⌘N / ⌘T）不该
    /// 莫名显示另一个窗口的文件夹。
    func registerMainModel(_ model: DocumentModel) {
        mainModel = model
        model.restoreWorkspaceIfSet()
    }

    /// 菜单命令（⌘S / ⌘O / 导出…）作用在哪个文档上。
    /// 关键窗口是 ⇧⌘P 面板这类「不属于任何文档」的窗口时，会回落到 mainWindow，
    /// 再不行才用最近一次真正成为过主窗口的那个 —— 以前这时直接回落到
    /// SwiftUI 场景窗口的 mainModel，于是 B 窗口里按 ⌘S，存下去的是 A 窗口的文档。
    var activeModel: DocumentModel? {
        let key = NSApp.keyWindow
        if let key, let controller = controller(for: key) { return controller.model }
        if let main = NSApp.mainWindow, let controller = controller(for: main) { return controller.model }
        if let last = lastActiveModel, controller(for: last) != nil { return last }
        if let mainModel, controller(for: mainModel) != nil { return mainModel }
        return controllers.last(where: { $0.window != nil })?.model ?? mainModel
    }

    /// 最近一次成为主窗口的文档模型（面板 / 非文档窗口在前台时用来兜底）
    private weak var lastActiveModel: DocumentModel?

    func noteActive(model: DocumentModel) {
        // 只记「还挂着窗口的」模型：窗口关掉之后模型可能还活着（SwiftUI 的 @StateObject、
        // 导出任务持有），把这种已关闭的模型记成「最近写作的文档」，
        // 下次在无文档窗口时按 ⌘S 就会写错文件。
        guard controllers.contains(where: { $0.model === model && $0.window != nil }) else { return }
        lastActiveModel = model
    }

    var primaryModel: DocumentModel? {
        if let mainModel, controller(for: mainModel) != nil { return mainModel }
        return controllers.first(where: { $0.window != nil })?.model ?? mainModel
    }

    func controller(for window: NSWindow) -> WindowController? {
        controllers.first { $0.window === window }
    }

    /// 模型 → 它所在的控制器（关窗后模型可能还活着，那时返回 nil）
    func controller(for model: DocumentModel) -> WindowController? {
        controllers.first { $0.model === model && $0.window != nil }
    }

    /// 由 ContentView 的 WindowAccessor 调用：窗口 ↔ 模型 登记
    @discardableResult
    func attach(_ window: NSWindow, model: DocumentModel) -> WindowController {
        if let existing = controller(for: window) {
            return existing
        }
        let controller = WindowController(model: model)
        window.tabbingIdentifier = WindowManager.tabID
        // 只让第一个窗口接管上次的工作区：以前每个新窗口（⌘N / ⌘T）attach 时都去读
        // 同一个全局偏好，于是刚开的空白窗口侧栏里显示的是另一个窗口的文件夹，
        // 还会把那个目录整个扫一遍。
        if mainModel == nil && controllers.isEmpty { model.restoreWorkspaceIfSet() }
        controllers.append(controller)
        controller.attach(window)
        if window.frameAutosaveName.isEmpty {
            WindowManager.frameCounter += 1
            window.setFrameAutosaveName("MarkWriteWindow-\(WindowManager.frameCounter)")
        }
        print("MW: attach window (\(window.title))")
        return controller
    }

    /// 新建窗口（自带空白文档，或载入指定文件）
    @discardableResult
    func openNewWindow(load url: URL? = nil) -> DocumentModel {
        openWindow(load: url, asTab: false)
    }

    /// 新建标签页（并入当前窗口的原生标签组；⌘T）
    @discardableResult
    func openTabbedWindow(load url: URL? = nil) -> DocumentModel {
        openWindow(load: url, asTab: true)
    }

    private func openWindow(load url: URL? = nil, asTab: Bool) -> DocumentModel {
        let anchor: NSWindow? = asTab ? (
            [NSApp.keyWindow, NSApp.mainWindow, lastActiveModel.flatMap { self.controller(for: $0)?.window }]
                .compactMap { $0 }
                .first { $0.tabbingIdentifier == WindowManager.tabID }
        ) : nil
        let model = DocumentModel()
        let controller = WindowController(model: model)
        let hosting = NSHostingView(rootView: ContentView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // 窗口由 WindowManager 用 weak 引用 + controllers 强持有控制器：
        // 关窗时若 AppKit 按默认 isReleasedWhenClosed 把窗口释放掉，
        // 随后关标签页 / 关全部那一轮 performClose 就可能打在已释放的对象上。
        window.isReleasedWhenClosed = false
        window.tabbingIdentifier = WindowManager.tabID
        window.title = "\(model.displayName) — MarkWrite"
        controllers.append(controller)
        controller.attach(window)
        window.contentView = hosting
        if asTab, let anchor, anchor.tabbingIdentifier == WindowManager.tabID {
            anchor.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
        if let url, !model.load(url) {
            // 窗口已经露出来了却装不进这个文件：关掉它，别留一扇空白窗冒充「打开成功」。
            // 条件语义：有 url，且 load 返回 false（读失败）—— 成功时这里绝不进。
            // 不走 windowShouldClose —— 那份逻辑会为空白文档再弹一次保存确认。
            model.isDirty = false
            window.performClose(nil)
        }
        return model
    }

    /// 遍历所有窗口的文档模型（主题推送等全局操作用）
    func forEachModel(_ body: (DocumentModel) -> Void) {
        var seen = Set<ObjectIdentifier>()
        for controller in controllers where controller.window != nil {
            let m = controller.model
            if seen.insert(ObjectIdentifier(m)).inserted { body(m) }
        }
        if let mainModel, controller(for: mainModel) != nil,
           seen.insert(ObjectIdentifier(mainModel)).inserted { body(mainModel) }
    }

    /// 弹窗/关闭确认之后把键盘焦点还给编辑器。
    ///
    /// 只认**文档窗口**：以前 `key ?? controllers.first` 会把焦点交给任何关键窗口，
    /// 而模态框关掉之后关键窗口可能是「设置」面板、保存面板或 ⇧⌘P 浮层，
    /// 焦点落到那些窗口的内容视图上，用户回到正文敲字发现打不进去。
    /// `preferring` 传入具体文档时，优先把焦点还给那一篇所在的窗口。
    func focusActiveEditor(preferring model: DocumentModel? = nil) {
        DispatchQueue.main.async {
            var candidates: [NSWindow] = []
            func add(_ w: NSWindow?) {
                guard let w, self.controller(for: w) != nil,
                      !candidates.contains(where: { $0 === w }) else { return }
                candidates.append(w)
            }
            if let model { add(self.controller(for: model)?.window) }
            add(NSApp.keyWindow)
            add(NSApp.mainWindow)
            add(self.lastActiveModel.flatMap { self.controller(for: $0)?.window })
            for controller in self.controllers { add(controller.window) }
            // 优先挑「看得见」的那一个：标签组里没被选中的标签页 isVisible == false，
            // 把焦点交给它等于交给了看不见的窗口。
            let target = candidates.first { $0.isVisible } ?? candidates.first
            guard let window = target else { return }
            guard let textView = Self.findTextView(in: window.contentView) else { return }
            window.makeFirstResponder(textView)
        }
    }

    /// 找正文编辑器。**优先** `MarkTextView`，找不到才退回任意 NSTextView。
    /// 为什么不能只看「第一个 NSTextView」：侧栏搜索框 / 快速打开输入框在编辑时
    /// 会把自己的 field editor（同样是 NSTextView）挂进视图树，而侧栏在窗口最左边、
    /// 深度优先必然先碰到它 —— 弹窗关掉后焦点落到搜索框上，接着打字就全打进搜索词里了。
    static func findTextView(in view: NSView?) -> NSTextView? {
        // 两趟独立的深度优先：先全树找正文编辑器，真的没有才退回任意文本视图。
        // 不能在同一个递归里「找不到就退回」，那样侧栏分支会先交出一个输入框的
        // field editor，编辑区根本轮不到被看见。
        if let editor = findMarkTextView(in: view) { return editor }
        return findAnyTextView(in: view)
    }

    private static func findMarkTextView(in view: NSView?) -> EditorView.MarkTextView? {
        guard let view else { return nil }
        if let tv = view as? EditorView.MarkTextView { return tv }
        for sub in view.subviews {
            if let found = findMarkTextView(in: sub) { return found }
        }
        return nil
    }

    private static func findAnyTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let tv = view as? NSTextView { return tv }
        for sub in view.subviews {
            if let found = findAnyTextView(in: sub) { return found }
        }
        return nil
    }

    /// 打开文件（默认当前窗口；可选强制新窗口；不存在时清理最近列表）
    @discardableResult
    func openPath(_ url: URL, forceNewWindow: Bool = false) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            RecentFiles.shared.remove(url.path)
            let alert = NSAlert()
            alert.messageText = "文件不存在"
            alert.informativeText = url.path
            alert.runModal()
            return false
        }
        if !forceNewWindow, let model = activeModel {
            guard model.confirmDiscard() else { return false }
            // load 返回 false 说明没读进来（编码不支持 / 权限 / 文件刚被删）：
            // 既不要谎报成功，也不能拿「已确认不保存」的旧文档继续标成干净的 ——
            // load 自己只在读取成功后才兑现丢弃。
            return model.load(url)
        }
        // openWindow 自己会在装载失败时把空窗关掉，这里只看结果。
        // 比较走 sameFile：同一份稿子经符号链接传来时两条路径的字面量不同，
        // 按字符串比会判成「没打开成功」。
        let model = openNewWindow(load: url)
        return DocumentModel.sameFile(model.fileURL, url)
    }

    @objc func dockNewWindow() {
        openNewWindow()
    }

    @objc func dockOpenPath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        _ = openPath(URL(fileURLWithPath: path))
    }

    func refreshTitle(for model: DocumentModel) {
        for controller in controllers where controller.model === model {
            controller.refreshTitle()
        }
    }

    func windowClosed(_ window: NSWindow) {
        // 先把模型捞出来，再摘控制器：关窗时登记表里可能还挂着刚刚交付完的导出渲染器
        // （它们已经不会再被任何回调摘掉），趁这时候收一遍（见 DocumentModel.cancelExports）。
        let closing = controllers.first { $0.window === window }?.model
        controllers.removeAll { $0.window === window }
        if closing === mainModel { mainModel = nil }
        closing?.cancelExports()
        // 关掉的那个窗口如果正是 lastActiveModel 的，清掉它：
        // 否则下次在 ⇧⌘P 面板里按 ⌘S 或从访达双击文件，activeModel 会回落到已关闭的窗口上。
        if let last = lastActiveModel,
           !controllers.contains(where: { $0.model === last && $0.window != nil }) {
            lastActiveModel = nil
        }
    }

    /// ⌘W：只关「文档窗口」。
    /// 以前直接对 NSApp.keyWindow 调 performClose，可关键窗口常常是 ⇧⌘P 面板 / 保存面板 /
    /// 导出用的离屏窗口 —— 按 ⌘W 关掉的是那个面板，文档窗口好好开着，用户以为「窗口关不掉」。
    func closeKeyDocumentWindow() {
        // 设置等普通可关闭窗口处于前景时，⌘W 应直接关闭该窗口而不是误关背后的文稿窗口
        if let key = NSApp.keyWindow,
           !(key is NSPanel),
           key.styleMask.contains(.closable),
           key.identifier != OffscreenRenderer.windowID {
            key.performClose(nil)
            return
        }
        let candidates = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
        for window in candidates where controller(for: window) != nil {
            window.performClose(nil)
            return
        }
        // 关键窗口是面板：退回到最近一次真正在前台写作的那个文档窗口
        if let last = lastActiveModel,
           let target = controllers.first(where: { $0.model === last })?.window {
            target.performClose(nil)
            return
        }
        NSSound.beep()
    }

    /// 退出前统一确认（对每个有未保存修改的窗口询问）
    func confirmTerminateAll() -> Bool {
        // 以前只遍历 window.isVisible：⌘T 开出的标签页里没被选中的那些 isVisible == false，
        // ⌘Q 时会被直接跳过，未保存的内容就此消失（自动保存只兜 3 秒前的状态）。
        var seen = Set<ObjectIdentifier>()
        var all: [DocumentModel] = controllers.compactMap { $0.window == nil ? nil : $0.model }
        if let mainModel, controller(for: mainModel) != nil { all.append(mainModel) }
        var dirty: [DocumentModel] = []
        for model in all where seen.insert(ObjectIdentifier(model)).inserted {
            if model.isDirty { dirty.append(model) }
        }
        guard !dirty.isEmpty else { return true }
        var previousSelection: [(group: NSWindowTabGroup, selected: NSWindow)] = []
        func rememberSelection(of window: NSWindow) {
            guard let group = window.tabGroup, let selected = group.selectedWindow else { return }
            guard !previousSelection.contains(where: { $0.group === group }) else { return }
            previousSelection.append((group, selected))
        }
        for model in dirty {
            guard let w = controllers.first(where: { $0.model === model })?.window else { continue }
            rememberSelection(of: w)
        }
        for model in dirty {
            if let w = controllers.first(where: { $0.model === model })?.window {
                w.makeKeyAndOrderFront(nil)
            }
            if !model.confirmDiscard() {
                // 取消：把标签组还原成退出前的选中页，并且一篇都不兑现丢弃
                for entry in previousSelection { entry.group.selectedWindow = entry.selected }
                return false
            }
        }
        for model in dirty { model.commitDiscard() }
        return true
    }

    // MARK: 撤销 / 重做（菜单入口）

    /// 撤销/重做路由：
    /// 1) 焦点在正文编辑器时，仅在可编辑状态下操作其独立 UndoManager（阅读模式/只读文档绝不改正文）；
    /// 2) 焦点在搜索框/查找栏等其他 NSText / NSTextField 时，操作其自身撤销栈且不抢焦点；
    /// 3) 焦点在预览区/侧栏等非文本视图时，若当前文档窗口的正文可编辑，撤销正文并还回焦点；不可编辑则忽略。
    func performUndo() {
        performUndoOrRedo(redo: false)
    }

    func performRedo() {
        performUndoOrRedo(redo: true)
    }

    private func performUndoOrRedo(redo: Bool) {
        let key = NSApp.keyWindow
        let first = key?.firstResponder
        func fire(_ manager: UndoManager?) {
            if redo { manager?.redo() } else { manager?.undo() }
        }
        if let tv = first as? EditorView.MarkTextView {
            guard tv.isEditable else { return }
            fire(tv.ownUndoManager)
            return
        }
        if let field = first as? NSTextField {
            fire(field.undoManager)
            return
        }
        if let text = first as? NSText {
            fire(text.undoManager ?? key?.undoManager)
            return
        }
        if let key, controller(for: key) != nil,
           let tv = Self.findMarkTextView(in: key.contentView) {
            guard tv.isEditable else { return }
            fire(tv.ownUndoManager)
            focusActiveEditor()
            return
        }
        fire(key?.undoManager)
    }

    /// 查找 / 替换（⌘F / ⌥⌘F / ⌘G / ⇧⌘G）：NSTextView 自带 NSTextFinder，但动作必须
    /// 由菜单送进第一响应者。以前只有一个 usesFindBar = true，菜单里没有「查找」，⌘F 毫无反应。
    ///
    /// 动作表用 `NSTextFinder.Action`，不是 `NSFindPanelAction` —— 后者是 Finder 面板上的
    /// 按钮动作（下一处 / 上一处 / 用所选内容查找…），根本没有「展开替换栏」这一项；
    /// 以前两个菜单项都发同一个 `.showFindInterface`，于是⌥⌘F 与 ⌘F 完全一样，
    /// 替换输入框永远出不来。
    func performFind(_ action: NSTextFinder.Action) {
        // 关键窗口不一定是文档窗口：⇧⌘P 面板、系统保存面板、导出离屏窗口都会成为 key window。
        // 以前这里只认 NSApp.keyWindow，碰到这些窗口就直接 return —— ⌘F 毫无反应，
        // 而菜单项明明是亮的（SwiftUI 不会因为无处理者而把自建 Button 置灰）。
        // 现在沿用 activeModel 那套候选顺序（关键 → 主 → 登记顺序），跳过非文档窗口。
        // ⇧⌘P 面板还浮着的时候先收掉它：它是 .floating 级别、又是可成关键窗口的 NSPanel，
        // 留着的话下面即使把文档窗口提到前面，查找栏也仍被面板压着。
        if QuickOpenController.shared.isVisible {
            QuickOpenController.shared.close()
        }
        var candidates: [NSWindow] = []
        for w in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }) where !candidates.contains(where: { $0 === w }) {
            candidates.append(w)
        }
        for w in controllers.compactMap({ $0.window }) where !candidates.contains(where: { $0 === w }) {
            candidates.append(w)
        }
        let isDocument = candidates.map { controller(for: $0) != nil }
        let preferred = activeModel.flatMap { model in
            candidates.firstIndex { controller(for: $0)?.model === model }
        }
        guard let index = Self.pickDocumentIndex(isDocument: isDocument, preferred: preferred) else {
            NSSound.beep()
            return
        }
        let window = candidates[index]
        // 找到的是文档窗口、但它此刻不是关键窗口（前面浮着 ⇧⌘P 面板 / 设置面板 / 保存面板）：
        // 先把文档窗口提到前面来。查找栏是挂在这个窗口里的子视图，
        // 不把它变成关键窗口的话，栏是画出来了，键盘却还在面板上 —— 输入搜索词没反应。
        if !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
        }
        // 阅读模式下编辑区被收成 0 宽（实例还留着，撤销栈才不会丢）：查找栏是挂在
        // 那个滚动视图里的子视图，宽度为 0 时用户完全看不见，按 ⌘F 只像是「没反应」。
        // 先退回编辑模式，再往真实可见的编辑器里送查找动作。
        if let m = controller(for: window)?.model, m.readingMode {
            // 只改状态，不走 toggleReadingMode：那条路会把焦点交给「当前 key window」，
            // 而此刻 key window 可能正是刚被开起来的面板，焦点又被抢走。
            m.readingMode = false
            // 视图树重排要过一个运行循环，布局完成后编辑器才会恢复宽度；
            // 查找栏此刻就展开也仍是 0 宽的旧布局，所以推迟一拍再送动作。
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.sendFind(action, in: window)
            }
            return
        }
        sendFind(action, in: window)
    }

    /// 把查找动作送进窗口里真正的正文编辑器
    private func sendFind(_ action: NSTextFinder.Action, in window: NSWindow) {
        let current = window.firstResponder
        // 只认「正文编辑器」本身。侧栏搜索框 / 快速打开输入框的第一响应者是 NSTextField 的
        // field editor（也是 NSTextView 子类），以前 `as? NSTextView` 会把它当成查找目标：
        // 在搜索框里按 ⌘F，查找栏开在那个一行的输入框上，正文里什么也没发生。
        let tv: NSTextView
        if let editor = current as? EditorView.MarkTextView {
            tv = editor
        } else if let found = Self.findMarkTextView(in: window.contentView) {
            tv = found
            window.makeFirstResponder(found)
        } else {
            NSSound.beep()
            return
        }
        // AppKit 从 sender.tag 取具体动作
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        tv.performTextFinderAction(sender)
    }

    /// 查找动作该送给哪个候选窗口（纯逻辑，可无头自检）。
    /// `isDocument` 与候选列表一一对应，已经按「关键 → 主 → 登记顺序」排好；
    /// `preferred` 是 activeModel 对应的那一个 —— 关键窗口是面板时不能把动作丢给面板。
    static func pickDocumentIndex(isDocument: [Bool], preferred: Int?) -> Int? {
        let documents = isDocument.indices.filter { isDocument[$0] }
        guard !documents.isEmpty else { return nil }
        if let preferred, isDocument.indices.contains(preferred), isDocument[preferred] { return preferred }
        return documents.first
    }

    /// 关闭所有文档窗口（含未选中的标签页；标签页各自的 isVisible 可能为 false）。
    /// 先统一确认未保存内容，再逐个关闭全部目标文档窗口。
    func closeAllWindows() {
        var targets: [NSWindow] = []
        var seen = Set<ObjectIdentifier>()
        func collect(_ window: NSWindow?) {
            guard let window, controller(for: window) != nil else { return }
            if seen.insert(ObjectIdentifier(window)).inserted { targets.append(window) }
            for tab in window.tabbedWindows ?? [] { collect(tab) }
        }
        for c in controllers { collect(c.window) }
        for window in NSApp.windows where window.tabbingIdentifier == WindowManager.tabID { collect(window) }

        var dirtyModels: [DocumentModel] = []
        var dirtySeen = Set<ObjectIdentifier>()
        var previousSelection: [(group: NSWindowTabGroup, selected: NSWindow)] = []
        func rememberSelection(of window: NSWindow) {
            guard let group = window.tabGroup, let selected = group.selectedWindow else { return }
            guard !previousSelection.contains(where: { $0.group === group }) else { return }
            previousSelection.append((group, selected))
        }
        for window in targets {
            rememberSelection(of: window)
            guard let model = controller(for: window)?.model else { continue }
            guard model.isDirty, dirtySeen.insert(ObjectIdentifier(model)).inserted else { continue }
            dirtyModels.append(model)
        }
        var asked: [DocumentModel] = []
        for model in dirtyModels {
            guard let w = controllers.first(where: { $0.model === model })?.window else { continue }
            w.makeKeyAndOrderFront(nil)
            asked.append(model)
            if !model.confirmDiscard() {
                for entry in previousSelection { entry.group.selectedWindow = entry.selected }
                return
            }
        }
        for model in asked { model.commitDiscard() }
        // AppKit 中 performClose 只关闭单个标签页，且前面轮流置前确认后，未选中标签页的 isVisible 为 false；
        // 这里必须对所有仍在册的目标文档窗口直接调用 close()，否则未选中标签页会留存且已丢失脏标记与草稿。
        for window in targets where controller(for: window) != nil {
            window.close()
        }
    }

    /// 自动化模式使用：避免截图退出时弹保存确认
    func markAllClean() {
        for controller in controllers { controller.model.isDirty = false }
        mainModel?.isDirty = false
    }
}

// MARK: - 每窗口控制器（标题 / 关闭拦截 / delegate 转发）

final class WindowController: NSObject, NSWindowDelegate {
    let model: DocumentModel
    weak var window: NSWindow?
    private var originalDelegate: NSWindowDelegate?

    init(model: DocumentModel) { self.model = model }

    func attach(_ window: NSWindow) {
        self.window = window
        if !(window.delegate is WindowController) {
            originalDelegate = window.delegate
            window.delegate = self
        }
        WindowManager.shared.noteActive(model: model)
        refreshTitle()
    }

    func refreshTitle() {
        guard let window else { return }
        window.title = "\(model.displayName) — MarkWrite"
        window.isDocumentEdited = model.isDirty
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isDirty else { return true }
        guard model.confirmDiscard() else { return false }
        // 窗口真的关了，「不保存」到这里才算数：清掉脏标记与恢复草稿，
        // 否则下次启动会跳出来问「要恢复这份草稿吗」，恢复的正是用户刚丢弃的内容。
        model.commitDiscard()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            WindowManager.shared.windowClosed(window)
        }
        originalDelegate?.windowWillClose?(notification)
    }

    /// 记下「最后一次真正在前台写作的文档」：⇧⌘P 面板、保存面板等成为关键窗口时，
    /// ⌘S / 导出这类命令要靠它找回正确的文档。
    /// 顺便比对一次磁盘：从别的 App（编辑器 / git / 同步盘）切回来时，
    /// 正是文件最可能刚被改过的那一刻。
    func windowDidBecomeKey(_ notification: Notification) {
        WindowManager.shared.noteActive(model: model)
        model.checkExternalChange()
        originalDelegate?.windowDidBecomeKey?(notification)
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if originalDelegate?.responds(to: aSelector) ?? false { return originalDelegate }
        return super.forwardingTarget(for: aSelector)
    }
}
