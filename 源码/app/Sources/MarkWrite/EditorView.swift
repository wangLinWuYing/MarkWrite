import SwiftUI
import AppKit

// MARK: - 编辑器（NSTextView 封装：撤销、查找栏、滚动同步、只读、打字机、粘贴图片入库、语法高亮、行号、专注模式）

/// 行号列宽计算（纯函数，可无头自检）。
/// 10.5pt 等宽数字每字符约 7pt；右留 10pt 对齐正文，左留 2pt 余量。
enum GutterMetrics {
    static let hiddenWidth: CGFloat = 16
    static let baseWidth: CGFloat = 46

    static func width(showLineNumbers: Bool, lineCount: Int) -> CGFloat {
        guard showLineNumbers else { return hiddenWidth }
        let digits = String(max(1, lineCount)).count
        return max(baseWidth, 12 + CGFloat(digits) * 7)
    }
}

/// 状态栏「行 / 列 / 选中」文案（纯函数，可无头自检）。
/// 列号是按「可见字符」数出来的（一个 emoji 算一列、一个组合字符算一列），
/// 选中长度必须用同一个单位，否则选中一个 emoji 会显示「行 1, 列 1 · 选 2 字符」——
/// 同一行里两个数字互相矛盾，用户会以为选多了一个字。
enum CursorReadout {
    static func text(line: Int, column: Int, selectedCharacters: Int) -> String {
        var info = "行 \(max(1, line)), 列 \(max(1, column))"
        if selectedCharacters > 0 { info += " · 选 \(selectedCharacters) 字符" }
        return info
    }
}

struct EditorView: NSViewRepresentable {
    @ObservedObject var model: DocumentModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.borderType = .noBorder

        let textView = MarkTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        // 先定基础内边距，再设行号：showLineNumbers 的 didSet 会把左内边距加宽到 46，
        // 顺序反了会被这里的 16 覆盖回去，行号数字直接压在正文首字上。
        textView.textContainerInset = NSSize(width: 16, height: 14)
        textView.showLineNumbers = model.showLineNumbers
        textView.focusMode = model.focusMode
        let font = Self.resolvedFont(size: model.fontSize)
        textView.font = font
        textView.typingAttributes = [.font: font, .foregroundColor: NSColor.textColor]
        textView.backgroundColor = Self.resolvedBackground(colorScheme: colorScheme)
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.isEditable = model.editorEditable
        textView.isContinuousSpellCheckingEnabled = model.spellCheckEnabled
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.string = model.text

        scrollView.documentView = textView

        context.coordinator.appliedRevs[ObjectIdentifier(textView)] = model.textRevision
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.rebuildLineIndex()
        context.coordinator.observeFormatActions()
        context.coordinator.observeScroll()
        context.coordinator.observeScrollRequests()
        context.coordinator.observeInserts()
        textView.onPasteImage = { [weak coordinator = context.coordinator] data in
            coordinator?.model.insertPastedImage(data)
        }
        textView.lineNumberAt = { [weak coordinator = context.coordinator] index in
            coordinator?.lineNumber(forCharacter: index) ?? 1
        }
        textView.insideFenceAt = { [weak coordinator = context.coordinator] index in
            coordinator?.isInsideFence(atCharacter: index) ?? false
        }

        scrollView.contentView.postsBoundsChangedNotifications = true

        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
        }
        context.coordinator.applyFullHighlight(in: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MarkTextView else { return }
        context.coordinator.model = model
        let key = ObjectIdentifier(textView)
        let seen = context.coordinator.appliedRevs[key]
        if seen != model.textRevision {
            textView.string = model.text
            // 换文档必须清撤销栈，而且要清在「写完字符串之后」：NSTextView 是复用的，
            // 撤销动作挂在窗口的 undoManager 上，不清的话在新文档里按 ⌘Z 会执行上一个文档的
            // 替换区间 —— 轻则把旧文塞进新文，重则区间越界直接抛 NSRangeException。
            // 顺序也不能反：给 string 赋值本身也可能登记一条撤销，先清再写就会把它留下来，
            // 按一次 ⌘Z 直接把刚打开的文档换回上一篇。
            context.coordinator.resetUndoHistory(in: textView)
            context.coordinator.rebuildLineIndex()
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            context.coordinator.prepareForFreshDocument()
            if let sv = textView.enclosingScrollView {
                sv.contentView.scroll(to: .zero)
                sv.reflectScrolledClipView(sv.contentView)
            }
            context.coordinator.applyFullHighlight(in: textView)
            context.coordinator.appliedRevs[key] = model.textRevision
        }
        // 需要换肤 / 重绘时必须在写入新字体的同时重画，否则旧颜色会残留。
        // 比较放在 Coordinator 内部做：lastColorScheme 是它的私有状态，
        // 以前这里直接读 `context.coordinator.lastColorScheme`，private 挡住了编译。
        context.coordinator.syncAppearance(colorScheme)
        let editable = model.editorEditable
        if textView.isEditable != editable {
            textView.isEditable = editable
        }
        if textView.isContinuousSpellCheckingEnabled != model.spellCheckEnabled {
            textView.isContinuousSpellCheckingEnabled = model.spellCheckEnabled
        }
        if textView.focusMode != model.focusMode {
            textView.focusMode = model.focusMode
        }
        if textView.showLineNumbers != model.showLineNumbers {
            textView.showLineNumbers = model.showLineNumbers
        }
        let font = Self.resolvedFont(size: model.fontSize)
        if textView.font?.pointSize != model.fontSize || textView.font?.fontName != font.fontName {
            textView.font = font
            textView.typingAttributes = [.font: font, .foregroundColor: NSColor.textColor]
            // 字号变了行高也变了，行号与行号列的绘制要重排
            textView.needsDisplay = true
        }
        let targetBg = Self.resolvedBackground(colorScheme: colorScheme)
        if textView.backgroundColor != targetBg {
            textView.backgroundColor = targetBg
        }
    }

    private static func resolvedFont(size: CGFloat) -> NSFont {
        switch Prefs.editorFontStyle {
        case .sans:
            return NSFont(name: "PingFang SC", size: size) ?? NSFont.systemFont(ofSize: size, weight: .regular)
        case .serif:
            return NSFont(name: "Songti SC", size: size + 1) ?? NSFont.systemFont(ofSize: size, weight: .regular)
        case .mono:
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    private static func resolvedBackground(colorScheme: ColorScheme) -> NSColor {
        if Prefs.porcelainPaperBackground && colorScheme == .light {
            return NSColor(calibratedRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
        }
        return .textBackgroundColor
    }

    // MARK: - 文本视图（拦截图片粘贴 → 自动入库；列表续行 / 缩进；行号；专注模式）

    final class MarkTextView: NSTextView {
        /// 独立撤销栈：NSTextView 默认借用窗口的 undoManager，于是侧栏搜索框、快速打开面板里
        /// 打的字和正文混在同一份历史里——回到正文按 ⌘Z，撤销掉的是刚才的搜索词。
        /// 注意：NSTextView 登记撤销走的是 delegate `undoManager(for:)`（见 Coordinator），
        /// 只重写属性在某些系统版本上不生效，所以这里同时保留属性，供菜单按第一响应者取值。
        let ownUndoManager: UndoManager = {
            let m = UndoManager()
            m.levelsOfUndo = 300      // 不限层数在几十万字的稿子上会一路吃内存
            return m
        }()
        override var undoManager: UndoManager? { ownUndoManager }

        var onPasteImage: ((Data) -> Void)?
        var focusMode: Bool = false { didSet { needsDisplay = true } }
        var showLineNumbers: Bool = false { didSet { adjustGutter(); needsDisplay = true } }

        /// 由 Coordinator 注入：字符位置 → 行号（基于增量维护的 lineStarts 二分）
        var lineNumberAt: ((Int) -> Int)?
        /// 由 Coordinator 注入：字符位置是否位于 ``` / ~~~ 围栏内（围栏行索引二分）
        var insideFenceAt: ((Int) -> Bool)?

        /// 当前文档行数（只用来算行号列要几位数）
        private var gutterLineCount: Int = 1

        /// 行号列宽：随行数位数增长（9999 行以内保持 46，超过后放宽，避免数字被左边界裁掉）。
        /// 例：5 位数（10000 行）时 12 + 5×7 = 47pt，6 位数 54pt。
        private var gutterWidth: CGFloat {
            GutterMetrics.width(showLineNumbers: showLineNumbers, lineCount: gutterLineCount)
        }

        private func adjustGutter() {
            let target = gutterWidth
            // 宽度没变就别碰 textContainerInset：赋值会让排版整体失效重排，长稿里代价很大
            guard abs(textContainerInset.width - target) > 0.5 else { return }
            textContainerInset.width = target
        }

        /// 行数变化时由 Coordinator 调用：只有位数变了才重排行号列。
        /// 行号列宽以前是个常量 46，行数上万之后 5 位数字在 46pt 里放不下，
        /// x 被 max(2, …) 钳在 2，前几位直接画到视图外——行号从 10xx 开始就只看得见尾数。
        func updateGutter(lineCount: Int) {
            let clamped = max(1, lineCount)
            guard clamped != gutterLineCount else { return }
            let oldDigits = String(gutterLineCount).count
            gutterLineCount = clamped
            guard showLineNumbers, String(clamped).count != oldDigits else { return }
            adjustGutter()
            needsDisplay = true
        }

        private static let cachedLineNumberAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        private func drawLineNumbers() {
            guard let lm = layoutManager, let tc = textContainer else { return }
            let ns: NSString = textStorage?.mutableString ?? (string as NSString)
            let attrs = Self.cachedLineNumberAttrs
            guard ns.length > 0 else {
                let num = "1"
                let size = (num as NSString).size(withAttributes: attrs)
                let x = max(2, gutterWidth - 10 - size.width)
                num.draw(at: NSPoint(x: x, y: textContainerInset.height + 2), withAttributes: attrs)
                return
            }
            let visibleGlyphs = lm.glyphRange(forBoundingRect: visibleRect, in: tc)
            guard visibleGlyphs.length > 0 else { return }
            let gWidth = gutterWidth
            let insetH = textContainerInset.height
            var glyph = visibleGlyphs.location
            let endGlyph = visibleGlyphs.location + visibleGlyphs.length
            while glyph < endGlyph {
                var fragGlyphRange = NSRange(location: 0, length: 0)
                let fragRect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragGlyphRange)
                let fragCharIndex = lm.characterIndexForGlyph(at: glyph)
                // O(1) 行首判断：首字符或前一 UTF-16 单元是 LF/CR
                let isLogicalLineStart = fragCharIndex == 0
                    || ns.character(at: fragCharIndex - 1) == 10
                    || ns.character(at: fragCharIndex - 1) == 13
                if isLogicalLineStart {
                    let lineNumber = lineNumberAt?(fragCharIndex) ?? 1
                    let num = String(lineNumber)
                    let size = (num as NSString).size(withAttributes: attrs)
                    let y = fragRect.minY + insetH
                    let x = max(2, gWidth - 10 - size.width)
                    num.draw(at: NSPoint(x: x, y: y + (fragRect.height - size.height) / 2), withAttributes: attrs)
                }
                glyph = max(fragGlyphRange.upperBound, glyph + 1)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if showLineNumbers && dirtyRect.minX <= gutterWidth + 2 {
                drawLineNumbers()
            }
            guard focusMode, isEditable else { return }
            let ns: NSString = textStorage?.mutableString ?? (string as NSString)
            guard ns.length > 0 else { return }
            let paraRange = ns.paragraphRange(for: selectedRange())
            guard let lm = layoutManager, let tc = textContainer else { return }
            let gr = lm.glyphRange(forCharacterRange: paraRange, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: gr, in: tc)
            guard rect.height > 0 else { return }
            rect.origin.x = 0
            rect.size.width = bounds.width
            rect.origin.y += textContainerOrigin.y
            NSColor.systemBlue.withAlphaComponent(0.05).setFill()
            rect.fill()
        }

        override func paste(_ sender: Any?) {
            guard isEditable else { super.paste(sender); return }
            let pb = NSPasteboard.general
            // 从 Word / Excel / 网页复制带图的正文时，剪贴板里同时有富文本和图片。
            // 以前一律先看图片，文字被静默丢掉，只留下一张图；后来加了「有富文本就不当图片」，
            // 结果从浏览器「拷贝图像」也走不通了——浏览器拷贝图片时剪贴板同样带 public.html，
            // 于是图片被当成空文本粘进去，什么也没有。
            // 判据改成看纯文本：只有「没有任何文本」或「文本只是一个路径/URL」时才按图片处理；
            // Word/Excel 复制正常正文时纯文本是有内容的，不会被误吞。
            let plain = (pb.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let looksLikePath = !plain.isEmpty && !plain.contains("\n")
                && (plain.hasPrefix("/") || plain.hasPrefix("file://") || plain.hasPrefix("http://") || plain.hasPrefix("https://"))
            if plain.isEmpty || looksLikePath, let data = Self.imagePNGData(from: pb) {
                onPasteImage?(data)
                return
            }
            super.paste(sender)
        }

        private static func imagePNGData(from pb: NSPasteboard) -> Data? {
            if let png = pb.data(forType: .png) { return png }
            if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
                return rep.representation(using: .png, properties: [:])
            }
            return nil
        }

        override func insertNewline(_ sender: Any?) {
            guard isEditable else { super.insertNewline(sender); return }
            let sel = selectedRange()
            guard sel.length == 0 else { super.insertNewline(sender); return }
            // 直接问坐标器的围栏行索引（二分），不再在每次回车时把光标前的全文逐行扫一遍：
            // 长稿里回车要停一下，就是这一步 O(n) 造成的。索引未建立时回退到全文扫描。
            let fence = insideFenceAt?(sel.location) ?? ListContinuation.insideFence(string, cursorLocation: sel.location)
            if let action = ListContinuation.analyze(string, cursorLocation: sel.location, insideFence: fence) {
                if let ins = action.insertText {
                    // 只调 insertText：它内部会走一遍 shouldChangeText 登记撤销，并自己发 textDidChange。
                    // 以前外面还先手调了一次 shouldChangeText，于是同一次回车登记了两组撤销，
                    // 按 ⌘Z 第一下看起来什么也没发生（只是退掉了那个空组），要按两下才真正退掉。
                    insertText(ins, replacementRange: sel)
                    return
                }
                if let r = action.exitPrefixRange {
                    // 退出列表：这里是自己动 textStorage，所以必须按「shouldChangeText → 改 → didChangeText」
                    // 三步走，撤销才算一次；且 didChangeText 必须在 setSelectedRange 之前，状态栏行列号才不滞后。
                    if shouldChangeText(in: r, replacementString: "\n") {
                        textStorage?.replaceCharacters(in: r, with: "\n")
                        didChangeText()
                        setSelectedRange(NSRange(location: r.location + 1, length: 0))
                    }
                    return
                }
            }
            super.insertNewline(sender)
        }

        override func insertTab(_ sender: Any?) {
            guard isEditable else { super.insertTab(sender); return }
            let sel = selectedRange()
            if sel.length > 0 { indentSelection(outdent: false); return }
            let info = ListContinuation.lineInfo(string, cursorLocation: sel.location)
            let fence = insideFenceAt?(sel.location) ?? ListContinuation.insideFence(string, cursorLocation: sel.location)
            guard info.isList, !fence else { super.insertTab(sender); return }
            if shouldChangeText(in: NSRange(location: info.lineStart, length: 0), replacementString: "  ") {
                textStorage?.replaceCharacters(in: NSRange(location: info.lineStart, length: 0), with: "  ")
                didChangeText()
                setSelectedRange(NSRange(location: sel.location + 2, length: 0))
            }
        }

        override func insertBacktab(_ sender: Any?) {
            let sel = selectedRange()
            guard isEditable else { super.insertBacktab(sender); return }
            if sel.length > 0 { indentSelection(outdent: true); return }
            let info = ListContinuation.lineInfo(string, cursorLocation: sel.location)
            let fence = insideFenceAt?(sel.location) ?? ListContinuation.insideFence(string, cursorLocation: sel.location)
            guard info.isList, !fence else { super.insertBacktab(sender); return }
            let ns = string as NSString
            let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
            let line = ns.substring(with: lineRange)
            let lineEnd = lineRange.location + (line as NSString).length - (line.hasSuffix("\n") ? 1 : 0)
            var remove = 0
            while remove < 2, lineRange.location + remove < lineEnd {
                let ch = ns.character(at: lineRange.location + remove)
                if ch == 32 || ch == 9 { remove += 1 } else { break }
            }
            if remove > 0, shouldChangeText(in: NSRange(location: lineRange.location, length: remove), replacementString: "") {
                textStorage?.replaceCharacters(in: NSRange(location: lineRange.location, length: remove), with: "")
                didChangeText()
                setSelectedRange(NSRange(location: max(lineRange.location, sel.location - remove), length: 0))
            }
        }

        /// 选中整段后 Tab / ⇧Tab：整块缩进或反缩进。
        /// 以前 Tab 在有选区时直接交给 NSTextView，等于「用一个制表符替换掉选中的整段文字」——
        /// 想给几行列表加缩进，一按 Tab 内容就没了（⌘Z 才救得回来）。
        /// 空行不加缩进（不然整段尾部会多出几行空白），反缩进最多退 2 格，与列表缩进一致。
        private func indentSelection(outdent: Bool) {
            let ns = string as NSString
            let sel = selectedRange()
            guard ns.length > 0 else { return }
            let startLineRange = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            // 选区右端正好落在下一行行首时，不把下一行算进来
            let rawEnd = sel.location + sel.length
            let endProbe = (rawEnd > sel.location && rawEnd <= ns.length && rawEnd > 0
                            && ns.character(at: rawEnd - 1) == 10) ? rawEnd - 1 : min(rawEnd, ns.length)
            let endLineRange = ns.lineRange(for: NSRange(location: min(endProbe, ns.length), length: 0))
            let blockStart = startLineRange.location
            let blockLen = endLineRange.location + endLineRange.length - blockStart
            guard blockLen > 0 else { return }
            let block = ns.substring(with: NSRange(location: blockStart, length: blockLen))
            let result = ListContinuation.indentBlock(block, outdent: outdent)
            guard result.text != block else { return }
            guard shouldChangeText(in: NSRange(location: blockStart, length: blockLen), replacementString: result.text) else { return }
            textStorage?.replaceCharacters(in: NSRange(location: blockStart, length: blockLen), with: result.text)
            didChangeText()
            // 选区跟着缩进走：起点随首行位移并钳制到块首，终点随整块累计位移，
            // 避免选区从第 0 列开始反缩进时向右溢出到下一未选中的行。
            let newStart = max(blockStart, sel.location + result.firstLineDelta)
            let newEnd = max(newStart, sel.location + sel.length + result.totalDelta)
            let limit = max(0, (string as NSString).length - newStart)
            setSelectedRange(NSRange(location: newStart, length: min(newEnd - newStart, limit)))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var model: DocumentModel
        /// 文本视图 → 已同步的修订号。一个 Coordinator 只服务一个 NSTextView，
        /// 但阅读模式切换时视图可能被重建，用字典兜住新旧实例，避免重建后不刷新。
        var appliedRevs: [ObjectIdentifier: Int] = [:]
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        private var formatObserver: NSObjectProtocol?
        private var scrollObserver: NSObjectProtocol?
        private var scrollRequestObserver: NSObjectProtocol?
        private var insertObserver: NSObjectProtocol?
        private var lineStarts: [Int] = [0]
        /// 围栏标记行（1-based、升序）：``` / ~~~ 开头的行。增量维护，
        /// 用来 O(log n) 求出「某行开头是否在围栏内」，不再每次按键从头扫全文。
        private var fenceLines: [Int] = []
        /// 围栏索引是否可用。空表既可能是「全文没有围栏」，也可能是「还没建」，
        /// 用 isEmpty 判断会让无围栏的长文档每次按键都全文重扫一遍。
        private var fenceIndexValid = false
        /// 最近一次 shouldChangeTextIn 记录下来的精确编辑区间（O(1) 变更范围）
        private var pendingEdit: (range: NSRange, newLen: Int, lengthBefore: Int)?
        private var suppressEditorScrollUntil: Date = .distantPast
        private var lastReportedLine: Int = 0
        /// 上次高亮所处的明暗外观：换肤后必须整篇重画，否则旧颜色会一直留着
        private var lastColorScheme: ColorScheme?

        init(model: DocumentModel) {
            self.model = model
            super.init()
        }

        deinit {
            if let observer = formatObserver { NotificationCenter.default.removeObserver(observer) }
            if let observer = scrollObserver { NotificationCenter.default.removeObserver(observer) }
            if let observer = scrollRequestObserver { NotificationCenter.default.removeObserver(observer) }
            if let observer = insertObserver { NotificationCenter.default.removeObserver(observer) }
        }

        // MARK: 文本代理

        /// updateNSView 每次都调，所以比较放在这里（lastColorScheme 是本类的私有状态，
        /// 外面读不到）。系统 / 应用外观真的变了才整篇重新着色 —— 动态色是按外观求值的，
        /// 已经写进属性里的颜色不会自己刷新，不重画的话旧配色会一直留着。
        func syncAppearance(_ scheme: ColorScheme) {
            guard lastColorScheme != scheme else { return }
            lastColorScheme = scheme
            guard let tv = textView else { return }
            applyFullHighlight(in: tv)
            // 行号列是自绘的，颜色取自 textColor，也要跟着重画
            tv.needsDisplay = true
        }

        /// NSTextView 登记撤销操作的官方入口是 delegate，而不是 responder 属性链。
        func undoManager(for view: NSTextView) -> UndoManager? {
            (view as? MarkTextView)?.ownUndoManager
        }

        /// 变更发生前回调：记下精确的替换区间，省掉每次按键的全文逐字符比对
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            pendingEdit = (affectedCharRange,
                           (replacementString ?? "").utf16.count,
                           textView.textStorage?.length ?? (textView.string as NSString).length)
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            // 先把这次登记的编辑区间取出来并清空：下面提前 return 时若把它留着，
            // 过期的区间会留到下一次 textDidChange，被误当成那一次的真实改动。
            let edit = pendingEdit
            pendingEdit = nil
            // 输入法组合中（marked text）：拼音还没上屏，不能写进模型、不能改写高亮属性，
            // 否则草稿里会存进半截拼音，候选窗也会被打断。等真正提交时系统会再发一次 textDidChange。
            guard !tv.hasMarkedText() else { return }
            let oldText = model.text
            let newText = tv.string
            let oldNS = oldText as NSString
            let newNS = newText as NSString

            // 变更区间：常规输入直接取 delegate 记下的精确区间（O(1)）；
            // 输入法上屏、程序化替换等「模型还停在旧文本」的情况才退回全文比对。
            // 以前每按一个键都跑两遍全文逐字符比较，几十万字的稿子敲一个字要几十毫秒——长文打字发滞的根因。
            var changedRange: NSRange
            var oldLen = -1
            var newLen = 0
            if let pe = edit, pe.lengthBefore == oldNS.length,
               pe.range.location >= 0, pe.range.location + pe.range.length <= oldNS.length,
               newNS.length == oldNS.length - pe.range.length + pe.newLen {
                let p0 = pe.range.location
                oldLen = min(pe.range.length, oldNS.length - p0)
                newLen = pe.newLen
                changedRange = NSRange(location: p0, length: max(oldLen, newLen))
            } else {
                // 输入法上屏走这里：组合期间文本框里是带 marked 属性的拼音、模型里没有，
                // 长度基线永远对不上，快路径的验证必然失败。但这条路上**不能重建围栏索引**——
                // rebuildFenceLines 要为每一行 substring + trimming，几十万字的长稿里
                // 每上屏一个词就扫一遍全文，拼音输入会明显发滞。改成和快路径一样按行区间增量更新。
                let span = SyntaxHighlighter.changedSpan(old: oldText, new: newText)
                oldLen = span.oldLength
                newLen = span.newLength
                changedRange = NSRange(location: span.location, length: max(span.oldLength, span.newLength))
            }

            let p = min(max(0, changedRange.location), oldNS.length)
            // 行号必须在改行索引「之前」用旧索引算：applyLineIndexEdit 之后 lineStarts 已经是新文本的，
            // 拿它去查旧位置会得到错的行号（换行前后的差异会越滚越大）。
            let oldFirst = lineNumber(forCharacter: p)
            let oldLast = oldLen >= 0 ? lineNumber(forCharacter: p + oldLen) : oldFirst

            applyLineIndexEdit(oldText: oldText, newText: newText, changedRange: changedRange)
            model.text = newText
            // 关键：model.text 的 didSet 会 textRevision += 1。这里不同步已应用修订号，
            // 下一次 updateNSView 就会误判成“文档被外部替换”，把光标重置到 (0,0)、滚回顶部并全文重高亮。
            // 编辑器的内容已经是新的，直接认领这个修订号即可。
            appliedRevs[ObjectIdentifier(tv)] = model.textRevision

            // 改之前这段里有没有围栏标记行（删掉一条 ``` 时，改完之后已经查不到了，必须提前记下）
            let oldHadFence = !fenceIndexValid || hasFenceLine(inFirst: oldFirst, last: oldLast)
            let newFirst = lineNumber(forCharacter: p)
            let newLast = lineNumber(forCharacter: p + newLen)
            // 改之后也要看：插入一条 ``` 同样会翻转后面所有行的配对结果。
            // 只有真的动到标记行才重建配对表；否则按行数差平移行号即可。
            let newHasFence = linesContainFenceMarker(from: newFirst, to: newLast, in: newNS)
            updateFenceLines(in: newNS, oldLast: oldLast, delta: newLast - oldLast,
                             rebuild: oldHadFence || newHasFence)
            applyHighlight(changedRange: changedRange, in: tv, fenceChanged: oldHadFence || newHasFence)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            // 组合态里候选窗上下移动也会改选区，这时不要更新状态栏、更不要滚动视口
            guard !tv.hasMarkedText() else { return }
            let ns: NSString = tv.textStorage?.mutableString ?? (tv.string as NSString)
            let sel = tv.selectedRange()
            let loc = min(sel.location, ns.length)
            let line = lineNumber(forCharacter: loc)
            // 列号按「可见字符」数：UTF-16 计数会把一个 emoji 算成两列，光标明明在第 5 个字
            // 状态栏却显示第 6 列；遇到组合字符也一样对不上。
            let lineStart = lineStarts[min(max(0, line - 1), max(0, lineStarts.count - 1))]
            let lineText = ns.substring(with: NSRange(location: lineStart, length: max(0, loc - lineStart)))
            let column = lineText.count + 1
            // 选中长度也按可见字符数：以前直接用 sel.length（UTF-16），
            // 选中一个 emoji 会显示「选 2 字符」，和同一行的列号单位打架。
            var selectedCharacters = 0
            if sel.length > 0 {
                let selStart = min(sel.location, ns.length)
                let selLen = min(sel.length, ns.length - selStart)
                selectedCharacters = ns.substring(with: NSRange(location: selStart, length: selLen)).count
            }
            let info = CursorReadout.text(line: line, column: column, selectedCharacters: selectedCharacters)
            NotificationCenter.default.post(name: .mwCursorMoved, object: model, userInfo: ["info": info])
            // 大纲高亮以前只跟着「滚动」走：用键盘上下移动光标、或者点一下正文里的
            // 另一个小节时，视口没动，侧栏的高亮就停在原处 —— 看起来像是没反应。
            // 光标所在行同样是最可靠的「当前小节」依据。
            model.updateActiveOutline(line: line)
            if model.focusMode {
                tv.needsDisplay = true
            }
            if model.typewriterMode {
                centerCursor()
            }
        }

        // MARK: 打字机模式（光标行视口居中）

        private func centerCursor() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer,
                  let sv = tv.enclosingScrollView else { return }
            let sel = tv.selectedRange()
            let glyphRange = lm.glyphRange(forCharacterRange: sel, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            rect.origin.y += tv.textContainerOrigin.y
            let visible = tv.visibleRect
            var target = rect.midY - visible.height / 2
            let contentHeight = sv.documentView?.bounds.height ?? 0
            target = max(0, min(target, max(0, contentHeight - visible.height)))
            sv.contentView.scroll(to: NSPoint(x: 0, y: target))
            sv.reflectScrolledClipView(sv.contentView)
        }

        // MARK: 行索引（滚动同步用）

        /// 程序化换掉整篇文本后重置撤销历史（预览/阅读模式切换、打开新文档都走这里）
        func resetUndoHistory(in tv: NSTextView) {
            tv.undoManager?.removeAllActions()
            tv.breakUndoCoalescing()
        }

        func rebuildLineIndex() {
            guard let tv = textView else {
                lineStarts = [0]
                return
            }
            let ns = tv.string as NSString
            var starts = [0]
            var i = 0
            while i < ns.length {
                let r = ns.range(of: "\n", options: [], range: NSRange(location: i, length: ns.length - i))
                if r.location == NSNotFound { break }
                starts.append(r.location + 1)
                i = r.location + 1
            }
            lineStarts = starts
            // 行号列宽随位数变化（上万行的稿子要放宽，否则数字被裁）
            (tv as? MarkTextView)?.updateGutter(lineCount: starts.count)
            // 围栏行索引跟行索引一起重建：两者必须同步，否则围栏状态会停在旧行号上
            rebuildFenceLines(in: ns)
        }

        /// 编辑后增量维护行索引：只扫描变更区间，尾部条目整体平移
        func applyLineIndexEdit(oldText: String, newText: String, changedRange: NSRange) {
            guard !lineStarts.isEmpty else { rebuildLineIndex(); return }
            let oldLength = (oldText as NSString).length
            let newLength = (newText as NSString).length
            guard newLength != oldLength || changedRange.length > 0 else { return }
            let p = changedRange.location
            let suffixLen = max(oldLength, newLength) - p - changedRange.length
            let so = oldLength - suffixLen      // 旧文本被删区间 [p, so)
            let sn = newLength - suffixLen      // 新文本新增区间 [p, sn)
            let delta = newLength - oldLength
            guard p >= 0, p <= so, p <= sn, so <= oldLength, sn <= newLength else { rebuildLineIndex(); return }

            // 行首条目值域 (p, so] 的全部删除
            var lo = 0, hi = lineStarts.count
            while lo < hi { let mid = (lo + hi) / 2; if lineStarts[mid] <= p { lo = mid + 1 } else { hi = mid } }
            let rmLo = lo
            lo = rmLo; hi = lineStarts.count
            while lo < hi { let mid = (lo + hi) / 2; if lineStarts[mid] <= so { lo = mid + 1 } else { hi = mid } }
            let rmHi = lo
            if rmLo < rmHi { lineStarts.removeSubrange(rmLo..<rmHi) }

            // 尾部条目平移 delta
            if delta != 0 {
                for i in rmLo..<lineStarts.count { lineStarts[i] += delta }
            }

            // 新增区间内的行首
            var inserted: [Int] = []
            if sn > p {
                let nq = newText as NSString
                var q = p
                while q < sn {
                    let r = nq.range(of: "\n", options: [], range: NSRange(location: q, length: sn - q))
                    if r.location == NSNotFound { break }
                    inserted.append(r.location + 1)
                    q = r.location + 1
                }
            }
            if !inserted.isEmpty {
                lineStarts.insert(contentsOf: inserted, at: rmLo)
            }
            // 行数跨过 10 / 100 / 1000 / 10000 时行号列要变宽；位数没变则只做一次整数比较
            (textView as? MarkTextView)?.updateGutter(lineCount: lineStarts.count)
        }

        func lineNumber(forCharacter index: Int) -> Int {
            if lineStarts.isEmpty { return 1 }
            var lo = 0
            var hi = lineStarts.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lineStarts[mid] <= index { lo = mid } else { hi = mid - 1 }
            }
            return lo + 1
        }

        // MARK: 围栏行索引

        private func lineRange(ofLine line: Int, in ns: NSString) -> NSRange {
            guard !lineStarts.isEmpty else { return NSRange(location: 0, length: ns.length) }
            let idx = min(max(0, line - 1), lineStarts.count - 1)
            let start = min(lineStarts[idx], ns.length)
            let end = idx + 1 < lineStarts.count ? min(lineStarts[idx + 1], ns.length) : ns.length
            return NSRange(location: start, length: max(0, end - start))
        }

        /// 零分配围栏索引重建：先按 UTF-16 跳过前导空格检查首字符是否为 `` ` `` 或 `~`，跳过 99% 普通行。
        func rebuildFenceLines(in ns: NSString) {
            fenceIndexValid = true
            fenceLines.removeAll(keepingCapacity: true)
            let total = max(1, lineStarts.count)
            var candidates: [(line: Int, text: String)] = []
            for line in 1...total {
                let lr = lineRange(ofLine: line, in: ns)
                let end = lr.location + lr.length
                var p = lr.location
                while p < end {
                    let ch = ns.character(at: p)
                    if ch == 32 || ch == 9 { p += 1 } else { break }
                }
                guard p < end else { continue }
                let first = ns.character(at: p)
                if first == 96 || first == 126 { // '`' or '~'
                    candidates.append((line, fenceText(ns, lr)))
                }
            }
            guard !candidates.isEmpty else { return }
            let paired = FencePairing.pairingLines(candidates.map(\.text))
            fenceLines.reserveCapacity(paired.count)
            for idx in paired {
                fenceLines.append(candidates[idx].line)
            }
        }

        /// 编辑后同步围栏配对表。
        /// 配对是全局性质的（一处标记翻转会波及后面所有行），所以「动到了标记行」就直接重建；
        /// 只改正文时表里只有行号要按 delta 平移，不需要重扫全文。
        private func updateFenceLines(in ns: NSString, oldLast: Int, delta: Int, rebuild: Bool) {
            // 索引还没建立时不能「增量」：空表会被当成「全文没有围栏」，
            // 删掉一行 ``` 之后旧的开栏状态就此丢失，后面的代码块全变成正文。
            guard fenceIndexValid, !rebuild else { rebuildFenceLines(in: ns); return }
            guard delta != 0 else { return }
            // 第一个「位于替换点之后」的条目开始整体平移
            var lo = 0, hi = fenceLines.count
            while lo < hi { let mid = (lo + hi) / 2; if fenceLines[mid] <= oldLast { lo = mid + 1 } else { hi = mid } }
            for i in lo..<fenceLines.count { fenceLines[i] += delta }
        }

        /// 某行当前所属的「开栏标记行」行号（1-based）；不在围栏内返回 nil。
        /// fenceLines 成对出现：二分得到该行前面有几条配对标记，奇数则它前面那条就是开栏行。
        private func openFenceLine(atLine line: Int) -> Int? {
            guard fenceIndexValid else { return nil }
            var lo = 0, hi = fenceLines.count
            while lo < hi { let mid = (lo + hi) / 2; if fenceLines[mid] < line { lo = mid + 1 } else { hi = mid } }
            guard lo % 2 == 1 else { return nil }
            return fenceLines[lo - 1]
        }

        /// 某一行是否落在围栏内部（闭合栏那一行本身也算栏内）
        private func isLineInFence(_ line: Int) -> Bool {
            openFenceLine(atLine: line) != nil
        }

        /// 新区间里有没有围栏标记行（在「新文本」上直接扫，不依赖还没更新的配对表）。
        /// 只有动到标记行才需要重建配对表；只改正文时按行数平移即可。
        private func linesContainFenceMarker(from firstLine: Int, to lastLine: Int, in ns: NSString) -> Bool {
            let lo = max(1, min(firstLine, lastLine))
            let hi = min(max(firstLine, lastLine), max(1, lineStarts.count))
            guard lo <= hi else { return false }
            var line = lo
            while line <= hi {
                if FencePairing.marker(in: fenceText(ns, lineRange(ofLine: line, in: ns))) != nil { return true }
                line += 1
            }
            return false
        }

        /// 字符位置是否在围栏代码块内（回车续行 / Tab 缩进的判断入口）。
        /// 以前这里判断的是「围栏语言 != nil」——裸 ``` / ~~~ 没有语言，返回值就是 nil，
        /// 于是无语言代码块里的 `- 项` 按回车会续出列表符、按 Tab 会在代码行首插空格。
        func isInsideFence(atCharacter index: Int) -> Bool {
            guard let tv = textView else { return false }
            let ns = tv.string as NSString
            if !fenceIndexValid { rebuildFenceLines(in: ns) }
            return isLineInFence(lineNumber(forCharacter: index))
        }

        // MARK: 滚动同步

        func observeScroll() {
            guard let clip = scrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in
                self?.editorDidScroll()
            }
        }

        func observeScrollRequests() {
            scrollRequestObserver = NotificationCenter.default.addObserver(
                forName: .mwScrollEditorToLine, object: nil, queue: .main
            ) { [weak self] note in
                guard let self,
                      let m = note.object as? DocumentModel, m === self.model,
                      let line = note.userInfo?["line"] as? Int else { return }
                self.scrollEditor(toLine: line)
            }
        }

        private func editorDidScroll() {
            let line = topVisibleLine()
            model.updateActiveOutline(line: line)
            guard model.syncScrollEnabled, !model.readingMode else { return }
            guard Date() >= suppressEditorScrollUntil else { return }
            // 视图被复用时会先收到一次 bounds 通知（此刻 lastReportedLine 还是 0），
            // 不排除掉就会在整个窗口刚刚出现时把预览顺手拽到第 1 行。
            // 注意不能把 line == 1 一并排除：用户滚回文首时预览也要跟着回到顶部。
            guard line != lastReportedLine, !(lastReportedLine == 0 && line == 1) else { return }
            lastReportedLine = line
            model.editorDidScroll(toLine: line)
        }

        private func topVisibleLine() -> Int {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return 1 }
            let visible = tv.visibleRect
            let point = NSPoint(x: 0, y: visible.minY - tv.textContainerOrigin.y)
            let glyphIndex = lm.glyphIndex(for: point, in: tc)
            let charIndex = lm.characterIndexForGlyph(at: glyphIndex)
            return lineNumber(forCharacter: charIndex)
        }

        func scrollEditor(toLine line: Int) {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            let ns = tv.string as NSString
            let target: Int
            if lineStarts.isEmpty {
                target = 0
            } else {
                let idx = min(max(0, line - 1), lineStarts.count - 1)
                target = min(lineStarts[idx], ns.length)
            }
            // 只滚视图不移动插入点的话，下一次敲键盘 NSTextView 会自己滚回旧光标处，
            // 表现为「刚跳过去又弹回来」，而且字写在了看不见的地方。
            tv.setSelectedRange(NSRange(location: target, length: 0))
            let glyphRange = lm.glyphRange(forCharacterRange: NSRange(location: target, length: 0), actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            rect.origin.y += tv.textContainerOrigin.y
            suppressEditorScrollUntil = Date().addingTimeInterval(0.35)
            lastReportedLine = line
            if let sv = tv.enclosingScrollView {
                sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, rect.minY - 8)))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }

        // MARK: 语法高亮（受影响行重置基础色 + 逐行着色 + 属性变更通知）

        func applyHighlight(changedRange: NSRange, in tv: NSTextView, full: Bool = false,
                            fenceChanged: Bool? = nil) {
            guard let storage = tv.textStorage else { return }
            let ns: NSString = storage.mutableString
            guard ns.length > 0 else { return }
            let safeLoc = min(max(0, changedRange.location), ns.length)
            let safeLen = min(changedRange.length, ns.length - safeLoc)
            guard safeLen >= 0 else { return }
            let dirty = ns.lineRange(for: NSRange(location: safeLoc, length: safeLen))
            // 受影响行里有没有围栏标记：有的话围栏状态会「翻转」，它后面的行也得重画。
            // 现在用二分查围栏行索引，只有可能翻转时才往前延伸到配对围栏；
            // 以前每个按键都要把脏行逐行扫一遍、再一路扫到文末。
            let dirtyFirst = lineNumber(forCharacter: dirty.location)
            let dirtyLast = lineNumber(forCharacter: max(dirty.location, dirty.location + dirty.length - 1))
            let togglesFence = fenceChanged ?? hasFenceLine(inFirst: dirtyFirst, last: dirtyLast)
            // 不能叫 lineRange：会遮蔽下面要用的 lineRange(ofLine:in:) 方法，
            // 编译器把 `lineRange(ofLine: openLine, in: ns)` 当成「调用一个 NSRange」
            let affected = togglesFence ? extendedFenceRange(in: ns, from: dirty) : dirty

            // 受影响区间开头所处的围栏语言：二分查围栏行索引即可，
            // 以前是从第 0 行一路扫到这里——文末敲一个字就要把全文扫一遍，长稿打字卡顿的主因。
            // 全文重画（换肤 / 换文档）时围栏索引必须重算，且要在取状态之前；
            // 平时索引由 textDidChange 增量维护，这里只兜「索引还没建立」这一种情况。
            if full || !fenceIndexValid { rebuildFenceLines(in: ns) }
            var states: [(range: NSRange, lang: String?)] = []
            let startLine = lineNumber(forCharacter: affected.location)
            // 区间开头如果已经在某个围栏内部，先把它所属的开栏标记取出来。
            // 开栏行自己不会被这里算进来（openFenceLine 只找「本行之前」的标记），
            // 所以区间正好从开栏行开始时，下面循环会把那一行当成普通开栏处理，状态不会错。
            var open: FencePairing.Marker?
            var lang: String?
            if let openLine = openFenceLine(atLine: startLine) {
                let openText = fenceText(ns, lineRange(ofLine: openLine, in: ns))
                open = FencePairing.marker(in: openText)
                lang = SyntaxHighlighter.fenceLanguage(openText)
            }
            // 从行首开始逐行走，不能从 affected.location 直接开始：
            // 那里若落在被自动折行的长行中间，lineRange 会给出「片段」而不是整行，
            // 高亮按半行算，后续 token 位置全对不上（P2-14 的成因）。
            var pos = ns.lineRange(for: NSRange(location: min(affected.location, ns.length), length: 0)).location
            // 再扫受影响区间本身。配对规则与 FencePairing 完全一致：
            // 栏内的 ``` 只要不是合法的闭合（同字符、不短于开栏、无语言），就只当代码内容。
            while pos < ns.length && pos < affected.location + affected.length {
                let lr = ns.lineRange(for: NSRange(location: pos, length: 0))
                let tt = fenceText(ns, lr)
                if let m = FencePairing.marker(in: tt) {
                    if let o = open {
                        if m.ch == o.ch, m.run >= o.run, m.info.isEmpty {
                            states.append((lr, nil))
                            open = nil
                            lang = nil
                        } else {
                            states.append((lr, lang))     // 栏内的伪标记，照常当代码着色
                        }
                    } else {
                        states.append((lr, nil))
                        open = m
                        lang = SyntaxHighlighter.fenceLanguage(tt)
                    }
                } else {
                    states.append((lr, lang))
                }
                pos = lr.location + lr.length
            }

            let baseColor = tv.textColor ?? .textColor
            let hasCodeLines = states.contains { $0.lang != nil }
            if !hasCodeLines, let first = states.first, let last = states.last {
                let whole = NSRange(location: first.range.location,
                                    length: last.range.location + last.range.length - first.range.location)
                if whole.length > 0, whole.location < ns.length {
                    var eff = NSRange(location: 0, length: 0)
                    let col = storage.attribute(.foregroundColor, at: whole.location, longestEffectiveRange: &eff, in: whole) as? NSColor
                    if col == baseColor && eff.location <= whole.location && eff.location + eff.length >= whole.location + whole.length {
                        return
                    }
                }
            }
            storage.beginEditing()
            defer { storage.endEditing() }
            if let first = states.first, let last = states.last {
                let whole = NSRange(location: first.range.location,
                                    length: last.range.location + last.range.length - first.range.location)
                if whole.length > 0, whole.location < ns.length {
                    storage.addAttribute(.foregroundColor, value: baseColor, range: whole)
                }
            }
            for (lr, lang) in states {
                guard let lang else { continue }
                let lineText = Self.stripLineEnding(ns.substring(with: lr))
                for token in SyntaxHighlighter.tokens(in: lineText, lang: lang) {
                    let r = NSRange(location: lr.location + token.range.location, length: min(token.range.length, ns.length - lr.location - token.range.location))
                    guard r.length > 0 else { continue }
                    let existing = storage.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor
                    if existing != token.color {
                        storage.addAttribute(.foregroundColor, value: token.color, range: r)
                    }
                }
            }
        }

        private static func stripLineEnding(_ s: String) -> String {
            var out = s
            while let last = out.unicodeScalars.last, last == "\n" || last == "\r" {
                out.unicodeScalars.removeLast()
            }
            return out
        }

        private func fenceText(_ ns: NSString, _ lr: NSRange) -> String {
            Self.stripLineEnding(ns.substring(with: lr)).trimmingCharacters(in: .whitespaces)
        }

        /// 行号区间里是否含围栏标记行（二分围栏索引；索引不可用时返回 true，宁可多重画也不错判）
        private func hasFenceLine(inFirst firstLine: Int, last lastLine: Int) -> Bool {
            guard fenceIndexValid else { return true }
            guard !fenceLines.isEmpty else { return false }   // 全文没有围栏
            var lo = 0, hi = fenceLines.count
            while lo < hi { let mid = (lo + hi) / 2; if fenceLines[mid] < firstLine { lo = mid + 1 } else { hi = mid } }
            guard lo < fenceLines.count, fenceLines[lo] <= lastLine else { return false }
            return true
        }


        /// 围栏状态翻转时，后续所有代码块的开闭奇偶都可能连带反转，因此延伸到文档末尾重绘。
        /// 仅在用户编辑围栏标记行本身时触发，常规正文输入不受影响。
        private func extendedFenceRange(in ns: NSString, from range: NSRange) -> NSRange {
            NSRange(location: range.location, length: max(0, ns.length - range.location))
        }

        func applyFullHighlight(in tv: NSTextView) {
            let length = (tv.string as NSString).length
            applyHighlight(changedRange: NSRange(location: 0, length: length), in: tv, full: true)
        }

        /// 主题切换后重画：颜色是按外观动态生成的 NSColor，换肤后必须重新写一遍属性
        func refreshThemeColors(in tv: NSTextView) {
            applyFullHighlight(in: tv)
        }

        func prepareForFreshDocument() {
            lastReportedLine = 0
            suppressEditorScrollUntil = .distantPast
        }

        // MARK: 插入片段（模板 / 图片引用）

        func observeInserts() {
            insertObserver = NotificationCenter.default.addObserver(
                forName: .mwInsertText, object: nil, queue: .main
            ) { [weak self] note in
                guard let self,
                      let m = note.object as? DocumentModel, m === self.model,
                      let text = note.userInfo?["text"] as? String,
                      let tv = self.textView,
                      tv.isEditable else { return }
                // 已通过 `m === self.model` 精确路由到目标文档，不再要求窗口为 key/main，
                // 避免从访达拖图到后台窗口或跨应用截屏后图片已落盘却漏插 Markdown 链接。
                if tv.hasMarkedText() { tv.unmarkText() }
                let range = tv.selectedRange()
                tv.insertText(text, replacementRange: range)
            }
        }

        // MARK: 格式动作（菜单经通知总线转发；仅作用于当前键盘窗口的编辑器）

        func observeFormatActions() {
            formatObserver = NotificationCenter.default.addObserver(
                forName: FormatAction.notification, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let tv = self.textView,
                      tv.window?.isKeyWindow == true || tv.window?.isMainWindow == true,
                      tv.isEditable,
                      !tv.hasMarkedText(),
                      let raw = note.userInfo?["action"] as? String,
                      let action = FormatAction(rawValue: raw) else { return }
                // 焦点在查找栏或侧栏搜索框时，不误改正文
                if let responder = tv.window?.firstResponder, responder is NSText, responder !== tv { return }
                self.apply(action, to: tv)
            }
        }

        // MARK: 格式化动作实现

        private func apply(_ action: FormatAction, to tv: NSTextView) {
            switch action {
            case .bold: wrap(tv, "**", "**")
            case .italic: wrap(tv, "*", "*")
            case .strike: wrap(tv, "~~", "~~")
            case .code: wrap(tv, "`", "`")
            case .link: insertLink(tv)
            case .h1: transformBlock(tv) { lines in self.toggleHeading(lines, level: 1) }
            case .h2: transformBlock(tv) { lines in self.toggleHeading(lines, level: 2) }
            case .h3: transformBlock(tv) { lines in self.toggleHeading(lines, level: 3) }
            case .ul: transformBlock(tv) { lines in self.toggleList(lines, ordered: false) }
            case .ol: transformBlock(tv) { lines in self.toggleList(lines, ordered: true) }
            case .quote: transformBlock(tv) { lines in self.toggleQuote(lines) }
            }
        }

        private func wrap(_ tv: NSTextView, _ prefix: String, _ suffix: String) {
            let range = tv.selectedRange()
            let ns = tv.string as NSString
            let selected = ns.substring(with: range)
            var replacement: String
            var newSelection: NSRange
            if selected.count >= prefix.count + suffix.count,
               selected.hasPrefix(prefix), selected.hasSuffix(suffix) {
                replacement = String(selected.dropFirst(prefix.count).dropLast(suffix.count))
                newSelection = NSRange(location: range.location, length: (replacement as NSString).length)
            } else {
                replacement = prefix + selected + suffix
                newSelection = NSRange(location: range.location + (prefix as NSString).length, length: (selected as NSString).length)
            }
            if tv.shouldChangeText(in: range, replacementString: replacement) {
                tv.textStorage?.replaceCharacters(in: range, with: replacement)
                tv.didChangeText()
                tv.setSelectedRange(newSelection)
            }
        }

        private func insertLink(_ tv: NSTextView) {
            let range = tv.selectedRange()
            let ns = tv.string as NSString
            let selected = ns.substring(with: range)
            let label = selected.isEmpty ? "链接文字" : selected
            let replacement = "[\(label)](https://)"
            guard tv.shouldChangeText(in: range, replacementString: replacement) else { return }
            tv.textStorage?.replaceCharacters(in: range, with: replacement)
            let urlStart = range.location + 1 + (label as NSString).length + 2
            tv.didChangeText()
            tv.setSelectedRange(NSRange(location: urlStart, length: 8))
        }

        private func transformBlock(_ tv: NSTextView, transform: ([String]) -> [String]) {
            let ns = tv.string as NSString
            guard ns.length > 0 else { return }
            let selection = tv.selectedRange()
            let startProbe = min(selection.location, ns.length - 1)
            var endProbe = selection.location + selection.length
            if endProbe >= ns.length { endProbe = ns.length - 1 }
            // 选区右端正好落在下一行行首时，别把下一行也算进来
            if endProbe > selection.location, endProbe < ns.length, ns.character(at: endProbe - 1) == 10 {
                endProbe -= 1
            }
            let startLine = ns.lineRange(for: NSRange(location: startProbe, length: 0))
            let endLine = ns.lineRange(for: NSRange(location: endProbe, length: 0))
            let full = NSRange(location: startLine.location, length: endLine.location + endLine.length - startLine.location)
            let block = ns.substring(with: full)
            // Swift 中 "\r\n" 视为单个字素簇，hasSuffix("\n") 对 CRLF 返回 false；需按标量判断。
            let trailingLF = block.unicodeScalars.last == "\n"
            var lines = block.components(separatedBy: "\n")
            if trailingLF { lines.removeLast() }
            let newBlock = transform(lines).joined(separator: "\n") + (trailingLF ? "\n" : "")
            guard tv.shouldChangeText(in: full, replacementString: newBlock) else { return }
            tv.textStorage?.replaceCharacters(in: full, with: newBlock)
            let length = max(0, (newBlock as NSString).length - (trailingLF ? 1 : 0))
            tv.didChangeText()
            tv.setSelectedRange(NSRange(location: full.location, length: length))
        }

        private func toggleHeading(_ lines: [String], level: Int) -> [String] {
            let target = String(repeating: "#", count: level) + " "
            let allTarget = !lines.isEmpty && lines.allSatisfy { $0.hasPrefix(target) }
            return lines.map { line in
                var l = stripHeading(line)
                if !allTarget { l = target + l }
                return l
            }
        }

        private func stripHeading(_ line: String) -> String {
            var l = line
            if let r = l.range(of: "^#{1,6}\\s+", options: .regularExpression) {
                l.removeSubrange(r)
            }
            return l
        }

        private func toggleList(_ lines: [String], ordered: Bool) -> [String] {
            let isTarget: (String) -> Bool
            let strip: (String) -> String
            if ordered {
                isTarget = { $0.range(of: "^\\d{1,9}[.)]\\s+", options: .regularExpression) != nil }
                strip = { line in
                    var l = line
                    if let r = l.range(of: "^\\d{1,9}[.)]\\s+", options: .regularExpression) { l.removeSubrange(r) }
                    if l.hasPrefix("- ") { l = String(l.dropFirst(2)) }
                    return l
                }
            } else {
                isTarget = { $0.hasPrefix("- ") }
                strip = { line in
                    var l = line
                    if l.hasPrefix("- ") { l = String(l.dropFirst(2)) }
                    if let r = l.range(of: "^\\d{1,9}[.)]\\s+", options: .regularExpression) { l.removeSubrange(r) }
                    return l
                }
            }
            let allTarget = !lines.isEmpty && lines.allSatisfy(isTarget)
            return lines.map { line in
                let bare = strip(line)
                return allTarget ? bare : (ordered ? "1. " : "- ") + bare
            }
        }

        private func toggleQuote(_ lines: [String]) -> [String] {
            let allTarget = !lines.isEmpty && lines.allSatisfy { $0.hasPrefix("> ") }
            return lines.map { line in
                if allTarget {
                    return line.hasPrefix("> ") ? String(line.dropFirst(2)) : line
                }
                return "> " + line
            }
        }
    }
}
