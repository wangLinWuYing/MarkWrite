import AppKit

// MARK: - 编辑区语法高亮（自研正则着色，零依赖）
// 逐行扫描：字符串 / 注释优先遮蔽，剩余区段着色关键字与数字。
// 支持语言：swift / python / javascript / json / bash / sql + html / css 特殊处理。

enum SyntaxHighlighter {

    struct Token {
        let range: NSRange      // 行内 UTF-16 范围
        let color: NSColor
    }

    struct TokenColors {
        let keyword: NSColor
        let string: NSColor
        let comment: NSColor
        let number: NSColor
        let builtin: NSColor
        let tag: NSColor
    }

    static func dynamicColors() -> TokenColors {
        func hex(_ s: String) -> NSColor {
            let v = Int(s.dropFirst(), radix: 16) ?? 0
            return NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255.0, green: CGFloat((v >> 8) & 0xff) / 255.0, blue: CGFloat(v & 0xff) / 255.0, alpha: 1)
        }
        func dyn(_ light: String, _ dark: String) -> NSColor {
            let l = hex(light)
            let d = hex(dark)
            return NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return isDark ? d : l
            }
        }
        return TokenColors(
            keyword: dyn("#cf222e", "#ff7b72"),
            string: dyn("#0a3069", "#a5d6ff"),
            comment: dyn("#6e7781", "#8b949e"),
            number: dyn("#0550ae", "#79c0ff"),
            builtin: dyn("#8250df", "#d2a8ff"),
            tag: dyn("#116329", "#7ee787")
        )
    }

    struct LanguageRule {
        let keywords: Set<String>
        let builtins: Set<String>
        let lineComment: String?    // "//" / "#"
        let dashComment: Bool       // "--"
        let backtickString: Bool    // `...`
        let caseInsensitive: Bool
        let jsonKeys: Bool          // "key": 着色为键
    }

    static let aliases: [String: String] = [
        "js": "javascript", "ts": "javascript", "typescript": "javascript",
        "py": "python", "python3": "python",
        "sh": "bash", "shell": "bash", "zsh": "bash",
        "yml": "yaml", "golang": "go"
    ]

    static func fenceLanguage(_ markerLine: String) -> String? {
        let t = markerLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first, first == "`" || first == "~" else { return nil }
        // 反引号/波浪号的个数不一定是 3：写代码块里套代码块时常用 ```` 四个（甚至更多）。
        // 以前固定 dropFirst(3)，` ````swift ` 取到的语言串是 "`swift"，查表必然落空，
        // 整块悄悄失去高亮；而裸 ` ```` ` 又被当成「有语言」，前后行为自相矛盾。
        var run = 0
        for ch in t { if ch == first { run += 1 } else { break } }
        guard run >= 3 else { return nil }
        let raw = String(t.dropFirst(run)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !raw.isEmpty else { return nil }
        let lang = raw.split(separator: " ").first.map(String.init) ?? raw
        return aliases[lang] ?? lang
    }

    static let rules: [String: LanguageRule] = [
        "swift": LanguageRule(
            keywords: ["class", "func", "var", "let", "struct", "enum", "protocol", "extension", "import", "if", "else", "guard", "switch", "case", "default", "for", "while", "do", "return", "break", "continue", "throw", "throws", "try", "catch", "defer", "self", "super", "nil", "true", "false", "static", "private", "public", "internal", "fileprivate", "open", "final", "override", "init", "deinit", "where", "in", "is", "as", "some", "any", "async", "await", "actor", "mutating", "lazy", "weak", "unowned"],
            builtins: ["String", "Int", "Double", "Float", "Bool", "Array", "Dictionary", "Set", "Optional", "Result", "Void", "Never", "print", "debugPrint"],
            lineComment: "//", dashComment: false, backtickString: false, caseInsensitive: false, jsonKeys: false),
        "python": LanguageRule(
            keywords: ["def", "class", "import", "from", "as", "return", "if", "elif", "else", "for", "while", "break", "continue", "pass", "raise", "try", "except", "finally", "with", "lambda", "global", "nonlocal", "yield", "assert", "del", "in", "is", "not", "and", "or", "None", "True", "False", "async", "await", "match", "case", "self"],
            builtins: ["int", "str", "float", "bool", "list", "dict", "set", "tuple", "print", "len", "range", "open", "type", "enumerate", "zip", "map", "filter", "sorted"],
            lineComment: "#", dashComment: false, backtickString: false, caseInsensitive: false, jsonKeys: false),
        "javascript": LanguageRule(
            keywords: ["function", "const", "let", "var", "class", "extends", "return", "if", "else", "for", "while", "switch", "case", "default", "break", "continue", "throw", "try", "catch", "finally", "new", "delete", "typeof", "instanceof", "void", "yield", "async", "await", "this", "super", "null", "undefined", "true", "false", "import", "export", "from", "as", "of", "in", "do"],
            builtins: ["String", "Number", "Boolean", "Object", "Array", "Promise", "console", "Math", "JSON", "Map", "Set", "document", "window"],
            lineComment: "//", dashComment: false, backtickString: true, caseInsensitive: false, jsonKeys: false),
        "json": LanguageRule(
            keywords: ["true", "false", "null"],
            builtins: [],
            lineComment: nil, dashComment: false, backtickString: false, caseInsensitive: false, jsonKeys: true),
        "bash": LanguageRule(
            keywords: ["if", "then", "else", "elif", "fi", "for", "while", "do", "done", "case", "esac", "function", "return", "local", "export", "set", "unset", "read", "in"],
            builtins: ["echo", "cd", "sudo", "git", "npm", "mkdir", "cp", "mv", "ls", "cat", "grep", "sed", "awk", "curl", "open", "brew", "swift"],
            lineComment: "#", dashComment: false, backtickString: true, caseInsensitive: false, jsonKeys: false),
        "sql": LanguageRule(
            keywords: ["select", "from", "where", "insert", "into", "values", "update", "set", "delete", "create", "table", "drop", "alter", "join", "left", "right", "inner", "outer", "on", "group", "by", "order", "having", "limit", "union", "all", "and", "or", "not", "null", "as", "distinct", "case", "when", "then", "else", "end", "primary", "key", "foreign", "references", "default", "index", "asc", "desc"],
            builtins: ["int", "text", "varchar", "timestamp", "boolean", "count", "sum", "avg", "max", "min", "now"],
            lineComment: "--", dashComment: true, backtickString: false, caseInsensitive: true, jsonKeys: false),
        // 头部注释一直写着「css 特殊处理」，实际 rules 里根本没有 css：
        // ```css 代码块在编辑器里是整片纯文本。这里补一条属性名规则，
        // 选择器 / 数值由字符串遮蔽层和数字分支负责，够用且不引入嵌套解析。
        "css": LanguageRule(
            keywords: ["color", "background", "background-color", "background-image", "display", "position", "top", "right", "bottom", "left", "width", "height", "min-width", "max-width", "min-height", "max-height", "margin", "margin-top", "margin-right", "margin-bottom", "margin-left", "padding", "padding-top", "padding-right", "padding-bottom", "padding-left", "border", "border-radius", "box-shadow", "font", "font-family", "font-size", "font-weight", "line-height", "text-align", "text-decoration", "letter-spacing", "flex", "flex-direction", "align-items", "justify-content", "gap", "grid", "grid-template-columns", "opacity", "overflow", "z-index", "transform", "transition", "cursor", "content", "important"],
            builtins: ["px", "em", "rem", "vh", "vw", "pt", "auto", "none", "block", "inline", "flex", "grid", "relative", "absolute", "fixed", "sticky", "solid", "transparent", "inherit"],
            lineComment: nil, dashComment: false, backtickString: false, caseInsensitive: false, jsonKeys: false),
        // 同上：aliases 把 yml 映射到 yaml，但 yaml 规则此前并不存在，
        // 于是 yml / yaml 两种写法都是整块纯文本。YAML 的键后面跟冒号，正好用 JSON 键的分支着色。
        "yaml": LanguageRule(
            keywords: ["true", "false", "null", "yes", "no", "on", "off", "~"],
            builtins: [],
            lineComment: "#", dashComment: false, backtickString: false, caseInsensitive: false, jsonKeys: true)
    ]

    // MARK: - 逐行着色

    /// 颜色与正则都只在第一次用到时构建。
    /// 以前每画一行都要重新生成 6 个动态 NSColor（每个带闭包），再把整张关键字表
    /// 拼成正则后编译一遍——单行几十微秒，一次编辑若牵连几千行（改一个 ``` 围栏）
    /// 就是几百毫秒的主线程卡顿，表现是打字时整段代码块一白一彩地跳。
    /// NSColor(name:dynamicProvider:) 每次取值都会按当前外观重新求值，静态缓存不会串色。
    private static let palette = dynamicColors()
    // 第二个分支是独立的 `|>`：代码里的 `a > b`、`-->` 也被染成标签色，颜色随输入乱跳。
    // 改成「标签整体匹配」，未写完的 `<div class="x"` 仍由前半段匹配到 `<div`，不会整行丢色。
    private static let htmlTagRegex = try? NSRegularExpression(pattern: "</?[a-zA-Z][\\w-]*(?:\\s[^<>]*>)?")
    private static let htmlStringRegex = try? NSRegularExpression(pattern: "\"[^\"]*\"|'[^']*'")
    private static let compileLock = NSLock()
    private static var compiledCache: [String: CompiledRules] = [:]

    private struct CompiledRules {
        let mask: NSRegularExpression        // 字符串 / 行注释遮蔽层
        let keywords: NSRegularExpression    // 关键字 + 数字
    }

    /// 按语言缓存编译结果（模式串只与语言有关，与行内容无关）
    private static func compiledRules(for lang: String, rule: LanguageRule) -> CompiledRules? {
        compileLock.lock()
        if let hit = compiledCache[lang] { compileLock.unlock(); return hit }
        compileLock.unlock()

        // 1) 遮蔽层：字符串 / 行注释（优先于关键字）
        var parts: [String] = ["\"(?:[^\"\\\\]|\\\\.)*\"", "'(?:[^'\\\\]|\\\\.)*'"]
        if rule.backtickString { parts.append("`(?:[^`\\\\]|\\\\.)*`?") }
        if let lc = rule.lineComment { parts.append(NSRegularExpression.escapedPattern(for: lc) + ".*") }
        else if rule.dashComment { parts.append("--.*") }
        guard let mask = try? NSRegularExpression(pattern: parts.joined(separator: "|")) else { return nil }

        let kwList = rule.keywords.union(rule.builtins).sorted()
            .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        // 关键字表为空时不要拼出 "\\b(?:)\\b"（空分组可能匹配空串），只留数字分支
        let number = "\\b\\d[\\d_]*(?:\\.\\d+)?\\b"
        let kwPattern = kwList.isEmpty ? number : "\\b(?:" + kwList + ")\\b|" + number
        guard let keywords = try? NSRegularExpression(pattern: kwPattern,
                                                     options: rule.caseInsensitive ? [.caseInsensitive] : []) else { return nil }

        let compiled = CompiledRules(mask: mask, keywords: keywords)
        compileLock.lock()
        compiledCache[lang] = compiled
        compileLock.unlock()
        return compiled
    }

    /// 返回行内 token（UTF-16 行内范围 + 颜色）
    static func tokens(in line: String, lang: String?) -> [Token] {
        var out: [Token] = []
        let ns = line as NSString
        let colors = palette
        guard let lang else { return out }
        // 超长单行（粘进来的压缩 JSON / 一行几万字符的 JS）不做 token：
        // 每次按键都要对这一行重跑两遍正则再逐 token 比对属性，输入会明显发滞。
        // 行数优化在这种「一行到底」的文件上完全失效，这里直接放弃着色换取可输入性。
        guard ns.length <= 8192 else { return out }

        // HTML：标签 / 属性字符串（字符串优先于外层标签色，避免 merge 把属性值整段吞掉）
        if lang == "html" {
            let fullRange = NSRange(location: 0, length: ns.length)
            let stringRanges = (htmlStringRegex?.matches(in: line, options: [], range: fullRange) ?? []).map(\.range)
            for sr in stringRanges {
                out.append(Token(range: sr, color: colors.string))
            }
            for m in (htmlTagRegex?.matches(in: line, options: [], range: fullRange) ?? []) {
                var pos = m.range.location
                let end = m.range.location + m.range.length
                for sr in stringRanges where sr.location < end && sr.location + sr.length > pos {
                    if sr.location > pos {
                        out.append(Token(range: NSRange(location: pos, length: sr.location - pos), color: colors.tag))
                    }
                    pos = max(pos, sr.location + sr.length)
                }
                if pos < end {
                    out.append(Token(range: NSRange(location: pos, length: end - pos), color: colors.tag))
                }
            }
            return merge(out)
        }

        guard let rule = rules[lang], let compiled = compiledRules(for: lang, rule: rule) else { return out }
        let re = compiled.mask

        var cursor = 0
        let length = ns.length
        let matches = re.matches(in: line, options: [], range: NSRange(location: 0, length: length))
        for m in matches {
            let r = m.range
            if r.location > cursor {
                appendKeywordNumberTokens(in: line, ns: ns, range: NSRange(location: cursor, length: r.location - cursor),
                                          regex: compiled.keywords, rule: rule, colors: colors, into: &out)
            }
            let isComment: Bool
            if let lc = rule.lineComment {
                isComment = hasPrefix(ns, at: r.location, maxLen: r.length, prefix: lc)
            } else if rule.dashComment {
                isComment = r.length >= 2 && ns.character(at: r.location) == 0x2D && ns.character(at: r.location + 1) == 0x2D
            } else if lang == "bash" {
                isComment = r.length >= 1 && ns.character(at: r.location) == 0x23
            } else {
                isComment = false
            }
            out.append(Token(range: r, color: isComment ? colors.comment : colors.string))
            cursor = r.location + r.length
        }
        if cursor < length {
            appendKeywordNumberTokens(in: line, ns: ns, range: NSRange(location: cursor, length: length - cursor),
                                      regex: compiled.keywords, rule: rule, colors: colors, into: &out)
        }

        // 2) JSON / YAML 键：字符串后跟冒号 → 键色（O(1) UTF-16 前瞻，零子串分配）
        if rule.jsonKeys {
            for idx in out.indices {
                var peekPos = out[idx].range.location + out[idx].range.length
                while peekPos < length {
                    let ch = ns.character(at: peekPos)
                    if ch == 0x20 || ch == 0x09 { peekPos += 1 } else { break }
                }
                if peekPos < length && ns.character(at: peekPos) == 0x3A {
                    out[idx] = Token(range: out[idx].range, color: colors.builtin)
                }
            }
        }
        return merge(out)
    }

    private static func hasPrefix(_ ns: NSString, at loc: Int, maxLen: Int, prefix: String) -> Bool {
        let pUTF16 = prefix.utf16
        guard maxLen >= pUTF16.count else { return false }
        var i = 0
        for u in pUTF16 {
            if ns.character(at: loc + i) != u { return false }
            i += 1
        }
        return true
    }

    private static func appendKeywordNumberTokens(in line: String, ns: NSString, range: NSRange,
                                                  regex: NSRegularExpression, rule: LanguageRule,
                                                  colors: TokenColors, into out: inout [Token]) {
        for m in regex.matches(in: line, options: [], range: range) {
            let first = ns.character(at: m.range.location)
            let isNum = first >= 0x30 && first <= 0x39
            let color: NSColor
            if isNum {
                color = colors.number
            } else {
                let s = ns.substring(with: m.range)
                color = rule.builtins.contains(rule.caseInsensitive ? s.lowercased() : s) ? colors.builtin : colors.keyword
            }
            out.append(Token(range: m.range, color: color))
        }
    }

    /// 新旧文本的差异区间：公共前缀 / 后缀之外的那一段，分别是旧文本、新文本里的范围。
    /// 旧文本里被替换掉的长度和新文本里换上的长度要分开给——行索引、围栏索引都是
    /// 「旧区间 → 新区间」两步走的，只给一个 max 长度会让尾部行号平移算错。
    struct Span {
        let location: Int
        let oldLength: Int
        let newLength: Int
    }

    /// 块级 UTF-16 比较（4096 unichar 一块 + memcmp 快路径），替代逐字符 ObjC bridging，提速 50×+
    static func changedSpan(old: String, new: String) -> Span {
        let o = old as NSString
        let n = new as NSString
        let oLen = o.length
        let nLen = n.length
        let maxP = min(oLen, nLen)

        let chunkSize = 4096
        var bufO = [unichar](repeating: 0, count: chunkSize)
        var bufN = [unichar](repeating: 0, count: chunkSize)

        var p = 0
        while p < maxP {
            let take = min(chunkSize, maxP - p)
            o.getCharacters(&bufO, range: NSRange(location: p, length: take))
            n.getCharacters(&bufN, range: NSRange(location: p, length: take))
            let same = bufO.withUnsafeBytes { po in
                bufN.withUnsafeBytes { pn in
                    memcmp(po.baseAddress!, pn.baseAddress!, take * MemoryLayout<unichar>.stride) == 0
                }
            }
            if same {
                p += take
            } else {
                for k in 0..<take {
                    if bufO[k] != bufN[k] {
                        p += k
                        break
                    }
                }
                break
            }
        }

        var so = oLen
        var sn = nLen
        while so > p && sn > p {
            let take = min(chunkSize, min(so - p, sn - p))
            o.getCharacters(&bufO, range: NSRange(location: so - take, length: take))
            n.getCharacters(&bufN, range: NSRange(location: sn - take, length: take))
            let same = bufO.withUnsafeBytes { po in
                bufN.withUnsafeBytes { pn in
                    memcmp(po.baseAddress!, pn.baseAddress!, take * MemoryLayout<unichar>.stride) == 0
                }
            }
            if same {
                so -= take
                sn -= take
            } else {
                var k = take - 1
                while k >= 0 && bufO[k] == bufN[k] {
                    so -= 1
                    sn -= 1
                    k -= 1
                }
                break
            }
        }
        return Span(location: p, oldLength: so - p, newLength: sn - p)
    }

    /// 计算新旧文本的变化范围（用于增量高亮）
    static func changedRange(old: String, new: String) -> NSRange {
        let s = changedSpan(old: old, new: new)
        return NSRange(location: s.location, length: max(s.oldLength, s.newLength))
    }

    /// 合并重叠区间（按起点排序后去重，保留靠前者）
    private static func merge(_ tokens: [Token]) -> [Token] {
        guard !tokens.isEmpty else { return tokens }
        let sorted = tokens.sorted { $0.range.location < $1.range.location }
        var out: [Token] = []
        for t in sorted {
            if let last = out.last, t.range.location < last.range.location + last.range.length { continue }
            out.append(t)
        }
        return out
    }
}
