import Foundation

// MARK: - 列表续行 / 缩进分析（纯逻辑，可无头自检）
// 供 MarkTextView 的 insertNewline / insertTab / insertBacktab 拦截使用。

/// 围栏代码块的配对规则（纯逻辑，可无头自检）。
///
/// 以前编辑器和渲染器各写一套「像不像围栏」的判断，而且都以「标记行条数的奇偶」定内外：
/// 于是文档里写「用 Markdown 讲 Markdown」时，四反引号块里那句 ```js 会被当成闭合栏，
/// 后面的正文整段失去高亮、回车不再续列表、Tab 变成插空格，而且保存重开也不会自愈。
/// 现在统一按 CommonMark 的配对规则：开栏记下「字符 + 长度」，闭合必须同字符、
/// 长度不短于开栏、且标记后面没有语言；其余长得像标记的行都只是代码内容。
enum FencePairing {

    struct Marker: Equatable {
        let ch: Character
        let run: Int
        let info: String
    }

    /// 一行如果是围栏标记，返回它的字符、长度与语言部分（调用方不必先 trim；兼容 CRLF）
    static func marker(in raw: String) -> Marker? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = line.first, first == "`" || first == "~" else { return nil }
        var run = 0
        for ch in line { if ch == first { run += 1 } else { break } }
        guard run >= 3 else { return nil }
        let info = String(line.dropFirst(run))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 开栏的语言串里不该出现反引号：```a`b 这种半截输入不算标记
        guard !(first == "`" && info.contains("`")) else { return nil }
        return Marker(ch: first, run: run, info: info)
    }

    /// 参与「内外翻转」的标记行（0-based、升序）。
    /// 开栏一出现就记进去（没等到闭合也算），否则文末那个还没写完的 ``` 会让它后面
    /// 的正文被当成普通段落；闭合行也记，两部分加起来必然是「奇偶成对」的结构。
    static func pairingLines(_ lines: [String]) -> [Int] {
        var out: [Int] = []
        var open: Marker?
        for (i, raw) in lines.enumerated() {
            guard let m = marker(in: raw) else { continue }
            if let o = open {
                // 闭合条件：同字符、长度不短于开栏、后面没有语言
                if m.ch == o.ch, m.run >= o.run, m.info.isEmpty {
                    out.append(i)
                    open = nil
                }
            } else {
                out.append(i)
                open = m
            }
        }
        return out
    }

    /// 第 lineIndex 行（0-based）是否落在围栏内部（闭合栏那一行本身也算「栏内」）
    static func isInside(lineIndex: Int, pairingLines: [Int]) -> Bool {
        var lo = 0, hi = pairingLines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pairingLines[mid] < lineIndex { lo = mid + 1 } else { hi = mid }
        }
        return lo % 2 == 1
    }
}

enum ListContinuation {

    /// 列表标记正则、任务框正则都编译一次就好：原来每次按回车、每次 Tab 都在热路径上
    /// `try? NSRegularExpression(pattern:)`，长稿里连续敲回车能明显感觉到输入延迟。
    private static let listPattern = try? NSRegularExpression(pattern: "^(\\s*)(?:([-*+])|(\\d{1,9})([.)]))[ \\t]+(.*)$")
    private static let checkboxPattern = try? NSRegularExpression(pattern: "^\\[[ xX]\\][ \\t]*")
    private static let listLineRegex = try? NSRegularExpression(pattern: "^\\s*(?:[-*+]|\\d{1,9}[.)])\\s")

    struct Action {
        /// 需要插入的文本（含换行）；为 nil 时看 exitPrefixRange
        let insertText: String?
        /// 需要移除的列表前缀范围（退出列表；替换为换行）
        let exitPrefixRange: NSRange?
    }

    /// 光标前是否处于 ``` / ~~~ 围栏内（走与编辑器同一套配对规则）。
    /// 以前这里只按「行首是不是 ``` 或 ~~~」数奇偶，和编辑器、渲染器各说各话：
    /// 四反引号块里的 ```js 会被当成闭合栏，于是代码块里按回车会续出列表符。
    static func insideFence(_ text: String, cursorLocation: Int) -> Bool {
        let ns = text as NSString
        let loc = min(max(0, cursorLocation), ns.length)
        let before = ns.substring(to: loc)
        // 光标所在行本身不算（行首按回车时它还是「将要成为正文的那一行」）
        var lines = before.components(separatedBy: "\n")
        let lineIndex = max(0, lines.count - 1)
        if lineIndex < lines.count { lines.removeSubrange(lineIndex..<lines.count) }
        return FencePairing.isInside(lineIndex: lineIndex, pairingLines: FencePairing.pairingLines(lines))
    }

    /// 分析回车行为：返回续行插入 / 退出列表 / nil（默认行为）
    static func analyze(_ text: String, cursorLocation: Int, insideFence: Bool) -> Action? {
        guard !insideFence else { return nil }
        let ns = text as NSString
        let loc = min(max(0, cursorLocation), ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: loc, length: 0))
        var line = ns.substring(with: lineRange)
        while let last = line.unicodeScalars.last, last == "\n" || last == "\r" {
            line.unicodeScalars.removeLast()
        }
        let lineLength = (line as NSString).length

        // 标记匹配：缩进 + 无序/有序 + 空白 + 内容
        guard let re = listPattern else { return nil }
        let lineNS = line as NSString
        guard let m = re.firstMatch(in: line, options: [], range: NSRange(location: 0, length: lineNS.length)) else { return nil }

        // 组号一律走 groupRange / group：这条正则是「按回车」的热路径，
        // 哪天有人改了分组（比如给 "-" 再加个捕获括号），越界取值会当场抛异常，
        // 表现成「一按回车就闪退」，比崩溃日志还难查。
        let indent = m.group(1, in: lineNS)
        let isBullet = m.groupRange(2) != nil
        let bullet = isBullet ? m.group(2, in: lineNS) : ""
        let number = isBullet ? 0 : (Int(m.group(3, in: lineNS)) ?? 1)
        let delimiter = isBullet ? "" : m.group(4, in: lineNS)
        // 内容组（5）没参与匹配时没法算前缀长度，交给默认回车行为
        guard let restStart = m.groupLocation(5, in: lineNS) else { return nil }
        let rest = m.group(5, in: lineNS)

        // 任务框检测：rest 以 [x] / [ ] 开头（兼容无尾随空格的 GFM 写法）
        var checkboxLen = 0
        if let cRe = checkboxPattern,
           let cm = cRe.firstMatch(in: rest, options: [], range: NSRange(location: 0, length: (rest as NSString).length)) {
            checkboxLen = cm.range.length
        }
        let content = (rest as NSString).substring(from: min(checkboxLen, (rest as NSString).length))
        let isTask = checkboxLen > 0

        // 前缀终点（UTF-16）：缩进 + 标记 + 空白（+ 任务框 + 尾随空白）；并钳制到行内
        var prefixEnd = restStart + checkboxLen
        prefixEnd = min(prefixEnd, lineLength)

        // 光标位于前缀区域内（含多空格分隔的空白区）：不干预
        if loc - lineRange.location < prefixEnd { return nil }

        // 空项：退出列表（前缀替换为换行，光标落在行首）
        if content.isEmpty {
            return Action(insertText: nil, exitPrefixRange: NSRange(location: lineRange.location, length: prefixEnd))
        }

        // 续行前缀：无序沿用符号；有序编号递增并保留括号风格；任务项续为未勾选
        let newPrefix: String
        if isTask {
            // 保留原来的列表符号：* [x] 续行成 * [ ]，而不是突然变成 -，否则同列表会被渲染器切断
            newPrefix = isBullet ? indent + bullet + " [ ] " : indent + "\(number + 1)\(delimiter) [ ] "
        } else if isBullet {
            newPrefix = indent + bullet + " "
        } else {
            newPrefix = indent + "\(number + 1)\(delimiter) "
        }
        return Action(insertText: "\n" + newPrefix, exitPrefixRange: nil)
    }

    /// 光标所在行是否为列表行（Tab 缩进判断用）
    static func lineInfo(_ text: String, cursorLocation: Int) -> (lineStart: Int, isList: Bool) {
        let ns = text as NSString
        let loc = min(max(0, cursorLocation), ns.length)
        let lineRange = ns.lineRange(for: NSRange(location: loc, length: 0))
        let line = ns.substring(with: lineRange)
        let isList = listLineRegex?.firstMatch(in: line, options: [],
                                               range: NSRange(location: 0, length: (line as NSString).length)) != nil
        return (lineRange.location, isList)
    }

    // MARK: 整块缩进（选中多行后 Tab / ⇧Tab）

    /// 对一段「整行」文本逐行加 / 减缩进，返回新文本与「首行 / 整块」的字符位移。
    /// 抽成纯函数是为了能无头自检：以前这段逻辑直接写在 NSTextView 子类里，
    /// 只能靠手敲验证，而它一出错就是「按 Tab 把选中的整段吃掉了」这种丢内容的事故。
    struct BlockIndent {
        let text: String
        let firstLineDelta: Int
        let totalDelta: Int
        /// 文本没有变化（例如全部已是顶格，反缩进无事可做）
        var unchanged: Bool { firstLineDelta == 0 && totalDelta == 0 }
    }

    /// - Parameter width: 每级缩进的空格数（与 Tab 键在列表里的行为一致，默认 2）
    static func indentBlock(_ block: String, outdent: Bool, width: Int = 2) -> BlockIndent {
        var out = ""
        var firstLineDelta = 0
        var totalDelta = 0
        let width = max(1, width)
        let lines = block.components(separatedBy: "\n")
        let blockEndsWithLF = block.unicodeScalars.last == "\n"
        for (i, line) in lines.enumerated() {
            // components 在结尾换行处会多切出一个空串，它不代表真实的一行：
            // 倒数第二行末尾那个 \n 已经由下面的 `if i < lines.count - 1` 补上了，
            // 所以这里不能再补一次（否则每缩进一次块尾就多一行空白），直接跳过。
            let isTrailingPhantom = (i == lines.count - 1 && line.isEmpty && blockEndsWithLF)
            if isTrailingPhantom { continue }
            var delta = 0
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // 空行不补缩进（否则整段尾部会拖一串空白），反缩进也无事可做
                out += line
            } else if outdent {
                // 制表符按「一个字符」退掉，不折算成 4 格：选区长度按字符算才对得上
                var drop = 0
                if line.hasPrefix("\t") {
                    drop = 1
                } else {
                    for ch in line {
                        if ch == " " && drop < width { drop += 1 } else { break }
                    }
                }
                out += String(line.dropFirst(drop))
                delta = -drop
            } else {
                out += String(repeating: " ", count: width) + line
                delta = width
            }
            if i == 0 { firstLineDelta = delta }
            totalDelta += delta
            if i < lines.count - 1 { out += "\n" }
        }
        return BlockIndent(text: out, firstLineDelta: firstLineDelta, totalDelta: totalDelta)
    }
}
