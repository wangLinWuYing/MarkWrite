import Foundation

// MARK: - 自研 Markdown → HTML 渲染引擎（零依赖，可无头自检）
//
// v1 支持：ATX/Setext 标题、段落、粗体、斜体、粗斜体、删除线、行内代码、
// 围栏代码块、行内 HTML 转义（安全）、引用块、无序/有序/嵌套/任务列表、
// 分割线、链接、图片、自动链接、GFM 表格、反斜杠转义、硬换行。
// v2 新增：引用式链接（[text][ref] / [text][] / [ref] + 定义行）、
// 脚注（[^1] 引用 + [^1]: 定义，文末编号回链）、
// 行内/块级数学（$…$ / $$…$$ → 标记节点，由预览层 KaTeX 渲染）、
// Mermaid 图（```mermaid → 标记节点，由预览层渲染）、
// 块级 data-src-line 源码行号标注（滚动同步用）。
// 安全设计：所有原始 HTML 一律转义输出；javascript:/vbscript:/file: 链接拦截。

enum MarkdownRenderer {

    // MARK: 渲染上下文（引用式链接与脚注定义）

    final class RenderContext {
        struct LinkRef {
            let url: String
            let title: String?
        }

        var refs: [String: LinkRef] = [:]
        private var footnoteDefs: [String: String] = [:]
        private var footnoteNumbers: [String: Int] = [:]
        private var footnoteRefCounts: [String: Int] = [:]
        private var footnoteOrder: [String] = []
        private var footnoteCounter = 0

        func normalizeLabel(_ label: String) -> String {
            label.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        }

        func addFootnoteDefinition(id: String, text: String) {
            let key = normalizeLabel(id)
            guard !key.isEmpty, footnoteDefs[key] == nil else { return }
            footnoteDefs[key] = text
        }

        /// 解析脚注引用：返回（编号, 第几次出现）；未定义返回 nil（保持原文）
        func resolveFootnote(_ id: String) -> (number: Int, occurrence: Int)? {
            let key = normalizeLabel(id)
            guard footnoteDefs[key] != nil else { return nil }
            if footnoteNumbers[key] == nil {
                footnoteCounter += 1
                footnoteNumbers[key] = footnoteCounter
                footnoteOrder.append(key)
            }
            let occurrence = (footnoteRefCounts[key] ?? 0) + 1
            footnoteRefCounts[key] = occurrence
            return (footnoteNumbers[key]!, occurrence)
        }

        /// 某条脚注被引用了多少次（回链要逐次给，不然第 2、3 处引用点回不去）
        func referenceCount(_ id: String) -> Int {
            footnoteRefCounts[normalizeLabel(id)] ?? 1
        }

        /// 已经发出去的标题 id。
        /// 以前渲染出来的标题上没有任何 id：预览层的 navigationDelegate 虽然放行 fragment
        /// 导航，页面上却没有能跳过去的目标，`[见第二章](#第二章)` 点了毫无反应。
        private var usedHeadingIDs: Set<String> = []

        func headingID(for text: String) -> String {
            var base = MarkdownRenderer.headingSlug(text)
            if base.isEmpty { base = "section" }
            // 脚注占用了 `fn-N` / `fnref-N` 这一族 id：标题若正好撞上，
            // 文末那条「↩」就会跳到某个小节去。让标题退一步。
            if base.range(of: "^fn(ref)?-[0-9]", options: .regularExpression) != nil { base += "-h" }
            // 壳页的 `<main id="content">` 是预览运行时取渲染目标的地方（导出模板同理）。
            // `# Content` 这种标题会算出同一个 id，页面上就出现两个 `id="content"`：
            // HTML 不允许重复 id，`getElementById` / `#content` 选择器从此只认其中一个，
            // 站内链接也可能跳到壳页去。让标题改名，别让壳页改。
            if MarkdownRenderer.reservedHeadingIDs.contains(base) { base += "-h" }
            // 去重必须对着「已发出的 id 集合」逐个试，不能只数出现次数：
            // `# 第二章` / `# 第二章` / `# 第二章-1` 三篇里，第二个标题会拿到
            // `第二章-1`，正好和第三个撞上，页面上仍是一对重复 id。
            var candidate = base
            var n = 1
            while usedHeadingIDs.contains(candidate) {
                candidate = "\(base)-\(n)"
                n += 1
            }
            usedHeadingIDs.insert(candidate)
            return candidate
        }

        /// 已被引用的脚注（按首次引用顺序，编号即顺序）
        func referencedFootnotes() -> [(number: Int, id: String, text: String)] {
            footnoteOrder.compactMap { key in
                guard let number = footnoteNumbers[key], let text = footnoteDefs[key] else { return nil }
                return (number, key, text)
            }
        }
    }

    // MARK: 主入口

    static func render(_ markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rawLines = normalized.components(separatedBy: "\n")
        stripFrontMatter(&rawLines)
        let ctx = RenderContext()
        let lines = extractDefinitions(rawLines, into: ctx)
        var output = renderBlocks(lines, ctx: ctx, annotate: true)

        // 脚注区（文末；动态遍历以支持脚注内引用另一条脚注）
        if !ctx.referencedFootnotes().isEmpty {
            var renderedBodies: [(number: Int, id: String, body: String)] = []
            var idx = 0
            while true {
                let current = ctx.referencedFootnotes()
                guard idx < current.count else { break }
                let note = current[idx]
                let body = inline(note.text.replacingOccurrences(of: "\n", with: " "), ctx: ctx)
                renderedBodies.append((note.number, note.id, body))
                idx += 1
            }
            var section = "<section class=\"footnotes\">\n<hr/>\n<ol>\n"
            for item in renderedBodies {
                section += "<li id=\"fn-\(item.number)\" value=\"\(item.number)\">\(item.body)"
                // 同一脚注被引用多次时，文末要给每一个引用点各留一个回链：
                // 以前永远只链回 #fnref-N（第一次），第 2、3 处脚注点了回不到原位。
                let count = max(1, ctx.referenceCount(item.id))
                for occurrence in 1...count {
                    let refID = occurrence > 1 ? "fnref-\(item.number)-\(occurrence)" : "fnref-\(item.number)"
                    let label = count > 1 ? "↩\(occurrence)" : "↩"
                    section += " <a href=\"#\(refID)\" class=\"footnote-back\">\(label)</a>"
                }
                section += "</li>\n"
            }
            section += "</ol>\n</section>"
            output.append(section)
        }
        return output.joined(separator: "\n")
    }

    /// YAML front matter：首行 --- 到下一条 --- / ... 之间整段跳过（保留行号，不渲染）
    /// 不处理的话 `tags: [a, b]` 会被 setext 规则吃成 H2，直接污染大纲。
    private static func stripFrontMatter(_ lines: inout [String]) {
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces), first == "---" else { return }
        var end = -1
        var i = 1
        while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "..." { end = i; break }
            if t.isEmpty { return }   // 中间有空行，不是 front matter
            i += 1
        }
        guard end > 0 else { return }
        for k in 0...end { lines[k] = "" }
    }

    // MARK: 定义提取（引用式链接 / 脚注；代码围栏内不提取）

    private typealias SrcLine = (text: String, number: Int)

    private static func extractDefinitions(_ lines: [String], into ctx: RenderContext) -> [SrcLine] {
        var cleaned: [SrcLine] = []
        var fence: Fence?
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let number = i + 1
            if let activeFence = fence {
                cleaned.append((line, number))
                if isFenceEnd(line, fence: activeFence) { fence = nil }
                i += 1
                continue
            }
            if let newFence = parseFenceStart(line) {
                fence = newFence
                cleaned.append((line, number))
                i += 1
                continue
            }
            // 脚注定义（支持缩进续行）与引用式链接定义：快速跳过不含 `[` 或 `:` 的普通行
            if line.utf8.contains(0x5B) && line.utf8.contains(0x3A) {
                if let def = footnoteDefinition(line) {
                    var text = def.text
                    var j = i + 1
                    while j < lines.count {
                        let candidate = lines[j]
                        let trimmed = candidate.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty { break }
                        if candidate.hasPrefix("  ") || candidate.hasPrefix("\t") {
                            text += "\n" + trimmed
                            j += 1
                        } else {
                            break
                        }
                    }
                    ctx.addFootnoteDefinition(id: def.id, text: text)
                    cleaned.append(("", number))
                    i = max(j, i + 1)
                    continue
                }
                if let def = linkReferenceDefinition(line) {
                    let key = ctx.normalizeLabel(def.label)
                    if !key.hasPrefix("^"), ctx.refs[key] == nil {
                        ctx.refs[key] = RenderContext.LinkRef(url: def.url, title: def.title)
                    }
                    cleaned.append(("", number))
                    i += 1
                    continue
                }
            }
            cleaned.append((line, number))
            i += 1
        }
        return cleaned
    }

    private static let fnDefRegex = try! NSRegularExpression(pattern: "^ {0,3}\\[\\^([^\\]]+)\\]:[ \\t]*(.*)$")
    private static let linkRefDefRegex = try! NSRegularExpression(pattern: "^ {0,3}\\[([^\\]]+)\\]:[ \\t]*(<[^>]+>|\\S+)[ \\t]*(?:\"([^\"]*)\"|\\(([^)]*)\\))?[ \\t]*$")
    private static let imgInlineRegex = try! NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(((?:[^()\\s]+|\\([^()\\s]*\\))+)(?:\\s+\"([^\"]*)\")?\\)")
    private static let imgRefRegex = try! NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\[([^\\]]*)\\]")
    private static let linkInlineRegex = try! NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\(((?:[^()\\s]+|\\([^()\\s]*\\))+)(?:\\s+\"([^\"]*)\")?\\)")
    private static let linkRefRegex = try! NSRegularExpression(pattern: "(?<!!)\\[([^\\]]*)\\]\\[([^\\]]*)\\]")
    private static let linkShortcutRegex = try! NSRegularExpression(pattern: "(?<!!)\\[([^\\]\\n]+)\\](?!\\(|\\[|:)")
    private static let fnRefRegex = try! NSRegularExpression(pattern: "\\[\\^([^\\]]+)\\]")
    private static let autoLinkRegex = try! NSRegularExpression(pattern: "&lt;((?:https?|mailto):[^\\s&]*(?:&amp;[^\\s&]*)*)&gt;")
    private static let boldItalicStarRegex = try! NSRegularExpression(pattern: "\\*\\*\\*([^\\s*](?:[^*]*?[^\\s*])?)\\*\\*\\*")
    private static let boldStarRegex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9*])\\*\\*(?!\\s)([^\\n]+?)(?<!\\s)\\*\\*")
    private static let boldUnderRegex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_])__(?!\\s)([^\\n]+?)(?<!\\s)__")
    private static let italicStarRegex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_*])\\*(?!\\s)([^*\\n]+?)(?<!\\s)\\*(?![A-Za-z0-9_*])")
    private static let italicUnderRegex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_])_(?!\\s)([^_\\n]+?)(?<!\\s)_(?![A-Za-z0-9_])")
    private static let strikeRegex = try! NSRegularExpression(pattern: "~~(?!\\s)([^\\n]+?)(?<!\\s)~~")
    private static let labelEscapeRegex = try! NSRegularExpression(pattern: "\\\\([\\\\`*_{}\\[\\]()#+\\-.!~>|\"'$^])")
    private static let labelCodeRegex = try! NSRegularExpression(pattern: "(?<!`)(`+)(?!`)([\\s\\S]+?)(?<!`)\\1(?!`)")
    private static let labelPlaceholderRegex = try! NSRegularExpression(pattern: "\u{E010}(\\d+)\u{E011}")
    private static let defaultTokRegex = try! NSRegularExpression(pattern: "\u{E001}(\\d+)\u{E002}")
    private static let htmlTagStripRegex = try! NSRegularExpression(pattern: "<[^>]+>")

    private static func footnoteDefinition(_ line: String) -> (id: String, text: String)? {
        let ns = line as NSString
        guard let m = fnDefRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        let id = group(m, 1, ns)
        let text = group(m, 2, ns)
        return (id, text)
    }

    private static func linkReferenceDefinition(_ line: String) -> (label: String, url: String, title: String?)? {
        let ns = line as NSString
        guard let m = linkRefDefRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        let label = group(m, 1, ns)
        var url = group(m, 2, ns)
        if url.hasPrefix("<") && url.hasSuffix(">") {
            url = String(url.dropFirst().dropLast())
        }
        // 标题可能是 "…" 也可是 (…)：两个分组谁参与匹配取谁
        var title: String?
        for idx in 3...4 {
            let value = group(m, idx, ns)
            if !value.isEmpty { title = value; break }
        }
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return (label, url, title)
    }

    private static func firstMatch(_ s: String, pattern: String) -> NSTextCheckingResult? {
        guard let re = regex(pattern) else { return nil }
        let ns = s as NSString
        return re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length))
    }

    // MARK: 块级渲染

    private static func renderBlocks(_ lines: [SrcLine], ctx: RenderContext, annotate: Bool) -> [String] {
        var output: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].text
            let number = lines[i].number

            if line.trimmingCharacters(in: .whitespaces).isEmpty { i += 1; continue }

            // 缩进代码块要排在列表前面：`    - 这是代码不是列表` 在缩进 4 格后
            // 会被 listItem 当成列表项（它只数缩进不判断上限），整块代码变成列表。
            // CommonMark 要求缩进代码块前面是空行（或文档开头），否则段落中途缩进
            // 两格的续行会被整段吞成代码。
            let prevIsBlank = i == 0 || lines[i - 1].text.trimmingCharacters(in: .whitespaces).isEmpty
            if prevIsBlank, leadingSpaces(line) == nil, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                var codeLines: [String] = []
                let start = i
                while i < lines.count {
                    let l = lines[i].text
                    if l.trimmingCharacters(in: .whitespaces).isEmpty {
                        var j = i
                        var blanks = 0
                        while j < lines.count, lines[j].text.trimmingCharacters(in: .whitespaces).isEmpty { j += 1; blanks += 1 }
                        if j < lines.count, leadingSpaces(lines[j].text) == nil {
                            for _ in 0..<blanks { codeLines.append("") }
                            i = j
                            continue
                        }
                        break
                    }
                    guard leadingSpaces(l) == nil else { break }
                    codeLines.append(stripIndent(l, 4))
                    i += 1
                }
                while let last = codeLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { codeLines.removeLast() }
                var code = escapeHTML(codeLines.joined(separator: "\n"))
                if !codeLines.isEmpty { code += "\n" }
                let attr = annotate ? " data-src-line=\"\(lines[start].number)\"" : ""
                output.append("<pre\(attr)><code>\(code)</code></pre>")
                continue
            }

            // 数学块 $$…$$（若单行闭合后紧跟同行正文，回落到段落/行内渲染以免吞掉后文）
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("$$"),
               let (html, next) = renderMathBlock(lines, from: i, annotate: annotate) {
                output.append(html)
                i = next
                continue
            }

            // 裸 LaTeX 环境 \begin{env}…\end{env}（无 $$ 包裹）
            if let env = parseLatexEnvStart(line),
               let (html, next) = renderLatexEnvBlock(lines, from: i, env: env, annotate: annotate) {
                output.append(html)
                i = next
                continue
            }

            // \[ … \] 显示数学
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("\\["),
               let (html, next) = renderDisplayBracketBlock(lines, from: i, annotate: annotate) {
                output.append(html)
                i = next
                continue
            }

            // 围栏代码块 / Mermaid
            if let fence = parseFenceStart(line) {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if isFenceEnd(lines[i].text, fence: fence) { i += 1; break }
                    codeLines.append(lines[i].text)
                    i += 1
                }
                if fence.language.lowercased() == "mermaid" {
                    let src = codeLines.joined(separator: "\n")
                    let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                    output.append("<div class=\"mermaid\"\(attr)>\(escapeHTML(src))</div>")
                } else {
                    var code = escapeHTML(codeLines.joined(separator: "\n"))
                    if !codeLines.isEmpty { code += "\n" }
                    let cls = fence.language.isEmpty ? "" : " class=\"language-\(fence.language)\""
                    let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                    output.append("<pre\(attr)><code\(cls)>\(code)</code></pre>")
                }
                continue
            }

            // ATX 标题
            if let heading = parseATXHeading(line) {
                let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                let anchor = headingAnchor(heading.text, ctx: ctx)
                output.append("<h\(heading.level)\(attr)\(anchor)>\(inline(heading.text, ctx: ctx))</h\(heading.level)>")
                i += 1
                continue
            }

            // 分割线
            if isHorizontalRule(line) {
                let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                output.append("<hr\(attr)/>")
                i += 1
                continue
            }

            // 引用块
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                var quoteLines: [SrcLine] = []
                while i < lines.count {
                    let l = lines[i].text
                    let t = l.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(">") {
                        var stripped = l
                        if let r = stripped.range(of: "^\\s*>\\s?", options: .regularExpression) {
                            stripped.removeSubrange(r)
                        } else {
                            stripped = ""
                        }
                        quoteLines.append((stripped, lines[i].number))
                        i += 1
                    } else if t.isEmpty, i + 1 < lines.count, lines[i + 1].text.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                        quoteLines.append(("", lines[i].number))
                        i += 1
                    } else {
                        break
                    }
                }
                // 内部块也带上行号（quoteLines 保留原始行号）：引用里点某一段能跳到对应源码行
                let inner = renderBlocks(quoteLines, ctx: ctx, annotate: annotate).joined(separator: "\n")
                let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                output.append("<blockquote\(attr)>\n\(inner)\n</blockquote>")
                continue
            }

            // 列表
            if listItem(line) != nil {
                let (block, next) = collectListBlock(lines, from: i)
                let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                output.append(renderListBlock(block, ctx: ctx, rootAttr: attr))
                i = next
                continue
            }

            // 表格
            if isTableStart(lines, at: i) {
                let (tableHTML, next) = renderTable(lines, from: i, ctx: ctx, annotate: annotate)
                i = next
                output.append(tableHTML)
                continue
            }

            // Setext 标题（下一行是 === 或 ---）
            if i + 1 < lines.count, let level = setextLevel(lines[i + 1].text) {
                let title = line.trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    let attr = annotate ? " data-src-line=\"\(number)\"" : ""
                    let anchor = headingAnchor(title, ctx: ctx)
                    output.append("<h\(level)\(attr)\(anchor)>\(inline(title, ctx: ctx))</h\(level)>")
                    i += 2
                    continue
                }
            }

            // 段落
            var paragraph: [SrcLine] = [lines[i]]
            i += 1
            while i < lines.count {
                let l = lines[i].text
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                if parseFenceStart(l) != nil || parseATXHeading(l) != nil || isHorizontalRule(l) { break }
                if t.hasPrefix(">") { break }
                if listItem(l) != nil { break }
                if t.hasPrefix("$$") { break }
                if isTableStart(lines, at: i) { break }
                if i + 1 < lines.count, setextLevel(lines[i + 1].text) != nil { break }
                paragraph.append(lines[i])
                i += 1
            }
            let attr = annotate ? " data-src-line=\"\(paragraph[0].number)\"" : ""
            output.append("<p\(attr)>\(inlineParagraph(paragraph.map { $0.text }, ctx: ctx))</p>")
        }
        return output
    }

    /// 块级数学（$$ 单行或跨行）
    private static func renderMathBlock(_ lines: [SrcLine], from start: Int, annotate: Bool) -> (String, Int)? {
        let t = lines[start].text.trimmingCharacters(in: .whitespaces)
        let afterOpen = String(t.dropFirst(2))
        var inner: [String] = []
        var i: Int
        var closed = false
        if let r = afterOpen.range(of: "$$") {
            let trailing = String(afterOpen[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            // 单行 `$$E=mc^2$$ 是质能方程` 尾部还有正文：交回段落/行内渲染，绝不丢弃后文
            if !trailing.isEmpty { return nil }
            inner.append(String(afterOpen[..<r.lowerBound]))
            i = start + 1
            closed = true
        } else {
            if !afterOpen.isEmpty { inner.append(afterOpen) }
            i = start + 1
            while i < lines.count {
                let l = lines[i].text
                if let r = l.range(of: "$$"),
                   String(l[r.upperBound...]).trimmingCharacters(in: .whitespaces).isEmpty {
                    let before = String(l[..<r.lowerBound])
                    if !before.isEmpty { inner.append(before) }
                    i += 1
                    closed = true
                    break
                }
                inner.append(l)
                i += 1
            }
        }
        // 没写收尾 $$：不能把后面整篇文档吞进公式（用户刚敲下 $$ 还没写完时满屏变公式）
        if i >= lines.count, !closed {
            return (unclosedMathFallback(lines[start], annotate: annotate), start + 1)
        }
        let tex = inner.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let attr = annotate ? " data-src-line=\"\(lines[start].number)\"" : ""
        let html = "<div class=\"mw-math-block\"\(attr) data-tex=\"\(escapeHTML(tex))\">\(escapeHTML(tex))</div>"
        return (html, i)
    }

    /// 数学环境白名单（避免把 itemize/center 等非数学环境吞进公式）
    private static let latexEnvWhitelist: Set<String> = [
        "equation", "equation*", "align", "align*", "aligned", "alignat", "alignat*",
        "gather", "gather*", "multline", "multline*", "eqnarray", "eqnarray*",
        "cases", "dcases", "rcases", "split", "matrix", "pmatrix", "bmatrix",
        "vmatrix", "Bmatrix", "Vmatrix", "smallmatrix", "array"
    ]

    private static func parseLatexEnvStart(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("\\begin{") else { return nil }
        let rest = t.dropFirst("\\begin{".count)
        guard let r = rest.range(of: "}") else { return nil }
        let name = String(rest[..<r.lowerBound])
        guard latexEnvWhitelist.contains(name) else { return nil }
        return name
    }

    /// 裸环境块：\begin{env} … \end{env}（跨行或单行）
    private static func renderLatexEnvBlock(_ lines: [SrcLine], from start: Int, env: String, annotate: Bool) -> (String, Int)? {
        let endMarker = "\\end{\(env)}"
        let beginMarker = "\\begin{\(env)}"
        // align / cases / matrix / array 等环境在 KaTeX 里必须保留 \begin{env}...\end{env} 才能正确解析对齐与括号；
        // equation / equation* 保持内部纯表达式即可在 display 模式下渲染。
        let keepWrapper = (env != "equation" && env != "equation*")
        var closedEnv = false
        var inner: [String] = []
        var i = start
        let t0 = lines[start].text
        if let br = t0.range(of: beginMarker), let er = t0.range(of: endMarker), er.lowerBound > br.upperBound {
            let trailing = String(t0[er.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !trailing.isEmpty { return nil }
            let slice = keepWrapper ? String(t0[br.lowerBound..<er.upperBound]) : String(t0[br.upperBound..<er.lowerBound])
            if !slice.trimmingCharacters(in: .whitespaces).isEmpty { inner.append(slice) }
            i = start + 1
            closedEnv = true
        } else {
            if let br = t0.range(of: beginMarker) {
                let first = keepWrapper ? String(t0[br.lowerBound...]) : String(t0[br.upperBound...])
                if !first.trimmingCharacters(in: .whitespaces).isEmpty { inner.append(first) }
            } else {
                inner.append(t0)
            }
            i = start + 1
            while i < lines.count {
                let l = lines[i].text
                if let er = l.range(of: endMarker),
                   String(l[er.upperBound...]).trimmingCharacters(in: .whitespaces).isEmpty {
                    let last = keepWrapper ? String(l[..<er.upperBound]) : String(l[..<er.lowerBound])
                    if !last.trimmingCharacters(in: .whitespaces).isEmpty { inner.append(last) }
                    i += 1
                    closedEnv = true
                    break
                }
                inner.append(l)
                i += 1
            }
        }
        if i >= lines.count, !closedEnv {
            return (unclosedMathFallback(lines[start], annotate: annotate), start + 1)
        }
        let tex = inner.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let attr = annotate ? " data-src-line=\"\(lines[start].number)\"" : ""
        let html = "<div class=\"mw-math-block\"\(attr) data-tex=\"\(escapeHTML(tex))\">\(escapeHTML(tex))</div>"
        return (html, i)
    }

    /// 未闭合的数学块：整块原样当普通段落输出，绝不吞掉后文
    private static func unclosedMathFallback(_ line: SrcLine, annotate: Bool) -> String {
        let attr = annotate ? " data-src-line=\"\(line.number)\"" : ""
        return "<p\(attr)>\(escapeHTML(line.text))</p>"
    }

    /// \[ … \] 显示数学块（单行或跨行）
    private static func renderDisplayBracketBlock(_ lines: [SrcLine], from start: Int, annotate: Bool) -> (String, Int)? {
        let t0 = lines[start].text.trimmingCharacters(in: .whitespaces)
        let afterOpen = String(t0.dropFirst(2))
        var inner: [String] = []
        var i: Int
        var closedBracket = false
        if let r = afterOpen.range(of: "\\]") {
            let trailing = String(afterOpen[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !trailing.isEmpty { return nil }
            let mid = String(afterOpen[..<r.lowerBound])
            if !mid.trimmingCharacters(in: .whitespaces).isEmpty { inner.append(mid) }
            i = start + 1
            closedBracket = true
        } else {
            if !afterOpen.isEmpty { inner.append(afterOpen) }
            i = start + 1
            while i < lines.count {
                let l = lines[i].text
                if let r = l.range(of: "\\]"),
                   String(l[r.upperBound...]).trimmingCharacters(in: .whitespaces).isEmpty {
                    let before = String(l[..<r.lowerBound])
                    if !before.trimmingCharacters(in: .whitespaces).isEmpty { inner.append(before) }
                    i += 1
                    closedBracket = true
                    break
                }
                inner.append(l)
                i += 1
            }
        }
        if i >= lines.count, !closedBracket {
            return (unclosedMathFallback(lines[start], annotate: annotate), start + 1)
        }
        let tex = inner.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let attr = annotate ? " data-src-line=\"\(lines[start].number)\"" : ""
        let html = "<div class=\"mw-math-block\"\(attr) data-tex=\"\(escapeHTML(tex))\">\(escapeHTML(tex))</div>"
        return (html, i)
    }

    // MARK: 块级解析

    private struct Fence {
        let marker: Character
        let count: Int
        let language: String
    }

    /// 允许的前导空格（CommonMark：0–3 个；4 个以上是缩进代码块）
    private static func leadingSpaces(_ line: String) -> Int? {
        var n = 0
        for ch in line {
            if ch == " " { n += 1; if n > 3 { return nil } }
            else if ch == "\t" { return nil }
            else { break }
        }
        return n
    }

    private static func parseFenceStart(_ line: String) -> Fence? {
        guard let lead = leadingSpaces(line) else { return nil }
        let t = line.dropFirst(lead)
        guard t.count >= 3, let first = t.first, first == "`" || first == "~" else { return nil }
        let markerCount = t.prefix(while: { $0 == first }).count
        guard markerCount >= 3 else { return nil }
        let info = t.dropFirst(markerCount).trimmingCharacters(in: .whitespaces)
        if first == "`" && info.contains("`") { return nil }
        let lang = info.split(separator: " ").first.map(String.init) ?? ""
        let clean = lang.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "+" || $0 == "." || $0 == "#" }
        return Fence(marker: first, count: markerCount, language: clean)
    }

    private static func isFenceEnd(_ line: String, fence: Fence) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, first == fence.marker else { return false }
        let n = t.prefix(while: { $0 == fence.marker }).count
        guard n >= fence.count else { return false }
        return t.dropFirst(n).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func parseATXHeading(_ line: String) -> (level: Int, text: String)? {
        // 缩进 4 格以上是代码块，不能当标题（否则大纲里会冒出代码里的 # 注释）
        guard let lead = leadingSpaces(line) else { return nil }
        let t = line.dropFirst(lead)
        guard t.first == "#" else { return nil }
        let hashes = t.prefix(while: { $0 == "#" }).count
        guard hashes >= 1 && hashes <= 6 else { return nil }
        let rest = t.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = String(rest).trimmingCharacters(in: .whitespaces)
        if text.allSatisfy({ $0 == "#" }) {
            text = ""
        } else if let r = text.range(of: "\\s+#+\\s*$", options: .regularExpression) {
            text.removeSubrange(r)
        }
        return (hashes, text)
    }

    private static func setextLevel(_ line: String) -> Int? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if t.allSatisfy({ $0 == "=" }) && t.count >= 1 { return 1 }
        if t.allSatisfy({ $0 == "-" }) && t.count >= 2 { return 2 }
        return nil
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let stripped = t.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let c = stripped.first, c == "-" || c == "*" || c == "_" else { return false }
        return stripped.allSatisfy { $0 == c }
    }

    // MARK: 列表解析

    private struct ListEntry {
        let indent: Int
        let ordered: Bool
        let number: Int
        let line: Int       // 该列表项在源码里的行号（滚动同步锚点）
        var text: String
    }

    private static func listItem(_ line: String) -> (indent: Int, ordered: Bool, number: Int, text: String)? {
        let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
        var indent = 0
        for ch in leading { indent += (ch == "\t" ? 4 : 1) }
        let rest = line.dropFirst(leading.count)
        guard let first = rest.first else { return nil }

        if first == "-" || first == "*" || first == "+" {
            let after = rest.dropFirst()
            guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
            if first == "*" && after.trimmingCharacters(in: .whitespaces).isEmpty {
                // "* " 空项不视为列表（避免与 "***" 分割线冲突），保留
                return (indent, false, 0, "")
            }
            return (indent, false, 0, after.trimmingCharacters(in: .whitespaces))
        }

        // CommonMark 有序列表编号只认 ASCII 数字 0–9；中文「一.」「十)」不该被吞成 <ol>
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        if digits.count >= 1 && digits.count <= 9 {
            let afterDigits = rest.dropFirst(digits.count)
            if let punc = afterDigits.first, punc == "." || punc == ")" {
                let after = afterDigits.dropFirst()
                if after.isEmpty || after.first == " " || after.first == "\t" {
                    return (indent, true, Int(digits) ?? 1, after.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return nil
    }

    /// 缩进量（空格=1，制表=4）
    private static func indentWidth(_ line: String) -> Int {
        var w = 0
        for ch in line {
            if ch == " " { w += 1 } else if ch == "\t" { w += 4 } else { break }
        }
        return w
    }

    /// 这一行是不是「顶级块的开头」（用于终止列表项续行）
    private static func isBlockStart(_ line: String, lines: [SrcLine], at index: Int) -> Bool {
        if parseFenceStart(line) != nil { return true }
        if parseATXHeading(line) != nil { return true }
        if isHorizontalRule(line) { return true }
        if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") { return true }
        if index + 1 < lines.count, listItem(line) == nil, isTableStart(lines, at: index) { return true }
        return false
    }

    private static func collectListBlock(_ lines: [SrcLine], from start: Int) -> ([ListEntry], Int) {
        var entries: [ListEntry] = []
        var i = start
        // 当前项的内容缩进基准（标记之后第一个正文列的缩进）
        var contentIndent = 0
        // 追踪列表项内的围栏代码块：围栏里的空行、# 注释、- 标记都属于代码，不能提前断开列表
        var activeFence: Fence?
        while i < lines.count {
            let line = lines[i].text
            if let fence = activeFence, !entries.isEmpty {
                let stripped = indentWidth(line) >= contentIndent ? stripIndent(line, contentIndent) : line
                entries[entries.count - 1].text += "\n" + stripped
                if isFenceEnd(stripped, fence: fence) { activeFence = nil }
                i += 1
                continue
            }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty {
                var j = i + 1
                while j < lines.count && lines[j].text.trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                guard j < lines.count else { i = j; break }
                let next = lines[j].text
                if let item = listItem(next) {
                    // 空行后紧跟同级/更浅的列表项：松散列表，继续
                    if item.indent <= (entries.last?.indent ?? 0) { i = j; continue }
                }
                // 空行后是这一项自己的缩进内容（代码块 / 第二段）→ 收进当前项
                if !entries.isEmpty, indentWidth(next) >= contentIndent {
                    let strippedNext = stripIndent(next, contentIndent)
                    if parseFenceStart(strippedNext) != nil || !isBlockStart(next, lines: lines, at: j) {
                        entries[entries.count - 1].text += "\n\n"
                        i = j
                        continue
                    }
                }
                i = j
                break
            }
            if let item = listItem(line) {
                entries.append(ListEntry(indent: item.indent, ordered: item.ordered,
                                         number: item.number, line: lines[i].number, text: item.text))
                contentIndent = item.indent + 2
                activeFence = parseFenceStart(item.text)
                i += 1
                continue
            }
            guard !entries.isEmpty else { break }
            // 顶级块的起始（标题 / 分割线 / 表格 / 引用 / 新围栏）一律结束列表，
            // 否则 `- 第一项` 后面紧跟 `## 小标题` 会被拼成 li 的正文。
            if isBlockStart(line, lines: lines, at: i), indentWidth(line) < contentIndent {
                break
            }
            // 缩进到内容列（或更深）的续行属于当前项
            if indentWidth(line) >= contentIndent {
                let stripped = stripIndent(line, contentIndent)
                entries[entries.count - 1].text += "\n" + stripped
                if let f = parseFenceStart(stripped) { activeFence = f }
                i += 1
                continue
            }
            // 懒续行（CommonMark 允许段落续行不缩进），但不能是块起始
            entries[entries.count - 1].text += "\n" + t
            i += 1
        }
        return (entries, i)
    }

    private static func stripIndent(_ line: String, _ width: Int) -> String {
        var remaining = width
        var idx = line.startIndex
        while idx < line.endIndex, remaining > 0 {
            let ch = line[idx]
            if ch == " " { remaining -= 1; idx = line.index(after: idx) }
            else if ch == "\t" { remaining = max(0, remaining - 4); idx = line.index(after: idx) }
            else { break }
        }
        return String(line[idx...])
    }

    private final class ListNode {
        let entry: ListEntry
        var children: [ListNode] = []
        init(_ entry: ListEntry) { self.entry = entry }
    }

    private static func buildTree(_ entries: [ListEntry]) -> [ListNode] {
        var index = 0
        // 根层级取最小缩进：首项缩进、后续项顶格时（`  - 甲` / `- 乙`），
        // 以前以首项为基准会让后面的项因为「缩进更浅」被 break 掉，整段消失。
        let root = entries.map(\.indent).min() ?? 0
        return buildLevel(entries, &index, indent: root)
    }

    private static func buildLevel(_ entries: [ListEntry], _ index: inout Int, indent: Int) -> [ListNode] {
        var nodes: [ListNode] = []
        while index < entries.count {
            let e = entries[index]
            if e.indent < indent { break }
            if e.indent > indent {
                if let last = nodes.last {
                    let children = buildLevel(entries, &index, indent: e.indent)
                    last.children.append(contentsOf: children)
                } else {
                    // 该层还没有父项（首项的缩进比后面的项深，或缩进跳级）：
                    // 以前直接 index += 1 把这一项吞掉，整行内容凭空消失。当同级处理。
                    index += 1
                    nodes.append(ListNode(e))
                }
                continue
            }
            index += 1
            nodes.append(ListNode(e))
        }
        return nodes
    }

    private static func renderListBlock(_ entries: [ListEntry], ctx: RenderContext, rootAttr: String) -> String {
        renderNodes(buildTree(entries), ctx: ctx, rootAttr: rootAttr, isRoot: true, annotate: !rootAttr.isEmpty)
    }

    private static func renderNodes(_ nodes: [ListNode], ctx: RenderContext, rootAttr: String, isRoot: Bool,
                                    annotate: Bool = false) -> String {
        var out = ""
        var currentTag: String? = nil
        for node in nodes {
            let tag = node.entry.ordered ? "ol" : "ul"
            if currentTag != tag {
                if let open = currentTag { out += "</\(open)>\n" }
                let attr = isRoot ? rootAttr : ""
                if node.entry.ordered && node.entry.number != 1 {
                    out += "<ol\(attr) start=\"\(node.entry.number)\">\n"
                } else {
                    out += "<\(tag)\(attr)>\n"
                }
                currentTag = tag
            }
            out += renderItem(node, ctx: ctx, annotate: annotate)
        }
        if let open = currentTag { out += "</\(open)>\n" }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func renderItem(_ node: ListNode, ctx: RenderContext, annotate: Bool = false) -> String {
        var text = node.entry.text
        var checkbox = ""
        if let r = text.range(of: "^\\[([ xX])\\]\\s+", options: .regularExpression) {
            let marker = String(text[r])
            let checked = marker.contains("x") || marker.contains("X")
            // XHTML（EPUB）要求布尔属性带值：disabled / checked 必须写成 disabled="disabled"
            checkbox = "<input type=\"checkbox\" disabled=\"disabled\"\(checked ? " checked=\"checked\"" : "")> "
            text.removeSubrange(r)
        }
        // 项内可能有多个段落 / 围栏代码块（收集时用空行拼进来的）：交给块级渲染，
        // 纯一行时才走进行内渲染快路径。
        let body: String
        var checkboxInsideBody = false
        if text.contains("\n") {
            let subLines: [SrcLine] = text.components(separatedBy: "\n").map { ($0, 0) }
            let rendered = renderBlocks(subLines, ctx: ctx, annotate: false).joined(separator: "\n")
            // 任务框插到首段 <p> 内部，保持 <p>…</p> 成对闭合（避免 EPUB XHTML 出现孤立 </p>）
            if !checkbox.isEmpty, rendered.hasPrefix("<p>") {
                body = "<p>" + checkbox + String(rendered.dropFirst(3))
                checkboxInsideBody = true
            } else {
                body = rendered
            }
        } else {
            body = inline(text, ctx: ctx)
        }
        // 每个列表项都标源码行：一整块列表只有一个锚点时，预览里点第 5 项会跳回第 1 项
        let lineAttr = annotate ? " data-src-line=\"\(node.entry.line)\"" : ""
        var html = checkbox.isEmpty ? "<li\(lineAttr)>" : "<li class=\"task\"\(lineAttr)>"
        html += (checkboxInsideBody ? "" : checkbox) + body
        if !node.children.isEmpty {
            html += "\n" + renderNodes(node.children, ctx: ctx, rootAttr: "", isRoot: false, annotate: annotate) + "\n"
        }
        html += "</li>"
        return html + "\n"
    }

    // MARK: 表格解析

    private static func isTableStart(_ lines: [SrcLine], at index: Int) -> Bool {
        guard index + 1 < lines.count else { return false }
        let header = lines[index].text
        guard header.contains("|"), !header.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let sep = lines[index + 1].text.trimmingCharacters(in: .whitespaces)
        guard sep.contains("-"), !sep.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "-:| \t")
        guard sep.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let cells = splitTableRow(sep)
        guard !cells.isEmpty, cells.allSatisfy({ $0.contains("-") }) else { return false }
        // GFM 要求表头与分隔行列数一致；否则「正文含竖线 + 下一行分割线」会被误判成空表
        let headerCells = splitTableRow(header)
        return headerCells.count == cells.count
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let ch = chars[i]

            // 反斜杠只在「\|」和「\\」时起转义作用。
            // 以前一律吞掉反斜杠，单元格里写 Windows 路径 C:\Users\x 会变成 C:Usersx。
            if ch == "\\", i + 1 < chars.count, chars[i + 1] == "|" || chars[i + 1] == "\\" {
                current.append(chars[i + 1])
                i += 2
                continue
            }

            // 代码段：按「等长反引号串」配对整段原样拷入（段内的 \| 和 | 都是字面量）。
            // 以前用一个 inCode 布尔来回翻转：行内出现一个落单的反引号，后面所有竖线
            // 就都被当成正文，整行只剩一个单元格；``a`b`` 这类双反引号也配错。
            if ch == "`" {
                var run = 1
                while i + run < chars.count, chars[i + run] == "`" { run += 1 }
                var j = i + run
                var close = -1
                while j < chars.count {
                    if chars[j] == "`" {
                        var r = 1
                        while j + r < chars.count, chars[j + r] == "`" { r += 1 }
                        if r == run { close = j; break }
                        j += r
                    } else {
                        j += 1
                    }
                }
                if close >= 0 {
                    // GFM 表格规范：表格单元格的代码段内，转义竖线 `\|` 还原为字面 `|`，其余反斜杠原样保留。
                    let span = String(chars[i..<(close + run)]).replacingOccurrences(of: "\\|", with: "|")
                    current += span
                    i = close + run
                } else {
                    current += String(chars[i..<(i + run)])
                    i += run
                }
                continue
            }

            if ch == "|" {
                cells.append(current)
                current = ""
                i += 1
                continue
            }

            current.append(ch)
            i += 1
        }
        cells.append(current)
        if let f = cells.first, f.trimmingCharacters(in: .whitespaces).isEmpty { cells.removeFirst() }
        if let l = cells.last, l.trimmingCharacters(in: .whitespaces).isEmpty { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func renderTable(_ lines: [SrcLine], from start: Int, ctx: RenderContext, annotate: Bool) -> (String, Int) {
        let header = splitTableRow(lines[start].text)
        let seps = splitTableRow(lines[start + 1].text)
        var aligns: [String] = []
        for s in seps {
            let left = s.hasPrefix(":")
            let right = s.hasSuffix(":")
            aligns.append(left && right ? "center" : (right ? "right" : (left ? "left" : "")))
        }
        let attr = annotate ? " data-src-line=\"\(lines[start].number)\"" : ""
        var html = "<table\(attr)>\n<thead>\n<tr>\n"
        for (i, h) in header.enumerated() {
            html += "<th\(alignAttr(aligns, i))>\(inline(h, ctx: ctx))</th>\n"
        }
        html += "</tr>\n</thead>\n<tbody>\n"
        var i = start + 2
        while i < lines.count {
            let l = lines[i].text
            if l.trimmingCharacters(in: .whitespaces).isEmpty || !l.contains("|") { break }
            let cells = splitTableRow(l)
            let rowAttr = annotate ? " data-src-line=\"\(lines[i].number)\"" : ""
            html += "<tr\(rowAttr)>\n"
            for (j, c) in cells.enumerated() {
                html += "<td\(alignAttr(aligns, j))>\(inline(c, ctx: ctx))</td>\n"
            }
            html += "</tr>\n"
            i += 1
        }
        html += "</tbody>\n</table>"
        return (html, i)
    }

    private static func alignAttr(_ aligns: [String], _ index: Int) -> String {
        guard index < aligns.count, !aligns[index].isEmpty else { return "" }
        return " style=\"text-align:\(aligns[index])\""
    }

    // MARK: 行内渲染

    private static func inlineParagraph(_ lines: [String], ctx: RenderContext) -> String {
        var combined = ""
        for (index, rawLine) in lines.enumerated() {
            var content = rawLine
            var hard = false
            if content.hasSuffix("\\") {
                hard = true
                content = String(content.dropLast())
            } else if content.hasSuffix("  ") {
                hard = true
                content = content.trimmingCharacters(in: .whitespaces)
            }
            combined += content
            if index < lines.count - 1 {
                combined += hard ? "\u{0001}" : "\n"
            }
        }
        var html = inline(combined, ctx: ctx)
        html = html.replacingOccurrences(of: "\u{0001}", with: "<br/>\n")
        return html
    }

    /// 行内数学节点（KaTeX 渲染由预览层完成；首尾为原文回退）
    private static func inlineMathNode(tex: String, display: Bool) -> String {
        let attr = escapeHTML(tex)
        let cls = display ? "mw-math mw-math-display" : "mw-math"
        return "<span class=\"\(cls)\" data-tex=\"\(attr)\">\(attr)</span>"
    }

    /// 链接文字里的行内标记（**粗体**、*斜体*、~~删除线~~）。
    /// 只做文本层面的替换：不能递归调 inline()，那会开一个空的 stash 存储，
    /// 把前面已经占位的行内代码/公式占位符解析成空串，`[`code`](u)` 就只剩个空链接。
    private static func inlineLabel(_ label: String) -> String {
        guard label.contains("*") || label.contains("_") || label.contains("~~") || label.contains("`") else {
            return escapeHTML(label)
        }
        var t = label
        // 占位符表同时装「行内代码」与「反斜杠转义」两类片段
        var codes: [String] = []
        // 链接文字里的反斜杠转义必须先吃掉：`[\*不是斜体\*](u)` 若先跑斜体规则，
        // 两个星号已经被配成一对包进 <em>，再转义就只剩下一对孤零零的反斜杠。
        t = replaceRegex(t, labelEscapeRegex) { m, ns in
            let ch = group(m, 1, ns)
            codes.append(escapeHTML(ch))
            return "\u{E010}\(codes.count - 1)\u{E011}"
        }
        // 行内代码在链接文字里也要保留（`[`code`](u)` 很常见）：抽成占位符
        t = replaceRegex(t, labelCodeRegex) { m, ns in
            var code = group(m, 2, ns)
            if code.count >= 2, code.hasPrefix(" "), code.hasSuffix(" "),
               !code.trimmingCharacters(in: .whitespaces).isEmpty {
                code = String(code.dropFirst().dropLast())
            }
            codes.append("<code>\(escapeHTML(code))</code>")
            return "\u{E010}\(codes.count - 1)\u{E011}"
        }
        t = escapeHTML(t)
        if t.utf8.contains(0x2A) {
            t = replaceRegex(t, boldItalicStarRegex) { m, ns in "<strong><em>\(group(m, 1, ns))</em></strong>" }
            t = replaceRegex(t, boldStarRegex) { m, ns in "<strong>\(group(m, 1, ns))</strong>" }
            t = replaceRegex(t, italicStarRegex) { m, ns in "<em>\(group(m, 1, ns))</em>" }
        }
        if t.utf8.contains(0x5F) {
            t = replaceRegex(t, boldUnderRegex) { m, ns in "<strong>\(group(m, 1, ns))</strong>" }
            t = replaceRegex(t, italicUnderRegex) { m, ns in "<em>\(group(m, 1, ns))</em>" }
        }
        if t.utf8.contains(0x7E) {
            t = replaceRegex(t, strikeRegex) { m, ns in "<del>\(group(m, 1, ns))</del>" }
        }
        if !codes.isEmpty {
            t = replaceRegex(t, labelPlaceholderRegex) { m, ns in
                let idx = Int(group(m, 1, ns)) ?? 0
                return idx < codes.count ? codes[idx] : ""
            }
        }
        return t
    }

    static func inline(_ text: String) -> String {
        inline(text, ctx: nil)
    }

    static func inline(_ text: String, ctx: RenderContext?) -> String {
        // 单趟 UTF-8 特征扫描：普通纯文本段落直接走 escapeHTML 快路径，跳过全部 15 条正则与 Array(text) 拷贝
        var hasBackslash = false
        var hasTick = false
        var hasDollar = false
        var hasBracket = false
        var hasBang = false
        var hasLt = false
        var hasStar = false
        var hasUnder = false
        var hasTilde = false
        for b in text.utf8 {
            switch b {
            case 0x5C: hasBackslash = true // \
            case 0x60: hasTick = true      // `
            case 0x24: hasDollar = true    // $
            case 0x5B: hasBracket = true   // [
            case 0x21: hasBang = true      // !
            case 0x3C: hasLt = true        // <
            case 0x2A: hasStar = true      // *
            case 0x5F: hasUnder = true     // _
            case 0x7E: hasTilde = true     // ~
            default: break
            }
        }
        if !hasBackslash && !hasTick && !hasDollar && !hasBracket && !hasLt && !hasStar && !hasUnder && !hasTilde {
            return escapeHTML(text)
        }

        // 选取输入中绝不出现的私有区定界符，防止用户输入伪造占位符注入已暂存的 HTML
        var tokOpen = "\u{E001}"
        while text.contains(tokOpen) { tokOpen += "\u{E001}" }
        var tokClose = "\u{E002}"
        while text.contains(tokClose) { tokClose += "\u{E002}" }
        let tokRe: NSRegularExpression = (tokOpen == "\u{E001}" && tokClose == "\u{E002}")
            ? defaultTokRegex
            : (regex(NSRegularExpression.escapedPattern(for: tokOpen) + "(\\d+)" + NSRegularExpression.escapedPattern(for: tokClose)) ?? defaultTokRegex)

        var store: [(html: String, raw: String)] = []
        func stash(_ html: String, raw: String) -> String {
            store.append((html, raw))
            return "\(tokOpen)\(store.count - 1)\(tokClose)"
        }
        func unstash(_ s: String) -> String {
            guard !store.isEmpty else { return s }
            var current = s
            var rounds = 0
            while rounds < 12 {
                let next = replaceRegex(current, tokRe) { m, ns in
                    let idx = Int(group(m, 1, ns)) ?? 0
                    return idx < store.count ? store[idx].html : ""
                }
                if next == current { break }
                current = next
                rounds += 1
            }
            return current
        }
        func expandRaw(_ s: String) -> String {
            guard !store.isEmpty else { return s }
            var current = s
            var rounds = 0
            while rounds < 12 {
                let next = replaceRegex(current, tokRe) { m, ns in
                    let idx = Int(group(m, 1, ns)) ?? 0
                    return idx < store.count ? store[idx].raw : ""
                }
                if next == current { break }
                current = next
                rounds += 1
            }
            return current
        }

        // 1–3) 仅在存在 \ / ` / $ 时执行单趟扫描
        var t: String
        if hasBackslash || hasTick || hasDollar {
            let escapable: Set<Character> = Set("\\`*_{}[]()#+-.!~>|\"'$^")
            t = ""
            t.reserveCapacity(text.count)
            let chars = Array(text)
            let count = chars.count
            var pos = 0
            while pos < count {
                let ch = chars[pos]
                if ch == "\\", pos + 1 < count, escapable.contains(chars[pos + 1]) {
                    let lit = String(chars[pos + 1])
                    t += stash(escapeHTML(lit), raw: lit)
                    pos += 2
                    continue
                }
                if ch == "`" {
                    var ticks = 0
                    while pos + ticks < count, chars[pos + ticks] == "`" { ticks += 1 }
                    var scan = pos + ticks
                    var closeStart = -1
                    while scan < count {
                        if chars[scan] == "`" {
                            var run = 0
                            while scan + run < count, chars[scan + run] == "`" { run += 1 }
                            if run == ticks { closeStart = scan; break }
                            scan += run
                        } else {
                            scan += 1
                        }
                    }
                    if closeStart > pos + ticks {
                        var code = String(chars[(pos + ticks)..<closeStart])
                        let raw = String(chars[pos..<(closeStart + ticks)])
                        if code.count >= 2, code.hasPrefix(" "), code.hasSuffix(" "),
                           !code.trimmingCharacters(in: .whitespaces).isEmpty {
                            code = String(code.dropFirst().dropLast())
                        }
                        t += stash("<code>\(escapeHTML(code))</code>", raw: raw)
                        pos = closeStart + ticks
                        continue
                    } else {
                        t += String(repeating: "`", count: ticks)
                        pos += ticks
                        continue
                    }
                }
                if ch == "$", pos + 1 < count, chars[pos + 1] == "$" {
                    var scan = pos + 2
                    var closeStart = -1
                    while scan + 1 < count {
                        if chars[scan] == "$", chars[scan + 1] == "$",
                           !(scan + 2 < count && chars[scan + 2] == "$") {
                            closeStart = scan
                            break
                        }
                        scan += 1
                    }
                    if closeStart > pos + 2 {
                        let tex = String(chars[(pos + 2)..<closeStart])
                        let raw = String(chars[pos..<(closeStart + 2)])
                        t += stash(inlineMathNode(tex: tex, display: true), raw: raw)
                        pos = closeStart + 2
                        continue
                    }
                }
                if ch == "$",
                   !(pos + 1 < count && chars[pos + 1] == "$"),
                   pos + 1 < count, !chars[pos + 1].isWhitespace, chars[pos + 1] != "\n" {
                    var scan = pos + 1
                    var closeStart = -1
                    while scan < count, chars[scan] != "\n" {
                        if chars[scan] == "\\", scan + 1 < count, chars[scan + 1] == "$" {
                            scan += 2
                            continue
                        }
                        if chars[scan] == "$" {
                            let prevOK = scan > pos + 1 && !chars[scan - 1].isWhitespace
                            let nextIsDollar = scan + 1 < count && chars[scan + 1] == "$"
                            let nextIsDigit = scan + 1 < count && chars[scan + 1].isASCII && chars[scan + 1].isNumber
                            if prevOK && !nextIsDollar && !nextIsDigit {
                                closeStart = scan
                                break
                            }
                        }
                        scan += 1
                    }
                    if closeStart > pos + 1 {
                        let tex = String(chars[(pos + 1)..<closeStart])
                        let raw = String(chars[pos...closeStart])
                        t += stash(inlineMathNode(tex: tex, display: false), raw: raw)
                        pos = closeStart + 1
                        continue
                    }
                }
                t.append(ch)
                pos += 1
            }
        } else {
            t = text
        }

        // 4–6) 仅在含 `[` 时跑图片 / 链接 / 脚注规则
        if hasBracket {
            if hasBang {
                t = replaceRegex(t, imgInlineRegex) { m, ns in
                    let rawFull = expandRaw(ns.substring(with: m.range))
                    let alt = expandRaw(group(m, 1, ns))
                    let url = expandRaw(group(m, 2, ns))
                    guard let safe = sanitizeURL(url) else { return "![" + alt + "](" + url + ")" }
                    var tag = "<img src=\"\(escapeHTML(safe))\" alt=\"\(escapeHTML(alt))\""
                    let title = expandRaw(group(m, 3, ns))
                    if !title.isEmpty { tag += " title=\"\(escapeHTML(title))\"" }
                    tag += ">"
                    return stash(tag, raw: rawFull)
                }
                if let ctx, !ctx.refs.isEmpty {
                    t = replaceRegex(t, imgRefRegex) { m, ns in
                        let rawFull = expandRaw(ns.substring(with: m.range))
                        let alt = expandRaw(group(m, 1, ns))
                        let refLabel = expandRaw(group(m, 2, ns))
                        let key = ctx.normalizeLabel(refLabel.isEmpty ? alt : refLabel)
                        guard let ref = ctx.refs[key], let safe = sanitizeURL(ref.url) else {
                            return ns.substring(with: m.range)
                        }
                        var tag = "<img src=\"\(escapeHTML(safe))\" alt=\"\(escapeHTML(alt))\""
                        if let title = ref.title { tag += " title=\"\(escapeHTML(title))\"" }
                        tag += ">"
                        return stash(tag, raw: rawFull)
                    }
                }
            }

            t = replaceRegex(t, linkInlineRegex) { m, ns in
                let rawFull = expandRaw(ns.substring(with: m.range))
                let label = group(m, 1, ns)
                let url = expandRaw(group(m, 2, ns))
                guard let safe = sanitizeURL(url) else { return "[" + label + "](" + url + ")" }
                var tag = "<a href=\"\(escapeHTML(safe))\""
                let title = expandRaw(group(m, 3, ns))
                if !title.isEmpty { tag += " title=\"\(escapeHTML(title))\"" }
                tag += ">\(inlineLabel(label))</a>"
                return stash(tag, raw: rawFull)
            }

            if let ctx, !ctx.refs.isEmpty {
                t = replaceRegex(t, linkRefRegex) { m, ns in
                    let rawFull = expandRaw(ns.substring(with: m.range))
                    let label = group(m, 1, ns)
                    let refLabel = expandRaw(group(m, 2, ns))
                    let key = ctx.normalizeLabel(refLabel.isEmpty ? expandRaw(label) : refLabel)
                    guard let ref = ctx.refs[key], let safe = sanitizeURL(ref.url) else {
                        return ns.substring(with: m.range)
                    }
                    var tag = "<a href=\"\(escapeHTML(safe))\""
                    if let title = ref.title { tag += " title=\"\(escapeHTML(title))\"" }
                    tag += ">\(inlineLabel(label))</a>"
                    return stash(tag, raw: rawFull)
                }
                t = replaceRegex(t, linkShortcutRegex) { m, ns in
                    let rawFull = expandRaw(ns.substring(with: m.range))
                    let label = group(m, 1, ns)
                    let key = ctx.normalizeLabel(expandRaw(label))
                    guard let ref = ctx.refs[key], let safe = sanitizeURL(ref.url) else {
                        return ns.substring(with: m.range)
                    }
                    var tag = "<a href=\"\(escapeHTML(safe))\""
                    if let title = ref.title { tag += " title=\"\(escapeHTML(title))\"" }
                    tag += ">\(inlineLabel(label))</a>"
                    return stash(tag, raw: rawFull)
                }
            }

            if let ctx, t.utf8.contains(0x5E) {
                t = replaceRegex(t, fnRefRegex) { m, ns in
                    let rawFull = expandRaw(ns.substring(with: m.range))
                    let id = expandRaw(group(m, 1, ns))
                    guard let (num, occurrence) = ctx.resolveFootnote(id) else {
                        return ns.substring(with: m.range)
                    }
                    let refId = occurrence > 1 ? "fnref-\(num)-\(occurrence)" : "fnref-\(num)"
                    return stash("<sup class=\"footnote-ref\"><a href=\"#fn-\(num)\" id=\"\(refId)\">\(num)</a></sup>", raw: rawFull)
                }
            }
        }

        // 7) 整段 HTML 转义（安全核心）
        t = escapeHTML(t)

        // 8) 自动链接
        if hasLt {
            t = replaceRegex(t, autoLinkRegex) { m, ns in
                let raw = expandRaw(group(m, 1, ns)).replacingOccurrences(of: "&amp;", with: "&")
                guard let safe = sanitizeURL(raw) else { return ns.substring(with: m.range) }
                return stash("<a href=\"\(escapeHTML(safe))\">\(escapeHTML(raw))</a>", raw: "<\(raw)>")
            }
        }

        // 9–10) 粗斜体 / 粗体 / 斜体
        if hasStar {
            t = replaceRegex(t, boldItalicStarRegex) { m, ns in "<strong><em>\(group(m, 1, ns))</em></strong>" }
            t = replaceRegex(t, boldStarRegex) { m, ns in "<strong>\(group(m, 1, ns))</strong>" }
            t = replaceRegex(t, italicStarRegex) { m, ns in "<em>\(group(m, 1, ns))</em>" }
        }
        if hasUnder {
            t = replaceRegex(t, boldUnderRegex) { m, ns in "<strong>\(group(m, 1, ns))</strong>" }
            t = replaceRegex(t, italicUnderRegex) { m, ns in "<em>\(group(m, 1, ns))</em>" }
        }

        // 11) 删除线
        if hasTilde {
            t = replaceRegex(t, strikeRegex) { m, ns in "<del>\(group(m, 1, ns))</del>" }
        }

        return unstash(t)
    }

    // MARK: 工具

    /// 正则缓存：`inline` 会对每个段落调用十几次，每次重新编译 NSRegularExpression
    /// 是长文渲染的主要开销（一屏能编译上千次）。模式串固定，缓存后直接复用。
    private final class RegexCache {
        static let shared = RegexCache()
        private let lock = NSLock()
        private var items: [String: NSRegularExpression] = [:]
        func regex(_ pattern: String) -> NSRegularExpression? {
            lock.lock()
            if let hit = items[pattern] { lock.unlock(); return hit }
            lock.unlock()
            guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
            lock.lock()
            // 上限只为防止异常输入无限膨胀；正常文档的模式种类是个固定小集合
            if items.count > 512 { items.removeAll(keepingCapacity: true) }
            items[pattern] = re
            lock.unlock()
            return re
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        RegexCache.shared.regex(pattern)
    }

    /// 安全地取第 i 个捕获组（实现见 RegexSafe.swift 的 NSTextCheckingResult 扩展）。
    /// 渲染器宁可少一个属性，也不能因为一条正则写错就让用户的稿子打不开。
    static func group(_ m: NSTextCheckingResult, _ i: Int, _ ns: NSString) -> String {
        m.group(i, in: ns)
    }

    static func replace(_ s: String, pattern: String, _ transform: (NSTextCheckingResult, NSString) -> String) -> String {
        guard let re = regex(pattern) else { return s }
        return replaceRegex(s, re, transform)
    }

    private static func replaceRegex(_ s: String, _ re: NSRegularExpression, _ transform: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        let matches = re.matches(in: s, range: full)
        guard !matches.isEmpty else { return s }
        var result = ""
        result.reserveCapacity(s.count + matches.count * 16)
        var cursor = 0
        for m in matches {
            if m.range.location < cursor { continue }
            result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            result += transform(m, ns)
            cursor = m.range.location + m.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    static func escapeHTML(_ s: String) -> String {
        var needsEscape = false
        for b in s.utf8 {
            if b == 0x26 || b == 0x3C || b == 0x3E || b == 0x22 {
                needsEscape = true
                break
            }
        }
        guard needsEscape else { return s }
        var out = ""
        out.reserveCapacity(s.count + 16)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(ch)
            }
        }
        return out
    }

    static func sanitizeURL(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        // 浏览器会剥离 URL 中的 C0 控制字符和 ASCII 制表符/换行后再解析协议，
        // 必须直接拦截，防止 `java\tscript:` 或 `\u{0001}javascript:` 绕过协议检查。
        if trimmed.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) { return nil }
        let normalized = String(trimmed.unicodeScalars.filter { !$0.properties.isWhitespace }).lowercased()
        if normalized.hasPrefix("javascript:") || normalized.hasPrefix("vbscript:") || normalized.hasPrefix("file:") { return nil }
        if normalized.hasPrefix("data:") {
            let safeDataPrefixes = ["data:image/png", "data:image/jpeg", "data:image/jpg",
                                    "data:image/gif", "data:image/webp", "data:image/bmp", "data:image/avif"]
            if !safeDataPrefixes.contains(where: { normalized.hasPrefix($0) }) { return nil }
        }
        return trimmed
    }

    // MARK: 大纲提取（侧栏大纲导航；与预览行号同源）

    /// 提取文档标题（层级 / 纯文本 / 行号）；围栏代码块内的 # 不计
    static func headings(_ markdown: String) -> [(level: Int, text: String, line: Int)] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rawLines = normalized.components(separatedBy: "\n")
        stripFrontMatter(&rawLines)
        let lines = rawLines
        var out: [(level: Int, text: String, line: Int)] = []
        var fence: Fence?
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if let active = fence {
                if isFenceEnd(line, fence: active) { fence = nil }
                i += 1
                continue
            }
            if let f = parseFenceStart(line) {
                fence = f
                i += 1
                continue
            }
            // 缩进代码块里的 `# 注释` 不是标题（parseATXHeading 内部已排除 4 格以上缩进）
            if let h = parseATXHeading(line) {
                out.append((h.level, plainInline(h.text), i + 1))
                i += 1
                continue
            }
            if i + 1 < lines.count, let level = setextLevel(lines[i + 1]),
               !line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append((level, plainInline(line.trimmingCharacters(in: .whitespaces)), i + 1))
                i += 2
                continue
            }
            i += 1
        }
        return out
    }

    // MARK: 标题锚点（站内 `#标题` 跳转）

    /// 预览壳 / 导出模板自己占用的 id。标题算出的 slug 撞上这些必须改名：
    /// `# 正文` → `content` 会把正文整片写进标题里（见 PreviewView 壳页的 `#content`）。
    static let reservedHeadingIDs: Set<String> = ["content"]

    /// 标题 → 锚点 id（GitHub 风格：小写、空格转连字符、去掉标点，保留中文）。
    ///
    /// 为什么需要它：预览层的 navigationDelegate 一直放行 `url.fragment != nil` 的导航，
    /// 但渲染出来的 `<h1>` 上从来没有 id，于是 `[见第二章](#第二章)` 在预览里点了
    /// 什么都不会发生 —— 看起来像链接坏了。脚注一直有 id（`fn-1`），站内链接反而没有。
    /// 先在标题文本上剥掉行内标记再算，`## 有**粗**体` 与 `## 有粗体` 落到同一个锚点。
    static func headingSlug(_ rawText: String) -> String {
        let text = plainInline(rawText).lowercased()
        var out = ""
        var pendingDash = false
        for ch in text {
            if ch.isWhitespace {
                if !out.isEmpty { pendingDash = true }
                continue
            }
            // 字母（含中日韩）、数字、连字符、下划线保留；其余标点一律丢掉。
            // `Character.isLetter` 对汉字为真，所以中英混排的标题都能得到可读的 slug。
            let keep = ch.isLetter || ch.isNumber || ch == "-" || ch == "_"
            guard keep else { continue }
            if pendingDash {
                out.append("-")
                pendingDash = false
            }
            out.append(ch)
        }
        // 首尾的连字符没有意义（`# 标题！` 不该变成 `标题-`）
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// 标题元素上的 ` id="…"` 片段（含替换上下文里的去重与脚注避让）
    private static func headingAnchor(_ text: String, ctx: RenderContext?) -> String {
        guard let ctx else { return "" }
        return " id=\"\(escapeHTML(ctx.headingID(for: text)))\""
    }

    /// 行内标记剥离（供大纲显示）：粗体/斜体/代码/链接/图片 → 纯文本
    static func plainInline(_ s: String) -> String {
        var t = inline(s, ctx: nil)
        if t.utf8.contains(0x3C) {
            let ns = t as NSString
            t = htmlTagStripRegex.stringByReplacingMatches(in: t, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        if t.utf8.contains(0x26) {
            t = t.replacingOccurrences(of: "&lt;", with: "<")
            t = t.replacingOccurrences(of: "&gt;", with: ">")
            t = t.replacingOccurrences(of: "&quot;", with: "\"")
            t = t.replacingOccurrences(of: "&amp;", with: "&")
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    // MARK: 统计

    static func charCount(_ text: String) -> Int { text.count }

    static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 {
                // ASCII 快路径：零 CharacterSet 桥接
                if (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                    if !inWord { count += 1; inWord = true }
                } else {
                    inWord = false
                }
            } else if (v >= 0x4E00 && v <= 0x9FFF)
                        || (v >= 0x3400 && v <= 0x4DBF)
                        || (v >= 0xF900 && v <= 0xFAFF)
                        || (v >= 0x3040 && v <= 0x30FF)
                        || (v >= 0xAC00 && v <= 0xD7AF) {
                count += 1
                inWord = false
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                if !inWord { count += 1; inWord = true }
            } else {
                inWord = false
            }
        }
        return count
    }
}
