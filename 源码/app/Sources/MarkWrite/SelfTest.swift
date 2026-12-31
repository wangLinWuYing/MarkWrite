import Foundation

// MARK: - 无头自检（MarkWrite --selftest）
// 覆盖：块级/行内渲染、表格、安全转义、引用式链接、脚注、数学、Mermaid、
// 行号标注、统计、导出模板。退出码 0 表示全部通过。

/// `runBounded` 的返回值中转：后台闭包里写、主线程在信号量之后读。
/// 直接捕获一个 `var` 局部量在 Swift 5 模式下能编过，但语义上就是个跨线程写，
/// 用一个小盒子把这件事写明，也顺手避开 Strict Concurrency 下的告警。
private final class ResultBox<T> {
    var value: T?
}

func runSelfTestAndExit() -> Never {
    var passed = 0
    var failed = 0

    func report(_ ok: Bool, _ name: String, _ detail: String = "") {
        if ok {
            passed += 1
            print("  ✓ \(name)")
        } else {
            failed += 1
            print("  ✗ \(name)\(detail.isEmpty ? "" : "\n      \(detail)")")
        }
    }

    func containsTest(_ name: String, _ md: String, _ needle: String) {
        let out = MarkdownRenderer.render(md)
        report(out.contains(needle), name, "期望包含: \(needle)\n      实际输出: \(out)")
    }

    func notContainsTest(_ name: String, _ md: String, _ needle: String) {
        let out = MarkdownRenderer.render(md)
        report(!out.contains(needle), name, "不应包含: \(needle)\n      实际输出: \(out)")
    }

    func equalsTest(_ name: String, _ md: String, _ expected: String) {
        let out = MarkdownRenderer.render(md)
        report(out == expected, name, "期望: \(expected)\n      实际: \(out)")
    }

    /// 在后台线程跑一段可能卡死的逻辑，超过 `seconds` 秒没返回就返回 nil。
    /// 专给「符号链接成环」这类用例：环检测一旦失效不是断言失败，而是整个自检挂住，
    /// 日志里只留一个没有结尾的绿行 —— 那比一条红字难查得多。
    func runBounded<T>(_ seconds: Double, _ body: @escaping () -> T) -> T? {
        let box = ResultBox<T>()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = body()
            sem.signal()
        }
        return sem.wait(timeout: .now() + seconds) == .success ? box.value : nil
    }

    print("墨写 MarkWrite — 自检（渲染引擎 + 模板）")
    print("")
    print("== 块级元素 ==")
    equalsTest("一级标题", "# 标题", "<h1 data-src-line=\"1\" id=\"标题\">标题</h1>")
    equalsTest("标题内加粗", "## 有**粗**体", "<h2 data-src-line=\"1\" id=\"有粗体\">有<strong>粗</strong>体</h2>")
    equalsTest("段落保留换行", "你好\n世界", "<p data-src-line=\"1\">你好\n世界</p>")
    equalsTest("引用块", "> 引用", "<blockquote data-src-line=\"1\">\n<p data-src-line=\"1\">引用</p>\n</blockquote>")
    containsTest("引用块内加粗", "> **粗**", "<strong>粗</strong>")
    containsTest("无序列表", "- a\n- b", "<li data-src-line=\"1\">a</li>")
    containsTest("无序列表第二项", "- a\n- b", "<li data-src-line=\"2\">b</li>")
    containsTest("嵌套列表", "- a\n  - b", "</ul>\n</li>")
    containsTest("有序列表起始序号", "3. 第三", "<ol data-src-line=\"1\" start=\"3\">")
    containsTest("任务列表-已完成", "- [x] 完成", "checked=\"checked\"")
    containsTest("任务列表-未完成", "- [ ] 未完成", "<input type=\"checkbox\" disabled=\"disabled\"> 未完成")
    containsTest("列表项逐个带行号", "- a\n- b\n- c", "data-src-line=\"3\">c</li>")
    containsTest("表格行带行号", "| a |\n| --- |\n| 1 |", "<tr data-src-line=\"3\">")
    containsTest("分割线", "---", "<hr data-src-line=\"1\"/>")
    containsTest("Setext 标题", "标题\n===", "<h1 data-src-line=\"1\" id=\"标题\">标题</h1>")
    containsTest("围栏代码块语言", "```swift\nlet x = 1\n```", "class=\"language-swift\"")
    containsTest("围栏代码块转义", "```\nlet x = 1 < 2\n```", "let x = 1 &lt; 2")
    containsTest("缩进代码块", "正文\n\n    let x = 1\n    let y = 2", "<pre data-src-line=\"3\"><code>let x = 1\nlet y = 2")
    notContainsTest("缩进代码块内 # 不当标题", "正文\n\n    # 注释", "<h1")
    containsTest("四格缩进的 # 不是标题", "    # 代码里的注释", "<pre")
    containsTest("YAML front matter 不渲染", "---\ntags: [a, b]\ntitle: x\n---\n\n正文", "<p data-src-line=\"6\">正文</p>")
    notContainsTest("front matter 不产生分割线", "---\ntags: [a, b]\n---\n\n正文", "<hr")
    notContainsTest("front matter 不产生标题", "---\ntitle: x\n---\n\n正文", "<h2")
    containsTest("列表后紧跟标题", "- 甲\n## 小节", "<h2 data-src-line=\"2\" id=\"小节\">小节</h2>")
    notContainsTest("列表不吞标题", "- 甲\n## 小节", "甲\n##")
    containsTest("列表后紧跟围栏", "- 甲\n```js\nlet a = 1\n```", "<pre data-src-line=\"2\"")
    containsTest("列表内代码块", "- 甲\n\n  ```js\n  let a = 1\n  ```", "language-js")
    containsTest("列表内第二段", "- 甲\n\n  第二段", "第二段")
    containsTest("首项缩进的列表不丢项", "  - 甲\n- 乙", ">乙</li>")
    containsTest("松散列表", "- 甲\n\n- 乙", ">乙</li>")
    containsTest("列表后接表格", "- 甲\n| a | b |\n| --- | --- |\n| 1 | 2 |", "<th>a</th>")
    containsTest("未闭合 $$ 不吞全文", "$$\n\n后文段落", "后文段落")
    containsTest("未闭合 \\[ 不吞全文", "\\[\n\n后文段落", "后文段落")

    print("")
    print("== 行内元素 ==")
    equalsTest("加粗", "**加粗**", "<p data-src-line=\"1\"><strong>加粗</strong></p>")
    equalsTest("斜体", "*斜体*", "<p data-src-line=\"1\"><em>斜体</em></p>")
    equalsTest("粗斜体", "***全***", "<p data-src-line=\"1\"><strong><em>全</em></strong></p>")
    equalsTest("删除线", "~~删~~", "<p data-src-line=\"1\"><del>删</del></p>")
    equalsTest("行内代码转义", "`a<b`", "<p data-src-line=\"1\"><code>a&lt;b</code></p>")
    containsTest("中文紧邻加粗", "中文**加粗**后", "<strong>加粗</strong>")
    notContainsTest("snake_case 不误伤", "foo_bar_baz", "<em>")
    notContainsTest("数学星号不误伤", "2*3*4", "<em>")
    containsTest("链接", "[OpenAI](https://openai.com)", "<a href=\"https://openai.com\">OpenAI</a>")
    containsTest("图片", "![图](a.png)", "<img src=\"a.png\" alt=\"图\">")
    containsTest("自动链接", "<https://example.com>", "<a href=\"https://example.com\">https://example.com</a>")
    containsTest("硬换行", "a  \nb", "<br")
    containsTest("转义星号", "\\*不是斜体\\*", "*不是斜体*")
    containsTest("双反引号行内代码", "``a `b` c``", "<code>a `b` c</code>")
    notContainsTest("双反引号不产生空代码", "``a `b` c``", "<code></code>")
    containsTest("行内代码首尾空格剥离", "`` `x` ``", "<code>`x`</code>")
    containsTest("链接文字加粗", "[**重点**](https://a.com)", "<a href=\"https://a.com\"><strong>重点</strong></a>")
    containsTest("链接文字行内代码", "[`Z`](https://a.com)", "<code>Z</code></a>")
    containsTest("URL 带配对括号", "[维基](https://zh.wikipedia.org/wiki/Foo_(bar))", "href=\"https://zh.wikipedia.org/wiki/Foo_(bar)\"")
    containsTest("图片 URL 带配对括号", "![x](https://a.com/A_(b).png)", "src=\"https://a.com/A_(b).png\"")
    containsTest("自动链接带 & 参数", "<https://a.com/x?a=1&b=2>", "href=\"https://a.com/x?a=1&amp;b=2\"")
    containsTest("货币区间不误伤", "区间 $5-$10 元", "$5-$10")
    notContainsTest("货币区间不生成数学", "区间 $5-$10 元", "mw-math")
    notContainsTest("转义星号不渲染斜体", "\\*不是斜体\\*", "<em>")

    print("")
    print("== 表格 ==")
    containsTest("表格表头", "| 功能 | 说明 |\n| --- | --- |\n| 表格 | 就像这样 |", "<th>功能</th>")
    containsTest("表格单元格", "| 功能 | 说明 |\n| --- | --- |\n| 表格 | 就像这样 |", "<td>表格</td>")
    containsTest("表格对齐-居中", "| a | b |\n| :---: | ---: |\n| 1 | 2 |", "text-align:center")
    containsTest("表格对齐-右", "| a | b |\n| :---: | ---: |\n| 1 | 2 |", "text-align:right")
    containsTest("表格后接段落", "| a |\n| --- |\n| 1 |\n\n后文", "<p data-src-line=\"5\">后文</p>")
    // 单元格内的行内代码可以含竖线；Windows 路径里的反斜杠不能被当转义吃掉
    containsTest("表格行内代码含竖线", "| a | b |\n| --- | --- |\n| `x\\|y` | z |", "<td><code>x|y</code></td>")
    containsTest("表格单元格保留反斜杠路径", "| p | q |\n| --- | --- |\n| C:\\\\tmp | 1 |", "<td>C:\\tmp</td>")
    containsTest("表格双反引号代码段", "| a |\n| --- |\n| ``x`y`` |", "<code>x`y</code>")

    print("")
    print("== 安全 ==")
    notContainsTest("原始 HTML 不直出", "<script>alert(1)</script>", "<script")
    containsTest("原始 HTML 被转义", "<script>alert(1)</script>", "&lt;script&gt;")
    notContainsTest("javascript: 链接被拦截", "[x](javascript:alert(1))", "href=")
    notContainsTest("file: 链接被拦截", "[x](file:///etc/passwd)", "href=")

    print("")
    print("== 引用式链接（v2） ==")
    containsTest("引用式链接", "[官网][site]\n\n[site]: https://example.com", "<a href=\"https://example.com\">官网</a>")
    containsTest("引用式链接（带标题）", "[官网][s]\n\n[s]: https://a.com \"标题\"", "<a href=\"https://a.com\" title=\"标题\">官网</a>")
    containsTest("引用式链接（空标签）", "[官网][]\n\n[官网]: https://b.com", "<a href=\"https://b.com\">官网</a>")
    containsTest("快捷引用链接", "看 [官网] 这里\n\n[官网]: https://c.com", "<a href=\"https://c.com\">官网</a>")
    containsTest("引用式图片", "![图][img]\n\n[img]: https://d.com/a.png", "<img src=\"https://d.com/a.png\" alt=\"图\">")
    containsTest("未定义引用保持原文", "[缺失][nope]", "[缺失][nope]")
    notContainsTest("引用式链接 javascript: 拦截", "[x][j]\n\n[j]: javascript:alert(1)", "href=")
    containsTest("引用标题转义", "[x][a]\n\n[a]: https://e.com \"<b>\"", "title=\"&lt;b&gt;\"")
    containsTest("链接文字内行内代码", "[`code`](https://x.com)", "<code>code</code>")

    print("")
    print("== 脚注（v2） ==")
    containsTest("脚注引用角标", "正文[^1]\n\n[^1]: 备注内容", "<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup>")
    containsTest("脚注区生成", "正文[^1]\n\n[^1]: 备注内容", "<li id=\"fn-1\" value=\"1\">备注内容")
    containsTest("脚注区类名", "正文[^1]\n\n[^1]: 备注内容", "class=\"footnotes\"")
    containsTest("脚注按引用顺序编号", "A[^b] B[^a]\n\n[^a]: 甲\n\n[^b]: 乙", "id=\"fn-1\" value=\"1\">乙")
    containsTest("脚注续行合并", "文字[^1]\n\n[^1]: 第一行\n    第二行", "第一行 第二行")
    notContainsTest("未引用脚注不生成区", "正文\n\n[^x]: 未用", "footnotes")
    containsTest("未定义脚注保持原文", "[^missing]", "[^missing]")

    print("")
    print("== 数学（v2） ==")
    containsTest("行内数学", "质能方程 $E=mc^2$ 结束", "<span class=\"mw-math\" data-tex=\"E=mc^2\">E=mc^2</span>")
    containsTest("行内数学中文", "设 $x_1$ 为根", "data-tex=\"x_1\"")
    containsTest("行内展示式数学", "前 $$a+b$$ 后", "mw-math-display")
    containsTest("块级数学（多行）", "$$\n\\int_0^1 x^2 dx\n$$", "<div class=\"mw-math-block\" data-src-line=\"1\" data-tex=\"\\int_0^1 x^2 dx\">")
    containsTest("块级数学（单行）", "$$E=mc^2$$", "<div class=\"mw-math-block\" data-src-line=\"1\" data-tex=\"E=mc^2\">")
    notContainsTest("货币符号不误伤", "价格 $5 到 $10", "mw-math")
    containsTest("裸 LaTeX 环境（equation）", "\\begin{equation}\nE = mc^2\n\\end{equation}", "<div class=\"mw-math-block\" data-src-line=\"1\" data-tex=\"E = mc^2\">")
    containsTest("裸 LaTeX 环境（align*）", "\\begin{align*}\nx &= 1\n\\end{align*}", "mw-math-block")
    containsTest("\\[ \\] 显示数学（跨行）", "\\[\n\\int_0^1 x^2 dx\n\\]", "mw-math-block")
    containsTest("\\[ … \\] 显示数学（单行）", "\\[a+b\\]", "data-tex=\"a+b\"")
    notContainsTest("itemize 环境不误吞", "\\begin{itemize}\n条目\n\\end{itemize}", "mw-math-block")
    notContainsTest("未知环境不误吞", "\\begin{foobar}\n文本\n\\end{foobar}", "mw-math-block")

    print("")
    print("== 工作区搜索（v3.0）==")
    do {
        let text = "第一行无匹配\n堤防查账 关键词XYZ 出现\n又一行\n第三处 关键词XYZ 再次出现"
        let hits = DocumentModel.searchHits(in: text, query: "关键词XYZ")
        report(hits.count == 2 && hits[0].line == 2 && hits[1].line == 4,
               "全文搜索命中与行号", "实际: \(hits)")
        report(DocumentModel.searchHits(in: text, query: "不存在的词").isEmpty, "无结果返回空")
        report(DocumentModel.searchHits(in: text, query: "出现").count == 2, "最短查询（2 字）可用")
        report(DocumentModel.searchHits(in: text, query: "查").count == 1, "中文单字查询可用")
        // 行号必须按真实换行数走：enumerateLines 会把 "a\n\nb" 的空行吞掉，
        // 搜索结果显示的行号整体偏移，点进结果跳到别的段落。
        let withBlank = "a\n\nb 关键词XYZ"
        let blankHits = DocumentModel.searchHits(in: withBlank, query: "关键词XYZ")
        report(blankHits.first?.line == 3, "搜索行号含空行也准确", "实际: \(blankHits)")
        let crlf = "a\r\nb 关键词XYZ"
        report(DocumentModel.searchHits(in: crlf, query: "关键词XYZ").first?.line == 2,
               "CRLF 文本行号准确", "实际: \(DocumentModel.searchHits(in: crlf, query: "关键词XYZ"))")
        // 打开 / 搜索 / EPUB 三处必须共用同一套编码回退：GB18030 存的中文旧稿
        // 打开时正常、搜索却搜不到（导出成乱码），是 v4.1 遗留的一类数据问题。
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let gbData = "中文关键词XYZ".data(using: gb) ?? Data()
        report(!gbData.isEmpty && String(data: gbData, encoding: .utf8) == nil,
               "GB18030 测试数据不是合法 UTF-8", "字节: \(gbData.count)")
        report(DocumentModel.decodeText(gbData) == "中文关键词XYZ", "GB18030 文本可解码",
               "实际: \(DocumentModel.decodeText(gbData) ?? "nil")")
        let gbHits = DocumentModel.searchHits(in: DocumentModel.decodeText(gbData) ?? "", query: "关键词")
        report(gbHits.count == 1 && gbHits[0].line == 1, "GB18030 文本能被搜索到", "实际: \(gbHits)")
        report(DocumentModel.decodeText(Data()) == "", "空文件解码为空串")

        // 编码回退不能把二进制文件「成功」解成一屏乱码：以前的候选链里塞着 .utf16 和
        // .isoLatin1，两者几乎永不失败，于是 .docx / .zip 拖进来就变成乱码正文，
        // readString 里那句「不支持的文件编码」永远走不到。
        let bomUtf8 = Data([0xEF, 0xBB, 0xBF]) + Data("# 标题".utf8)
        report(DocumentModel.decodeText(bomUtf8) == "# 标题", "UTF-8 BOM 被剥掉",
               "实际: \(DocumentModel.decodeText(bomUtf8).map { $0.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined() } ?? "nil")")
        let le = Data([0xFF, 0xFE]) + "你好".data(using: .utf16LittleEndian)!
        report(DocumentModel.decodeText(le) == "你好", "UTF-16LE（带 BOM）可解码",
               "实际: \(DocumentModel.decodeText(le) ?? "nil")")
        let be = Data([0xFE, 0xFF]) + "你好".data(using: .utf16BigEndian)!
        report(DocumentModel.decodeText(be) == "你好", "UTF-16BE（带 BOM）可解码",
               "实际: \(DocumentModel.decodeText(be) ?? "nil")")
        // 没有 BOM 的 UTF-16 一律按普通文本处理：以前任何偶数长度的字节都能被 .utf16 收下
        let zipMagic = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00])
        report(DocumentModel.decodeText(zipMagic) == nil, "ZIP 头判为二进制",
               "实际: \(DocumentModel.decodeText(zipMagic) ?? "nil")")
        report(!DocumentModel.looksLikeText(zipMagic), "looksLikeText 拒绝含 NUL 的字节流")
        report(DocumentModel.looksLikeText(Data("普通文本\t制表\n换行".utf8)), "looksLikeText 接受正常文本")
        // 制表 / 换行 / 回车不能算控制字符，否则带缩进的代码块会被判成二进制
        report(DocumentModel.decodeText(Data("\tif x {\r\n}".utf8)) == "\tif x {\r\n}", "制表与 CRLF 不被误判")
        let latin = Data([0x63, 0x61, 0x66, 0xE9])   // "café" 的 Latin-1 字节
        let latinText = DocumentModel.decodeText(latin)
        report(latinText?.isEmpty == false && !(latinText?.contains("\u{FFFD}") ?? true),
               "Latin-1 文本仍能打开", "实际: \(latinText ?? "nil")")
        // 没有 BOM 的 UTF-16：候选链里去掉 .utf16 之后，这类老稿子不能被误判成二进制
        let rawLE = "hello 世界".data(using: .utf16LittleEndian)!
        report(DocumentModel.decodeText(rawLE) == "hello 世界", "无 BOM 的 UTF-16LE 可解码",
               "实际: \(DocumentModel.decodeText(rawLE) ?? "nil")")
        let rawBE = "hello 世界".data(using: .utf16BigEndian)!
        report(DocumentModel.decodeText(rawBE) == "hello 世界", "无 BOM 的 UTF-16BE 可解码",
               "实际: \(DocumentModel.decodeText(rawBE) ?? "nil")")
        report(DocumentModel.guessUTF16WithoutBOM(zipMagic) == nil, "ZIP 头不会被认成 UTF-16")
    }

    print("")
    print("== 整书导出 EPUB（v4.0）==")
    do {
        // CRC32 标准向量
        report(MiniZip.crc32(Data("123456789".utf8)) == 0xCBF43926, "CRC32 标准向量", "实际: \(MiniZip.crc32(Data("123456789".utf8)))")
        // zip 结构：mimetype 首位 STORE + 中央目录回读
        let zipData = MiniZip.archive([
            .init(name: "mimetype", data: Data("application/epub+zip".utf8)),
            .init(name: "OEBPS/t.xhtml", data: Data("<p>你好</p>".utf8)),
        ])
        let prefix = [UInt8](zipData.prefix(4))
        report(prefix == [0x50, 0x4B, 0x03, 0x04], "ZIP 本地头签名 PK\u{03}\u{04}")
        let entries = MiniZip.read(zipData)
        report(entries?.count == 2 && entries?.first?.name == "mimetype", "中央目录回读 + mimetype 首位")
        report(entries?.first?.data == Data("application/epub+zip".utf8), "mimetype 内容无损")

        // 坏包不能让 App 崩：以前所有偏移都直接下标取，截断的包会数组越界 trap。
        // 这里把合法包按长度逐段截短，回读必须全部安全返回 nil 或一个较短的列表。
        var survivedAll = true
        var crashedAt = -1
        for cut in 1..<zipData.count {
            let truncated = zipData.prefix(cut)
            if let got = MiniZip.read(Data(truncated)), got.count > 2 { survivedAll = false; crashedAt = cut }
        }
        report(survivedAll, "截断的 ZIP 安全返回（不越界）", crashedAt >= 0 ? "长度 \(crashedAt) 返回了超额条目" : "")
        // 截短后连一项都不该读出来：CRC/长度校验必须拦住「看起来完整」的前缀
        var overRead = -1
        for cut in 1..<zipData.count {
            if let got = MiniZip.read(Data(zipData.prefix(cut))), !got.isEmpty { overRead = cut; break }
        }
        report(overRead < 0, "截断的 ZIP 不返回任何条目", overRead >= 0 ? "长度 \(overRead) 仍读出了条目" : "")
        // 空条目表：以前写出 EOCD 后 read 会走一遍「从尾部找签名」，长度刚好 22 被判空返回 nil
        report(MiniZip.read(MiniZip.archive([]))?.isEmpty == true, "空 ZIP 回读为空数组")
        // 中央目录条目数被改成 65535、但目录只写了一项
        var lying = zipData
        let eocdPos = lying.count - 22
        lying[eocdPos + 10] = 0xFF
        lying[eocdPos + 11] = 0xFF
        report(MiniZip.read(lying) == nil, "条目数造假的 ZIP 安全返回 nil")
        report(MiniZip.read(Data()) == nil && MiniZip.read(Data("not a zip file at all".utf8)) == nil,
               "非 ZIP 数据返回 nil")

        // 跨章链接改写成相对路径（以前是粗暴删掉 "text/"）
        report(EpubExporter.relativeHref(from: "text/chap-001.xhtml", to: "text/chap-002.xhtml") == "chap-002.xhtml",
               "同目录章节间相对链接")
        report(EpubExporter.relativeHref(from: "text/a/chap.xhtml", to: "text/b/chap.xhtml") == "../b/chap.xhtml",
               "不同子目录章节间相对链接")
        report(EpubExporter.relativeHref(from: "text/chap.xhtml", to: "assets/text/x.xhtml") == "../assets/text/x.xhtml",
               "目标路径里的 text/ 不被吃掉")
        // XHTML 净化：img 自闭合 + data-src-line 去除
        let cleaned = EpubExporter.sanitizeXHTML("<p data-src-line=\"3\">图<img src=\"a.png\" alt=\"x\">后<br>尾</p>")
        report(cleaned.contains("<img src=\"a.png\" alt=\"x\"/>") && !cleaned.contains("<img src=\"a.png\" alt=\"x\">"), "img 自闭合")
        report(cleaned.contains("<br/>") && !cleaned.contains("data-src-line"), "br 自闭合与行号属性去除")
        let twice = EpubExporter.sanitizeXHTML(EpubExporter.sanitizeXHTML("<p>图<img src=\"a.png\">后<br></p>"))
        report(!twice.contains("/>/"), "重复净化不产生 \"/>/>\"")
        report(EpubExporter.sanitizeXHTML("<source-map>") == "<source-map>", "不误伤同前缀的自定义标签")
        // 章节标题提取：首 H1 提走后正文不再重复大标题
        let (t, _) = EpubExporter.splitTitleAndBody("# 卷一\n\n正文开始\n", fallback: "回退名")
        report(t == "卷一", "章节标题取首 H1")
        let (t2, _) = EpubExporter.splitTitleAndBody("---\ntitle: x\n---\n\n# 卷二\n\n正文\n", fallback: "回退名")
        report(t2 == "卷二", "front matter 后取章节标题", "实际: \(t2)")
        let (t3, _) = EpubExporter.splitTitleAndBody("```\n# 不是标题\n```\n\n正文", fallback: "文件名")
        report(t3 == "文件名", "代码块里的 # 不当章节标题", "实际: \(t3)")
        // EPUB 里的任务列表必须是合法 XHTML
        let task = MarkdownRenderer.render("- [x] 甲\n- [ ] 乙")
        report(!task.contains(" disabled>") && !task.contains(" checked>"), "布尔属性带值（XHTML 合法）", "实际: \(task)")
        let cleanedTask = EpubExporter.sanitizeXHTML(task)
        report(cleanedTask.contains("disabled=\"disabled\"/>"), "任务框自闭合且带值", "实际: \(cleanedTask)")
    }
    containsTest("转义美元符保留原样", "成本 \\$100", "$100")
    notContainsTest("转义美元符不生成数学", "成本 \\$100", "mw-math")
    containsTest("数学内容属性转义", "$a<b$", "data-tex=\"a&lt;b\"")

    print("")
    print("== Mermaid（v2） ==")
    containsTest("Mermaid 渲染为图容器", "```mermaid\ngraph TD\nA-->B\n```", "<div class=\"mermaid\" data-src-line=\"1\">")
    containsTest("Mermaid 源码转义", "```mermaid\ngraph TD\nA-->B\n```", "A--&gt;B")
    notContainsTest("Mermaid 不使用代码块样式", "```mermaid\ngraph TD\nA-->B\n```", "<pre")

    print("")
    print("== 行号标注（v2） ==")
    containsTest("标题行号标注", "# 一", "<h1 data-src-line=\"1\" id=\"一\">")
    containsTest("段落行号标注", "第一行\n\n第二段", "<p data-src-line=\"3\">第二段</p>")
    containsTest("代码块行号标注", "```\ncode\n```", "<pre data-src-line=\"1\">")

    print("")
    print("== 大纲提取（v2.1） ==")
    let h1desc = MarkdownRenderer.headings("# 一\n\n## 二").map { "\($0.level):\($0.text):\($0.line)" }
    report(h1desc == ["1:一:1", "2:二:3"], "标题提取（ATX，含行号）", "实际: \(h1desc)")
    let h2desc = MarkdownRenderer.headings("```\n# not\n```\n\n# real").map { "\($0.text)@\($0.line)" }
    report(h2desc == ["real@5"], "围栏内标题不提取", "实际: \(h2desc)")
    let h3desc = MarkdownRenderer.headings("标题\n===").map { "\($0.level):\($0.text):\($0.line)" }
    report(h3desc == ["1:标题:1"], "标题提取（Setext）", "实际: \(h3desc)")
    let h4text = MarkdownRenderer.headings("# **加粗** 与 [链接](https://example.com)").first?.text
    report(h4text == "加粗 与 链接", "标题内联标记剥离", "实际: \(h4text ?? String())")
    report(MarkdownRenderer.headings("普通段落，没有标题").isEmpty, "无标题返回空")

    print("")
    print("== 列表续行分析（v2.2） ==")
    func lc(_ md: String, _ loc: Int, fence: Bool = false) -> String {
        if let a = ListContinuation.analyze(md, cursorLocation: loc, insideFence: fence) {
            if let ins = a.insertText { return "ins:\(ins)" }
            if let r = a.exitPrefixRange { return "exit:\(r.location):\(r.length)" }
        }
        return "nil"
    }
    report(lc("- 项目", 4) == "ins:\n- ", "无序列表续行", "实际: \(lc("- 项目", 4))")
    report(lc("1. 甲", 4) == "ins:\n2. ", "有序列表续行（编号递增）", "实际: \(lc("1. 甲", 4))")
    report(lc("3) 乙", 4) == "ins:\n4) ", "有序列表续行（保留括号风格）", "实际: \(lc("3) 乙", 4))")
    report(lc("- [x] 完成", 8) == "ins:\n- [ ] ", "任务项续行为未勾选", "实际: \(lc("- [x] 完成", 8))")
    report(lc("1. [x] 甲", 8) == "ins:\n2. [ ] ", "有序任务项续行保留编号", "实际: \(lc("1. [x] 甲", 8))")
    report(lc("- ", 2) == "exit:0:2", "空项回车退出列表", "实际: \(lc("- ", 2))")
    report(lc("- [ ] ", 6) == "exit:0:6", "空任务项回车退出列表", "实际: \(lc("- [ ] ", 6))")
    report(lc("- [x] ", 6) == "exit:0:6", "已勾选空项回车退出列表", "实际: \(lc("- [x] ", 6))")
    report(lc("- [x]", 5) == "exit:0:5", "无尾随空格的任务框退出（GFM）", "实际: \(lc("- [x]", 5))")
    report(lc("1. [ ] ", 7) == "exit:0:7", "有序空任务项退出", "实际: \(lc("1. [ ] ", 7))")
    report(lc("普通段落", 4) == "nil", "非列表不干预", "实际: \(lc("普通段落", 4))")
    report(lc("- x", 3, fence: true) == "nil", "围栏内不干预", "实际: \(lc("- x", 3, fence: true))")
    report(lc("- 项目", 0) == "nil", "光标在前缀内不干预", "实际: \(lc("- 项目", 0))")
    report(lc("-   项目", 3) == "nil", "光标在前缀空白区内不干预", "实际: \(lc("-   项目", 3))")
    report(ListContinuation.lineInfo("- a\nb", cursorLocation: 1).isList, "Tab 列表行判定")
    report(ListContinuation.lineInfo("b", cursorLocation: 0).isList == false, "Tab 非列表行判定")

    print("")
    print("== 统计与模板 ==")
    report(MarkdownRenderer.wordCount("你好世界 hello world") == 6, "字数统计（CJK+西文）",
           "期望 6，实际 \(MarkdownRenderer.wordCount("你好世界 hello world"))")
    report(MarkdownRenderer.charCount("你好") == 2, "字符统计", "期望 2，实际 \(MarkdownRenderer.charCount("你好"))")
    equalsTest("空输入", "", "")
    let exported = HTMLTemplate.exportDocument(title: "标题", body: "<p>x</p>")
    report(exported.contains("<p>x</p>"), "导出模板包含正文")
    report(exported.contains("<title>标题</title>"), "导出模板包含标题")
    let escapedTitle = HTMLTemplate.exportDocument(title: "<x>", body: "")
    report(escapedTitle.contains("&lt;x&gt;"), "导出模板标题转义")

    print("")
    print("== 大纲解析（v4.2） ==")
    do {
        let html = MarkdownRenderer.render("# 一\n\n## 二")
        let entries = DocumentModel.outlineEntries(from: html)
        report(entries.count == 2 && entries[1].text == "二" && entries[1].line == 3,
               "大纲层级 / 文字 / 行号", "实际: \(entries.map { "\($0.text)@\($0.line)" })")
        // 属性顺序变化（例如以后给标题加 class）不能让整份大纲消失
        report(DocumentModel.outlineEntries(from: "<h2 class=\"x\" data-src-line=\"7\">标题</h2>").first?.line == 7,
               "大纲解析不依赖属性顺序")
        report(DocumentModel.outlineEntries(from: "<h1>没有行号的标题</h1>").isEmpty,
               "缺行号的标题跳过而不是崩")
    }

    print("")
    print("== v4.2 新增修复 ==")
    // 链接文字的三种写法都要吃行内标记（以前只有行内式会解析，引用式/快捷式会把星号原样显示）
    containsTest("引用式链接文字加粗", "[**重**][r]\n\n[r]: https://example.com", "<a href=\"https://example.com\"><strong>重</strong></a>")
    containsTest("快捷式链接文字加粗", "[**重**]\n\n[**重**]: https://example.com", "<strong>重</strong>")
    containsTest("行内式链接文字转义星号", "[\\*不是斜体\\*](https://example.com)", ">*不是斜体*</a>")
    notContainsTest("行内式链接文字转义星号不变成斜体", "[\\*x\\*](https://example.com)", "<em>")
    // 转义必须早于强调规则：先跑斜体匹配的话，两个星号已经被配成一对，再转义只剩反斜杠
    containsTest("引用式链接文字转义星号", "[\\*x\\*][r]\n\n[r]: https://example.com", ">*x*</a>")
    notContainsTest("引用式链接文字转义星号不变成斜体", "[\\*x\\*][r]\n\n[r]: https://example.com", "<em>")
    containsTest("链接文字转义下划线不变成斜体", "[\\_x\\_](https://example.com)", ">_x_</a>")
    // front matter / 围栏等块级结构不受影响
    containsTest("图片带标题", "![a](p.png \"标题\")", "title=\"标题\"")
    // 大纲：标题内含行内代码不应留下标签残渣
    do {
        let html = MarkdownRenderer.render("## 用 `code` 写")
        let entries = DocumentModel.outlineEntries(from: html)
        report(entries.first?.text == "用 code 写", "大纲剥离行内代码标签",
               "实际: \(entries.first?.text ?? "无")")
    }
    // 统计：标点与 emoji 不应计入字数
    report(MarkdownRenderer.wordCount("你好，世界！") == 4, "标点不计入字数",
           "实际 \(MarkdownRenderer.wordCount("你好，世界！"))")

    // EPUB：正文里漏转义的 & / 裸 < 会让 XHTML 解析失败，整章在阅读器里空白
    let repairSource = "<p>A & B &amp; C &#39;x&#39;</p>"
    let repaired = EpubExporter.repairEntities(repairSource)
    report(repaired == "<p>A &amp; B &amp; C &#39;x&#39;</p>", "EPUB 正文补齐未转义 &",
           "实际: \(repaired)")
    let repairedTwice = EpubExporter.repairEntities(repaired)
    report(repairedTwice == repaired, "EPUB 实体修复幂等（不会变成 &amp;amp;）",
           "实际: \(repairedTwice)")
    let chapter = EpubExporter.chapterXHTML(title: "标题", bodyHTML: "<p>A & B</p><br>")
    report(chapter.contains("A &amp; B") && chapter.contains("<br/>"), "EPUB 章节 XHTML 合法",
           "实际: \(chapter)")

    print("")
    print("== 多行选区缩进（v4.2） ==")
    do {
        // 选中多行按 Tab：整块加缩进，不能像以前那样用一个 \t 把整段替换掉
        let two = ListContinuation.indentBlock("- 甲\n- 乙", outdent: false)
        report(two.text == "  - 甲\n  - 乙", "多行加缩进", "实际: \(two.text.debugDescription)")
        report(two.firstLineDelta == 2 && two.totalDelta == 4, "加缩进的位移量",
               "实际 first=\(two.firstLineDelta) total=\(two.totalDelta)")
        // 反缩进：最多退 2 格；不足 2 格的只退掉现有的那几个空格
        let back = ListContinuation.indentBlock("  甲乙\n 丙\n\t丁", outdent: true)
        report(back.text == "甲乙\n丙\n丁", "多行反缩进", "实际: \(back.text.debugDescription)")
        report(back.firstLineDelta == -2 && back.totalDelta == -4, "反缩进的位移量",
               "实际 first=\(back.firstLineDelta) total=\(back.totalDelta)")
        // 顶格行反缩进不应产生负数位移（否则选区起点会被推到前面一行去）
        let flat = ListContinuation.indentBlock("甲\n乙", outdent: true)
        report(flat.unchanged && flat.text == "甲\n乙", "顶格行反缩进无变化",
               "实际: \(flat.text.debugDescription)")
        // 空行不补空格：否则整段后面会拖出一串看不见的缩进
        let withBlank = ListContinuation.indentBlock("甲\n\n乙", outdent: false)
        report(withBlank.text == "  甲\n\n  乙", "空行不补缩进", "实际: \(withBlank.text.debugDescription)")
        // 块尾带换行时，最后那个空串只是切分产物，不能再补缩进
        let trailing = ListContinuation.indentBlock("甲\n乙\n", outdent: false)
        report(trailing.text == "  甲\n  乙\n", "块尾换行不产生额外缩进行",
               "实际: \(trailing.text.debugDescription)")
        // 制表符按一个字符退掉，不折算成 4 格（否则选区长度会和字符数对不上）
        let tabbed = ListContinuation.indentBlock("\t甲", outdent: true)
        report(tabbed.text == "甲" && tabbed.firstLineDelta == -1, "反缩进吃掉制表符",
               "实际: \(tabbed.text.debugDescription) \(tabbed.firstLineDelta)")
    }

    print("")
    print("== 围栏语言与差异区间（v4.2.1） ==")
    do {
        // 四个及以上反引号的围栏要按实际长度取语言；以前固定 dropFirst(3)，
        // ` ````swift ` 拿到 "`swift"，查表落空，整块悄悄没有高亮
        report(SyntaxHighlighter.fenceLanguage("```swift") == "swift", "三反引号语言")
        report(SyntaxHighlighter.fenceLanguage("````swift") == "swift", "四反引号语言",
               "实际: \(SyntaxHighlighter.fenceLanguage("````swift") ?? "nil")")
        report(SyntaxHighlighter.fenceLanguage("```") == nil, "裸围栏无语言")
        report(SyntaxHighlighter.fenceLanguage("``` js") == "javascript", "语言别名")
        // 注释里写着支持 css，实际没有规则表 → 整块纯文本；yml 也被别名指向了不存在的 yaml
        report(SyntaxHighlighter.rules["css"] != nil, "css 有高亮规则")
        report(SyntaxHighlighter.rules["yaml"] != nil, "yaml / yml 有高亮规则")
        // 差异区间：旧、新长度要分开给，行索引才能正确平移尾部行号
        let span = SyntaxHighlighter.changedSpan(old: "甲乙丙丁", new: "甲乙\n丙丁")
        report(span.location == 2 && span.oldLength == 0 && span.newLength == 1,
               "差异区间（纯插入）", "实际 \(span.location) \(span.oldLength) \(span.newLength)")
        let span2 = SyntaxHighlighter.changedSpan(old: "甲\n乙丙", new: "甲\n丙")
        report(span2.location == 2 && span2.oldLength == 1 && span2.newLength == 0,
               "差异区间（纯删除）", "实际 \(span2.location) \(span2.oldLength) \(span2.newLength)")
    }

    // 工作区归属：兄弟目录不能因为前缀相同被当成「在自己的工作区里」
    report(DocumentModel.pathContains("/a/Book", "/a/Book/x.md"), "工作区包含子文件")
    report(!DocumentModel.pathContains("/a/Book", "/a/Book2/x.md"), "工作区不吞同前缀兄弟目录",
           "把 /a/Book2/x.md 当成了 /a/Book 里的文件")

    print("")
    print("== 行号列宽（v4.3） ==")
    do {
        // 行号列以前是常量 46：行数上万后 5 位数字放不下，x 被钳在 2，前几位画到视图外
        report(GutterMetrics.width(showLineNumbers: false, lineCount: 123_456) == 16, "关闭行号时列宽固定 16")
        report(GutterMetrics.width(showLineNumbers: true, lineCount: 9999) == 46, "四位行号仍用 46")
        let five = GutterMetrics.width(showLineNumbers: true, lineCount: 10000)
        report(five > 46, "五位行号列宽放宽", "实际 \(five)")
        // 5 位数 10.5pt 等宽数字约 35pt，加上右留 10 与左留 2 至少要 47 —— 46 差 1pt，
        // 数字左边被裁掉一点；6 位以上差距更大。这里按「列宽必须容得下数字」断言，不写死数值。
        var count = 1
        for digits in 1...7 {
            let w = Double(GutterMetrics.width(showLineNumbers: true, lineCount: count))
            let need = Double(digits) * 7 + 12
            report(w >= need, "\(digits) 位行号列宽容得下数字",
                   "列宽 \(w)，需要 \(need)")
            count *= 10
        }
    }

    print("")
    print("== 捕获组安全取值（v4.3） ==")
    do {
        // 21:51 那次自检崩在这里：`[OpenAI](https://openai.com)` 没有 title，
        // 而图片/链接正则的 URL 组写成了非捕获组，于是 range(at: 2) 落到 title 组上、
        // 取到 NSNotFound，substring 直接抛 NSInvalidArgumentException，exit=134。
        // 下面这些「不带标题」的写法都得活着渲染出结果。
        containsTest("无标题链接不崩", "[OpenAI](https://openai.com)", "<a href=\"https://openai.com\">")
        // 空文字链接（`[](url)`）目前按普通文字原样输出 —— 不支持，但绝不能崩
        let emptyLinkOut = MarkdownRenderer.render("[](https://a.com)")
        report(!emptyLinkOut.isEmpty && emptyLinkOut.contains("a.com"), "空文字链接不崩",
               "实际输出: \(emptyLinkOut)")
        containsTest("无标题图片不崩", "![图](a.png)", "<img src=\"a.png\"")
        containsTest("空 alt 图片不崩", "![](a.png)", "<img src=\"a.png\" alt=\"\"")
        containsTest("带括号 URL 无标题图片不崩", "![x](https://a.com/A_(b).png)", "src=\"https://a.com/A_(b).png\"")
        containsTest("多段行内混排不崩", "**粗** [链接](https://a.com) ![图](b.png) `代码` ~~删~~",
                     "<img src=\"b.png\"")

        // 直接验安全取值本身：越界组号、未参与匹配的组都必须给空串而不是抛异常。
        if let re = try? NSRegularExpression(pattern: "(a)(b)?", options: []) {
            let text = "a" as NSString
            if let m = re.firstMatch(in: "a", options: [], range: NSRange(location: 0, length: text.length)) {
                report(m.group(1, in: text) == "a", "安全取值：参与匹配的组")
                report(m.group(2, in: text).isEmpty, "安全取值：未参与匹配的组返回空串")
                report(m.groupRange(2) == nil, "安全取值：未参与匹配的组 range 为 nil")
                report(m.group(9, in: text).isEmpty, "安全取值：组号越界返回空串（不抛异常）")
                report(m.groupRange(9) == nil, "安全取值：组号越界 range 为 nil")
                report(m.groupLocation(9, in: text) == nil, "安全取值：组号越界 location 为 nil")
            } else {
                report(false, "安全取值：正则未匹配（测试本身有问题）")
            }
        } else {
            report(false, "安全取值：测试正则编译失败")
        }

        // 大纲解析同样按组取值：标题里带 <> 和引号时不能让整个大纲崩
        do {
            let html = MarkdownRenderer.render("## 含 `a<b` 的标题\n\n正文")
            let entries = DocumentModel.outlineEntries(from: html)
            report(entries.first?.text == "含 a<b 的标题", "大纲含尖括号标题不崩",
                   "实际: \(entries.first?.text ?? "无")")
        }
    }

    print("")
    print("== 图片内联与 EPUB 打包（v4.3） ==")
    do {
        // 预览里的 src="…" 只该处理 <img>；脚本 / SVG 里的同名属性不该被当成本地图片
        let re = try? NSRegularExpression(pattern: "<img\\b[^>]*?\\ssrc=\"([^\"]+)\"", options: [])
        func srcOf(_ html: String) -> String? {
            guard let re, let m = re.firstMatch(in: html, options: [], range: NSRange(location: 0, length: (html as NSString).length)) else { return nil }
            return m.group(1, in: html as NSString)
        }
        report(srcOf("<img src=\"a.png\" alt=\"x\">") == "a.png", "img 属性里取到 src")
        report(srcOf("<p><img class=\"k\" src=\"b.png\">") == "b.png", "img 的 src 不在第一位也能取到")
        report(srcOf("<script>var s = \"src='x'\";</script>") == nil, "非 img 的 src 不匹配")
        report(srcOf("<svg><image src=\"c.png\"/></svg>") == nil, "SVG image 不当作 Markdown 图片")

        // 白名单：不是图片的扩展名不该被读进来 base64
        report(DocumentModel.imageExts.contains("png") && DocumentModel.imageExts.contains("heic"),
               "图片扩展名白名单含常见格式")
        report(!DocumentModel.imageExts.contains("txt") && !DocumentModel.imageExts.contains(""),
               "图片扩展名白名单不含 txt / 空扩展名")

        // EPUB 章节拆分：没标题时不能吞掉 front matter 之后的正文
        let chapter = EpubExporter.splitTitleAndBody("---\ntags: [a]\n---\n\n## 小节\n\n正文段落", fallback: "文件名")
        report(chapter.0 == "小节", "EPUB 用首个小标题作章节名", "实际: \(chapter.0)")
        report(chapter.1.contains("正文段落"), "EPUB 正文不丢段落", "实际: \(chapter.1)")
        // `## 标题` 那一支以前忘了记 start，书里会把大标题重复渲染一遍
        report(!chapter.1.contains("<h2"), "EPUB 章节内不重复大标题", "实际: \(chapter.1)")
        let plainChapter = EpubExporter.splitTitleAndBody("---\ntags: [a]\n---\n\n只有正文", fallback: "文件名")
        report(plainChapter.0 == "文件名", "EPUB 无标题回落文件名", "实际: \(plainChapter.0)")
        report(plainChapter.1.contains("只有正文"), "EPUB 无标题时不截断正文", "实际: \(plainChapter.1)")
    }

    print("")
    print("== 读数单位 / 草稿判重 / 图片后缀（v4.3 第十六轮） ==")
    do {
        // 状态栏：列号按「可见字符」数出来的，选中长度必须用同一个单位
        let withSel = CursorReadout.text(line: 1, column: 3, selectedCharacters: 2)
        report(withSel.contains("选 2 字符"), "读数：选中长度按字符显示", "实际: \(withSel)")
        report(CursorReadout.text(line: 1, column: 1, selectedCharacters: 0) == "行 1, 列 1",
               "读数：无选区时不显示选中段",
               "实际: \(CursorReadout.text(line: 1, column: 1, selectedCharacters: 0))")
        report(CursorReadout.text(line: 0, column: 0, selectedCharacters: 0) == "行 1, 列 1",
               "读数：行列为 0 时钳到 1（状态栏不出现「行 0」）")

        // 图片落盘后缀：白名单内原样保留，未知扩展名退回 png
        report(DocumentModel.imageFileSuffix(for: "JPG") == "jpg", "图片后缀：大写转小写")
        report(DocumentModel.imageFileSuffix(for: "heic") == "heic", "图片后缀：heic 保留原后缀")
        report(DocumentModel.imageFileSuffix(for: "txt") == "png", "图片后缀：非图片退回 png")
        report(DocumentModel.imageFileSuffix(for: "") == "png", "图片后缀：空扩展名退回 png")

        // 拖放走的就是这份白名单（以前 ContentView 自己另存了一份更窄的），
        // 漏一个扩展名就意味着拖进来的图片被当成文档打开
        let required: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic"]
        let missing = required.subtracting(DocumentModel.imageExts)
        report(missing.isEmpty, "拖放白名单覆盖全部常见图片格式", "缺少: \(missing.sorted())")

        // 草稿判重：正常 ⌘S 之后残留的草稿不该再弹「要恢复吗」
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mw-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let docURL = tmp.appendingPathComponent("a.md")
        _ = try? "第一行\n第二行\n".write(to: docURL, atomically: true, encoding: .utf8)
        func draft(_ text: String, path: String?) -> RecoveryDraft {
            RecoveryDraft(name: "a.md", originalPath: path, date: Date(), text: text)
        }
        report(Autosave.isRedundant(draft("第一行\n第二行\n", path: docURL.path)),
               "草稿判重：与磁盘一致视为多余")
        report(!Autosave.isRedundant(draft("第一行\n第二行改过了\n", path: docURL.path)),
               "草稿判重：内容不同必须保留")
        report(Autosave.isRedundant(draft("第一行\r\n第二行\r\n", path: docURL.path)),
               "草稿判重：只有行尾差异也算多余")
        report(!Autosave.isRedundant(draft("随便", path: nil)),
               "草稿判重：未落盘的文档一律保留")
        report(!Autosave.isRedundant(draft("随便", path: tmp.appendingPathComponent("gone.md").path)),
               "草稿判重：原文件已删时保留草稿")
    }

    print("")
    print("== 围栏配对 / 导出模板 / ZIP 上限（v4.3 第十六轮之二） ==")
    do {
        // 围栏配对：以前只看「长得像标记」再数奇偶，四反引号块里的 ```js 会被当成闭合栏，
        // 后面整段正文失去高亮、回车不续列表、Tab 变插空格。
        func marker(_ s: String) -> String {
            guard let m = FencePairing.marker(in: s) else { return "nil" }
            return "\(m.ch)\(m.run)|\(m.info)"
        }
        report(marker("```swift") == "`3|swift", "围栏标记：识别语言", "实际: \(marker("```swift"))")
        report(marker("````") == "`4|", "围栏标记：四反引号无语言", "实际: \(marker("````"))")
        report(marker("~~~ js") == "~3|js", "围栏标记：波浪号", "实际: \(marker("~~~ js"))")
        report(marker("````") != "nil" && marker("``") == "nil", "围栏标记：两条反引号不算围栏")
        report(marker("```a`b") == "nil", "围栏标记：语言里带反引号的半截输入不算")

        // 嵌套：外层四反引号靠内层的三条闭合不了
        let nested = ["````markdown", "```js", "- 示例", "```", "````", "- 正文"]
        let nestedPairs = FencePairing.pairingLines(nested)
        report(nestedPairs == [0, 4], "围栏配对：内层三反引号不闭合外层", "实际: \(nestedPairs)")
        report(FencePairing.isInside(lineIndex: 2, pairingLines: nestedPairs),
               "围栏配对：嵌套块里的列表行算代码")
        report(!FencePairing.isInside(lineIndex: 5, pairingLines: nestedPairs),
               "围栏配对：闭合之后的正文不算代码")

        // 用 ``` 开、~~~ 结尾：字符不同，不能闭合
        let mixed = ["```", "代码", "~~~", "仍是代码", "```"]
        let mixedPairs = FencePairing.pairingLines(mixed)
        report(mixedPairs == [0, 4], "围栏配对：波浪号不能闭合反引号", "实际: \(mixedPairs)")
        report(FencePairing.isInside(lineIndex: 2, pairingLines: mixedPairs),
               "围栏配对：字符不同的标记行仍在块内")

        // 闭合栏长度不能短于开栏
        let longOpen = ["````", "a", "```", "b", "````"]
        report(FencePairing.pairingLines(longOpen) == [0, 4],
               "围栏配对：短于开栏的标记不闭合",
               "实际: \(FencePairing.pairingLines(longOpen))")
        // 闭合栏后面带语言 → 不闭合（CommonMark）
        report(FencePairing.pairingLines(["```", "a", "```js"]) == [0],
               "围栏配对：闭合栏带语言不算闭合",
               "实际: \(FencePairing.pairingLines(["```", "a", "```js"]))")

        // 列表续行入口同一套规则：嵌套块里按回车不能续出列表符
        let fenceDoc = "````markdown\n```js\n- 示例\n"
        report(ListContinuation.insideFence(fenceDoc, cursorLocation: (fenceDoc as NSString).length),
               "围栏判定：嵌套块内算代码（回车不续列表）")
        let outsideDoc = "```\n代码\n```\n- 正文"
        report(!ListContinuation.insideFence(outsideDoc, cursorLocation: (outsideDoc as NSString).length),
               "围栏判定：闭合之后按回车照常续列表")

        // 导出模板：预览的占位提示不能印进导出的 HTML
        let emptyExport = HTMLTemplate.exportDocument(title: "空", body: "")
        report(!emptyExport.contains("class=\"mw-preview\""), "导出模板：不带预览专用类")
        let previewShell = HTMLTemplate.previewShell()
        report(previewShell.contains("mw-preview"), "预览壳：带 mw-preview 类（占位提示只在预览里）")
        report(HTMLTemplate.css.contains("body.mw-preview #content:empty"),
               "样式：空态提示限定在预览壳")

        // 导出完成信号：__mwExportDone 必须与结果内容分开
        report(HTMLTemplate.runtimeJS.contains("__mwExportDone"),
               "导出运行时：单独的完成标记（空正文不再被当成未完成）")

        // ZIP：体积 / 条目数上限不能写坏包，也不能整数转换 trap
        let many = (0..<5).map { MiniZip.Entry(name: "f\($0).txt", data: Data("x".utf8)) }
        if let entries = MiniZip.read(MiniZip.archive(many)) {
            report(entries.count == 5 && entries.first?.name == "f0.txt", "ZIP：多条目往返")
        } else {
            report(false, "ZIP：多条目往返（回读失败）")
        }
        let withAmp = [MiniZip.Entry(name: "Tom & Jerry.png", data: Data("y".utf8))]
        if let entries = MiniZip.read(MiniZip.archive(withAmp)) {
            report(entries.first?.name == "Tom & Jerry.png", "ZIP：文件名含 & 原样往返",
                   "实际: \(entries.first?.name ?? "无")")
        } else {
            report(false, "ZIP：文件名含 & 往返（回读失败）")
        }
        // content.opf 里的图片 href 必须转义，否则 `Tom & Jerry.png` 让整本书判为损坏
        do {
            let book = EpubExporter.Book(
                chapters: [EpubExporter.Chapter(fileRef: "text/chap-001.xhtml", title: "一", xhtml: "<html/>")],
                assets: [EpubExporter.Asset(href: "images/Tom & Jerry.png", data: Data("z".utf8), mime: "image/png")])
            let data = EpubExporter.buildEpub(book: book, bookTitle: "书")
            let opf = (MiniZip.read(data) ?? []).first { $0.name == "OEBPS/content.opf" }
            let opfStr = opf.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
            report(opfStr.contains("images/Tom &amp; Jerry.png"),
                   "EPUB：图片 href 在 content.opf 里已转义",
                   "实际: \(opfStr.contains("Tom & Jerry") ? "未转义" : "找不到 href")")
        }
    }

    print("")
    print("== 字号缩放 / 空白新建 / 打印样式（v4.3 第十七轮） ==")
    do {
        // ⌘0 以前读的就是刚才 ⌘= 写进去的值，按了等于没按
        report(DocumentModel.FontScale.clamp(4) == 10, "字号：下限钳到 10",
               "实际: \(DocumentModel.FontScale.clamp(4))")
        report(DocumentModel.FontScale.clamp(99) == 28, "字号：上限钳到 28",
               "实际: \(DocumentModel.FontScale.clamp(99))")
        report(DocumentModel.FontScale.clamp(16) == 16, "字号：区间内原样保留")
        report(DocumentModel.FontScale.zoom(for: 14) == 1.0, "缩放：标准字号对应 1.0",
               "实际: \(DocumentModel.FontScale.zoom(for: 14))")
        report(DocumentModel.FontScale.zoom(for: 28) == 2.0, "缩放：上限 2.0",
               "实际: \(DocumentModel.FontScale.zoom(for: 28))")
        report(DocumentModel.FontScale.zoom(for: 2) == 0.7, "缩放：下限 0.7（不会缩成一条线）",
               "实际: \(DocumentModel.FontScale.zoom(for: 2))")

        // 新建窗口不再整篇搬欢迎页
        report(DocumentModel.initialTextWhen(welcomeAlreadyShown: true).isEmpty,
               "新建文档：欢迎页只出现一次，之后是空白")
        report(!DocumentModel.initialTextWhen(welcomeAlreadyShown: false).isEmpty,
               "新建文档：首次启动仍有欢迎页")
        report(DocumentModel.initialTextWhen(welcomeAlreadyShown: false).contains("# 欢迎使用"),
               "新建文档：欢迎页内容没被改坏")
        report(DocumentModel.initialTextWhen(welcomeAlreadyShown: false, hasPriorUse: true).isEmpty,
               "新建文档：老用户升级后不再弹欢迎页")
        // 落标记这一步不能被跳过：否则每次启动都是「第一次」
        do {
            var marked: Bool?
            _ = DocumentModel.initialTextFor(shown: false, hadPriorUse: false, mark: { marked = $0 })
            report(marked == true, "新建文档：给过欢迎页之后立刻落标记",
                   "实际: \(String(describing: marked))")
        }
        // 欢迎页里写的快捷键必须是真的（改了菜单就跟着改文案，别让示例文档教错）
        let welcome = DocumentModel.initialTextWhen(welcomeAlreadyShown: false)
        report(welcome.contains("⇧⌘P 快速打开"), "欢迎页：快速打开标为 ⇧⌘P（⌘P 已让给打印）")
        report(welcome.contains("⌘P 打印"), "欢迎页：列出打印快捷键")

        // 打印样式：屏幕上那套（缩放 / 复制按钮 / 横向滚动）不能带到纸上
        let printCSS = HTMLTemplate.css
        // 取 @media print 之后的那一段：缺了这一段就给空串，
        // 下面每条断言都照常计数并各自失败，不会因为少一段就少几条断言
        let printBlock: String
        if let r = printCSS.range(of: "@media print") {
            printBlock = String(printCSS[r.lowerBound...])
        } else {
            printBlock = ""
        }
        report(!printBlock.isEmpty, "打印样式：有 @media print 段")
        report(printBlock.contains(".mw-copy"), "打印样式：隐藏代码块复制按钮")
        report(printBlock.contains("page-break-inside: avoid"), "打印样式：块不被页边界切断")
        report(printBlock.contains("font-size: 15px"), "打印样式：纸上按 1.0 排（不吃预览缩放）")
        report(printBlock.contains("overflow: visible"), "打印样式：代码块 / 表格改为折行而非横向滚动")
        // 表格在屏幕上是 display:block + overflow-x（为了横向滚动）；
        // 纸上必须改回 table，否则宽表会按内容列宽挤成碎块
        report(printBlock.contains("table { display: table; }"), "打印样式：表格恢复 table 布局")
        report(printBlock.contains("white-space: pre-wrap"), "打印样式：代码块长行折行不裁切")
    }

    print("")
    print("== 大纲高亮 / 查找回落 / 草稿恢复（v4.3 第十八轮） ==")
    do {
        // 大纲条目身份：以前是 `let id = UUID()`，每次后台重算都换一批新 UUID，
        // 侧栏里「当前小节」的高亮永远对不上 —— 这个功能从来没亮过。
        let html = MarkdownRenderer.render("# 一\n\n正文\n\n## 二\n\n正文\n\n### 三")
        let first = DocumentModel.outlineEntries(from: html)
        let second = DocumentModel.outlineEntries(from: html)
        report(first.map { $0.id } == second.map { $0.id },
               "大纲身份：同内容两次提取得到同一批 id",
               "实际: \(first.map { $0.id }) vs \(second.map { $0.id })")
        report(Set(first.map { $0.id }).count == first.count,
               "大纲身份：同一份大纲里 id 互不相同",
               "实际: \(first.map { $0.id })")
        report(first.first?.id == "1#1#一", "大纲身份：id 是 行号#级别#文字",
               "实际: \(first.first?.id ?? "无")")

        // 高亮选取：滚动到第一个标题之前不高亮，落在某个标题之后取最近的上一层
        report(DocumentModel.outlineID(atLine: 0, in: first) == nil,
               "大纲高亮：第一个标题之前不高亮")
        report(DocumentModel.outlineID(atLine: 1, in: first) == "1#1#一",
               "大纲高亮：正好落在标题行",
               "实际: \(DocumentModel.outlineID(atLine: 1, in: first) ?? "nil")")
        report(DocumentModel.outlineID(atLine: 4, in: first) == "1#1#一",
               "大纲高亮：标题后的正文段仍归属该标题",
               "实际: \(DocumentModel.outlineID(atLine: 4, in: first) ?? "nil")")
        report(DocumentModel.outlineID(atLine: 5, in: first) == "5#2#二",
               "大纲高亮：进入下一节后切换",
               "实际: \(DocumentModel.outlineID(atLine: 5, in: first) ?? "nil")")
        report(DocumentModel.outlineID(atLine: 9, in: []) == nil,
               "大纲高亮：空大纲返回 nil 而不是崩")
        // 在标题上方插入两行之后，同一行号对应的标题会变：高亮要跟着「行号」重新认定，
        // 而不是死抱旧条目（旧实现每次重算都换 UUID，这里必然失败）
        let shifted = DocumentModel.outlineEntries(from: MarkdownRenderer.render("\n\n# 一\n\n正文\n\n## 二\n\n正文\n\n### 三"))
        report(DocumentModel.outlineID(atLine: 5, in: shifted) == "3#1#一",
               "大纲高亮：前方插入行后按行号重新认定",
               "实际: \(DocumentModel.outlineID(atLine: 5, in: shifted) ?? "nil")")

        // 查找动作的落点：关键窗口是面板时不能把动作丢给面板，要回落到文档窗口
        // 候选顺序是「关键 → 主 → 登记顺序」，isDocument 与之一一对应
        report(WindowManager.pickDocumentIndex(isDocument: [true, true], preferred: nil) == 0,
               "查找落点：没有偏好时用关键文档窗口")
        report(WindowManager.pickDocumentIndex(isDocument: [false, true, true], preferred: nil) == 1,
               "查找落点：关键窗口是面板时跳过它（以前直接 return，⌘F 毫无反应）")
        report(WindowManager.pickDocumentIndex(isDocument: [false, true, true], preferred: 2) == 2,
               "查找落点：优先用 activeModel 对应的窗口")
        report(WindowManager.pickDocumentIndex(isDocument: [false, true], preferred: 0) == 1,
               "查找落点：偏好项不是文档窗口时退到下一个文档窗口")
        report(WindowManager.pickDocumentIndex(isDocument: [false, false], preferred: nil) == nil,
               "查找落点：一个文档窗口都没有时返回 nil（调用方响铃而不是静默）")
        report(WindowManager.pickDocumentIndex(isDocument: [], preferred: 0) == nil,
               "查找落点：空候选表不越界")
        report(WindowManager.pickDocumentIndex(isDocument: [true, true, true], preferred: 9) == 0,
               "查找落点：偏好下标越界时回落第一个文档窗口")

        // 改了标题文字 → 身份随之变化：旧的高亮 id 不该再命中任何条目
        // （否则侧栏会把「一」这个小节继续标成当前，而它已经被改名为「壹」）
        let renamed = DocumentModel.outlineEntries(from: MarkdownRenderer.render("# 壹\n\n正文\n\n## 二"))
        report(DocumentModel.outlineID(atLine: 1, in: renamed) != DocumentModel.outlineID(atLine: 1, in: first),
               "大纲身份：标题文字变化后旧 id 不再命中",
               "实际: \(DocumentModel.outlineID(atLine: 1, in: renamed) ?? "nil") vs \(DocumentModel.outlineID(atLine: 1, in: first) ?? "nil")")
        // 同名标题出现在不同行：id 必须带行号才分得开，否则两处会同时高亮
        // 变量名不用 `dup`：那是 Darwin 的 C 函数名，同名局部常量虽然合法，
        // 但会在这个作用域里把它遮蔽掉，日后在同段里调用 `dup(2)` 会莫名其妙编译不过。
        let sameName = DocumentModel.outlineEntries(from: MarkdownRenderer.render("# 一\n\n正文\n\n# 一"))
        report(sameName.count == 2 && sameName[0].id != sameName[1].id,
               "大纲身份：同名标题按行号区分",
               "实际: \(sameName.map { $0.id })")
        // 大纲里行号可能不连续（代码块 / front matter 被跳过），高亮仍要落在最近的上一节
        let sparse = [OutlineEntry(level: 1, text: "甲", line: 10)]
        report(DocumentModel.outlineID(atLine: 3, in: sparse) == nil,
               "大纲高亮：第一个标题之前（行号不连续时）仍为 nil")
        report(DocumentModel.outlineID(atLine: 10, in: sparse) == "10#1#甲",
               "大纲高亮：行号不连续时正好命中")

        // 恢复草稿的去重判据：草稿与磁盘同内容就不该再问「要恢复吗」
        let draftSame = RecoveryDraft(name: "a.md", originalPath: nil, date: Date(), text: "同一份")
        report(Autosave.isRedundant(draftSame) == false,
               "草稿判重：没有原路径的草稿保留（无从判断）")
    }

    print("")
    print("== 外部修改 / 原编码保存 / 设置与导出（v4.3 第十九轮） ==")
    do {
        // —— 磁盘戳：外部程序改过文件，编辑器必须能看出来 ——
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let a = DiskStamp(modificationDate: t0, size: 100)
        report(ExternalChange.judge(recorded: a, current: a) == .unchanged,
               "外部修改：时间和大小都没变 → 未改动")
        report(ExternalChange.judge(recorded: a,
                                    current: DiskStamp(modificationDate: t0, size: 101)) == .changed,
               "外部修改：只有大小变了也要发现（改错字常是等长的，这条兜时间戳被保留的情况）")
        report(ExternalChange.judge(recorded: a,
                                    current: DiskStamp(modificationDate: t0.addingTimeInterval(5), size: 100)) == .changed,
               "外部修改：只有时间变了也要发现（rsync -t 保留时间但换大小的反向情形）")
        report(ExternalChange.judge(recorded: a, current: nil) == .missing,
               "外部修改：文件被删 / 移走 → missing")
        report(ExternalChange.judge(recorded: nil, current: a) == .unknown,
               "外部修改：没有基线（新建文档）时不乱报")

        // 存盘前的拦截：只有「被改过」才该打断 ⌘S。
        // 拦错了会让人连正常保存都做不了，漏拦了就是一次静默覆盖 —— 三个分支都得钉住。
        report(ExternalChange.overwriteRisk(recorded: a, current: a) == false,
               "存盘拦截：磁盘没变时不打扰，直接写")
        report(ExternalChange.overwriteRisk(recorded: a,
                                            current: DiskStamp(modificationDate: t0.addingTimeInterval(30), size: 100)) == true,
               "存盘拦截：磁盘上被改过 → 必须先问（以前 ⌘S 直接整篇覆写）")
        report(ExternalChange.overwriteRisk(recorded: a, current: nil) == false,
               "存盘拦截：文件被删了照样能存回去（⌘S 重建），不拦")
        report(ExternalChange.overwriteRisk(recorded: nil, current: a) == false,
               "存盘拦截：新建文档没有可覆盖的版本，不拦")

        // 真实文件走一遍 stat：mtime + size 都要读得到
        let stampRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mw-selftest-stamp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stampRoot) }
        let probeDir = stampRoot.appendingPathComponent("stamp", isDirectory: true)
        try? FileManager.default.createDirectory(at: probeDir, withIntermediateDirectories: true)
        let probe = probeDir.appendingPathComponent("probe.md")
        try? "第一版\n".write(to: probe, atomically: true, encoding: .utf8)
        let stamp1 = DiskStamp.read(probe)
        report(stamp1 != nil, "磁盘戳：普通文件能读到时间与大小")
        try? "第一版改长一点\n".write(to: probe, atomically: true, encoding: .utf8)
        let stamp2 = DiskStamp.read(probe)
        report(stamp1 != nil && stamp2 != nil && stamp1 != stamp2,
               "磁盘戳：重写之后戳变化",
               "实际: \(String(describing: stamp1)) vs \(String(describing: stamp2))")
        report(DiskStamp.read(probeDir.appendingPathComponent("不存在.md")) == nil,
               "磁盘戳：文件不存在时返回 nil 而不是抛错")

        // —— 原编码保存：读进来 GB18030，写回去还得是 GB18030 ——
        // 用和上文同一个字符串：它已经被验证过「GB18030 能编码、UTF-8 解不开」，
        // 换一个说法就得重新证明这两点，否则这条用例可能在别的机器上偶然误判。
        let gbEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let gbSource = "中文关键词XYZ"
        let gbSourceData = gbSource.data(using: gbEnc) ?? Data()
        if !gbSourceData.isEmpty, String(data: gbSourceData, encoding: .utf8) == nil {
            let decoded = DocumentModel.decodeTextDetectingEncoding(gbSourceData)
            report(decoded.text == gbSource, "原编码：GB18030 字节可解码")
            report(decoded.encoding.encoding == gbEnc,
                   "原编码：解码时认出 GB18030（保存要据此写回，不是一律 UTF-8）",
                   "实际: \(decoded.encoding.encoding.rawValue)")
            // 关键回归：以前 ⌘S 无条件写 UTF-8，GB18030 老稿被悄悄转码
            let roundTrip = decoded.encoding.data(for: gbSource)
            report(roundTrip == gbSourceData,
                   "原编码：按判定出的编码写回，字节与原文完全一致（以前一律转成 UTF-8）",
                   "实际长度 \(roundTrip.count) vs 原始 \(gbSourceData.count)")
            report(!roundTrip.starts(with: FileEncoding.utf8BOM),
                   "原编码：没有 BOM 的文件不会被凭空加上 BOM")
        } else {
            report(false, "原编码：测试环境无法生成「非 UTF-8 的 GB18030 字节」")
            report(false, "原编码：解码时认出 GB18030（保存要据此写回，不是一律 UTF-8）")
            report(false, "原编码：按判定出的编码写回，字节与原文完全一致（以前一律转成 UTF-8）")
            report(false, "原编码：没有 BOM 的文件不会被凭空加上 BOM")
        }

        // UTF-8 BOM：原来带，存回去还得带（Windows 记事本 / 某些构建脚本认这个）
        let bomSource = "# 标题\n\n正文\n"
        let bomData = FileEncoding(.utf8, bom: FileEncoding.utf8BOM).data(for: bomSource)
        let bomDecoded = DocumentModel.decodeTextDetectingEncoding(bomData)
        report(bomDecoded.text == bomSource, "原编码：UTF-8 BOM 文件解码时 BOM 被剥掉")
        report(bomDecoded.encoding.data(for: bomSource) == bomData,
               "原编码：UTF-8 BOM 文件写回时 BOM 一并写回",
               "实际: \(Array(bomDecoded.encoding.data(for: bomSource).prefix(3)))")

        // UTF-16LE（带 BOM）同样要能原样写回
        let leSource = "你好，世界"
        let leData = FileEncoding(.utf16LittleEndian, bom: [0xFF, 0xFE]).data(for: leSource)
        let leDecoded = DocumentModel.decodeTextDetectingEncoding(leData)
        report(leDecoded.text == leSource, "原编码：UTF-16LE（带 BOM）可解码")
        report(leDecoded.encoding.data(for: leSource) == leData,
               "原编码：UTF-16LE 写回时 BOM 与字节序都保持")

        // 无 BOM 的 UTF-16LE：靠 NUL 位置认字节序，写回时也不补 BOM
        var rawLE = Data()
        for ch in "hello 世界".utf16 {
            rawLE.append(UInt8(ch & 0xFF))
            rawLE.append(UInt8(ch >> 8))
        }
        let rawDecoded = DocumentModel.decodeTextDetectingEncoding(rawLE)
        report(rawDecoded.text == "hello 世界", "原编码：无 BOM 的 UTF-16LE 可解码")
        report(rawDecoded.encoding.encoding == .utf16LittleEndian,
               "原编码：无 BOM 的 UTF-16 字节序判定为小端",
               "实际: \(rawDecoded.encoding.encoding.rawValue)")
        report(rawDecoded.encoding.data(for: "hello 世界") == rawLE,
               "原编码：无 BOM 的 UTF-16 写回时不补 BOM")

        // 原编码装不下新字符时退回 UTF-8，而不是把字吞成问号
        let latin = FileEncoding(.isoLatin1)
        report(latin.canRepresent("café") == true, "原编码：Latin-1 能表示 é")
        report(latin.canRepresent("中文") == false, "原编码：Latin-1 不能表示中文（据此退回 UTF-8）")
        let latinFallback = latin.data(for: "中文")
        report(latinFallback == Data("中文".utf8),
               "原编码：装不下时退回 UTF-8 字节，绝不吞字",
               "实际: \(String(data: latinFallback, encoding: .utf8) ?? "nil")")
        report(FileEncoding(.utf8).canRepresent("中文🙂") == true, "原编码：UTF-8 能表示 emoji")

        // —— 设置面板：字号上限与模型夹取必须是同一组数 ——
        report(DocumentModel.FontScale.clamp(1000) == DocumentModel.FontScale.maxSize,
               "字号：越界值被夹到上限（设置面板滑杆与 ⌘= 同一范围）")
        report(DocumentModel.FontScale.clamp(1) == DocumentModel.FontScale.minSize,
               "字号：越界值被夹到下限")

        // UTF-16BE（带 BOM）也要能原样写回，字节序别被写反
        let beSource = "abc 世界"
        let beData = FileEncoding(.utf16BigEndian, bom: [0xFE, 0xFF]).data(for: beSource)
        let beDecoded = DocumentModel.decodeTextDetectingEncoding(beData)
        report(beDecoded.text == beSource, "原编码：UTF-16BE（带 BOM）可解码")
        report(beDecoded.encoding.data(for: beSource) == beData,
               "原编码：UTF-16BE 写回时字节序保持大端")

        // 解码 → 写回 → 再解码：同一个文件反复存盘不该越来越走样
        let cycleSource = "第一行\n\n第二行\n"
        let firstPass = DocumentModel.decodeTextDetectingEncoding(Data(cycleSource.utf8))
        let written = firstPass.encoding.data(for: firstPass.text ?? "")
        let secondPass = DocumentModel.decodeTextDetectingEncoding(written)
        report(secondPass.text == cycleSource && secondPass.encoding.data(for: cycleSource) == written,
               "原编码：反复存盘幂等（不会一次加 BOM、一次去 BOM）")
    }

    print("")
    print("== 侧栏 / 工作区 / 快速打开（v4.3 第二十轮） ==")
    do {
        // —— 路径同一性：符号链接 / `..` 不该被当成「另一个文件」 ——
        // 比错方向的两个后果都很具体：点侧栏里「自己」会先弹一次「要保存更改吗」，
        // 而当前这篇在列表里永远不高亮。
        let idRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mw-selftest-id-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: idRoot) }
        try? FileManager.default.createDirectory(at: idRoot.appendingPathComponent("sub", isDirectory: true),
                                                 withIntermediateDirectories: true)
        let realFile = idRoot.appendingPathComponent("sub/real.md")
        try? "# 真实\n".write(to: realFile, atomically: true, encoding: .utf8)
        let linkFile = idRoot.appendingPathComponent("link.md")
        try? FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: realFile)
        let otherFile = idRoot.appendingPathComponent("other.md")
        try? "# 另一篇\n".write(to: otherFile, atomically: true, encoding: .utf8)

        report(DocumentModel.sameFile(realFile, linkFile), "路径同一性：符号链接与目标是同一份稿子")
        report(FileManager.default.fileExists(atPath: linkFile.path), "路径同一性：测试用的符号链接真的建出来了")
        let dotdotPath = URL(fileURLWithPath: idRoot.path + "/sub/../sub/real.md")
        report(DocumentModel.sameFile(realFile, dotdotPath), "路径同一性：带 `..` 的路径也认作同一个文件")
        report(DocumentModel.sameFile(realFile, otherFile) == false, "路径同一性：不同文件不相等")
        report(DocumentModel.sameFile(realFile, nil) == false && DocumentModel.sameFile(nil, nil) == false,
               "路径同一性：nil（空白文档）不与任何路径相等")

        // 工作区是软链、文档从真实路径打开（iCloud / 网盘挂载点 / 自建链接目录的日常）：
        // 按字面量比会判成「在外面」，侧栏整个工作区当场塌成单个文件目录。
        let linkDir = idRoot.appendingPathComponent("ws-link")
        try? FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: idRoot.appendingPathComponent("sub"))
        report(DocumentModel.pathContains(linkDir, realFile),
               "工作区归属：软链工作区能认出真实路径下的文件（以前判成「在外面」）")
        report(DocumentModel.pathContains(idRoot.appendingPathComponent("sub"), linkFile),
               "工作区归属：真实工作区能认出软链路径传来的文件（反方向同样不误判）")
        report(DocumentModel.pathContains(linkDir, otherFile) == false,
               "工作区归属：软链解析之后仍不吞工作区外的文件")
        report(DocumentModel.pathContains("/a/Book", "/a/Book2/x.md") == false,
               "工作区归属：URL 版同样不吞同前缀兄弟目录")

        // —— 搜索结果是「上一个关键词」留下的吗 ——
        report(FileSidebarView.resultsAreStale(typed: "第一章", resultFor: "第一章") == false,
               "搜索结果时效：关键词没变时不显示「正在搜索」")
        report(FileSidebarView.resultsAreStale(typed: "第二章", resultFor: "第一章"),
               "搜索结果时效：刚改过关键词 → 旧结果判为过期（以前直接当新结果展示）")
        report(FileSidebarView.resultsAreStale(typed: "  第一章 ", resultFor: "第一章") == false,
               "搜索结果时效：首尾空格不算改动")
        report(FileSidebarView.resultsAreStale(typed: "第一章", resultFor: ""),
               "搜索结果时效：第一次开搜时也显示「正在搜索」（以前先闪一下「无结果」）")
        report(FileSidebarView.resultsAreStale(typed: "", resultFor: "") == false,
               "搜索结果时效：搜索框为空时不亮「正在搜索」")

        // —— 符号链接成环：必须终止 ——
        // 环检测写错的代价不是一条断言失败，而是整个自检挂在这里，
        // 所以放到后台线程跑并设上限：卡住也变成一条可读的失败。
        let cycleRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mw-selftest-cycle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cycleRoot) }
        try? FileManager.default.createDirectory(at: cycleRoot.appendingPathComponent("chapters", isDirectory: true),
                                                 withIntermediateDirectories: true)
        try? "第一段\n关键词XYZ 在这里\n".write(to: cycleRoot.appendingPathComponent("chapters/一.md"),
                                              atomically: true, encoding: .utf8)
        // 指回工作区根目录的符号链接：备份目录 / 网盘挂载点里极常见
        try? FileManager.default.createSymbolicLink(at: cycleRoot.appendingPathComponent("loop"),
                                                    withDestinationURL: cycleRoot)
        let cycleTree = runBounded(20) {
            let scan = DocumentModel.scanTree(root: cycleRoot)
            return scan.nodes.count == 1 && scan.nodes.first?.isDir == true && scan.truncated == false
        }
        report(cycleTree != nil, "符号链接成环：目录树扫描能终止（以前递归直接顶到栈耗尽）")
        report(cycleTree == true,
               "符号链接成环：环被跳过，正常子目录仍完整出现在树里",
               cycleTree == nil ? "扫描在 20 秒内没有返回" : "树结构不对")

        // 树被 2000 项上限截断时要说出来：静默少一截 =「我的文件不见了」
        let wideRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mw-selftest-wide-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: wideRoot) }
        try? FileManager.default.createDirectory(at: wideRoot, withIntermediateDirectories: true)
        for i in 0..<8 {
            try? "第 \(i) 篇\n".write(to: wideRoot.appendingPathComponent("n\(i).md"),
                                    atomically: true, encoding: .utf8)
        }
        let narrow = DocumentModel.scanTree(root: wideRoot, maxNodes: 3)
        report(narrow.nodes.count == 3 && narrow.truncated,
               "目录树：撞上节点上限时置 truncated（以前静默只显示一部分）",
               "实际: nodes=\(narrow.nodes.count) truncated=\(narrow.truncated)")
        let full = DocumentModel.scanTree(root: wideRoot, maxNodes: 100)
        report(full.nodes.count == 8 && full.truncated == false,
               "目录树：没到上限时不误报截断",
               "实际: nodes=\(full.nodes.count) truncated=\(full.truncated)")
        // 目录里混着图片之类不进树的文件时，不该因为「扫到了第 4 项」就报截断
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: wideRoot.appendingPathComponent("封面.png"))
        try? "备注\n".write(to: wideRoot.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        let mixed = DocumentModel.scanTree(root: wideRoot, maxNodes: 9)
        report(mixed.nodes.count == 9 && mixed.truncated == false,
               "目录树：图片等非正文文件不占节点预算、也不误报截断",
               "实际: nodes=\(mixed.nodes.count) truncated=\(mixed.truncated)")

        let cycleVault = runBounded(20) {
            let r = DocumentModel.searchVault(root: cycleRoot, query: "关键词XYZ")
            return r.hits.count == 1 && r.truncated == false
        }
        report(cycleVault != nil, "符号链接成环：全文检索能终止（以前队列自我复制，永远显示「正在搜索…」）")
        report(cycleVault == true, "符号链接成环：检索结果正确且不误报截断",
               cycleVault == nil ? "检索在 20 秒内没有返回" : "命中数或截断标记不对")

        // —— 大文件与上限 ——
        let vaultRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mw-selftest-vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: vaultRoot) }
        try? FileManager.default.createDirectory(at: vaultRoot, withIntermediateDirectories: true)
        try? "关键词XYZ 第一行\n中间\n关键词XYZ 第三行\n".write(to: vaultRoot.appendingPathComponent("a.md"),
                                                        atomically: true, encoding: .utf8)
        // 2 MB 以上的稿子：检索要整份跳过，并且把跳过的数量报出来
        let bigBody = String(repeating: "x", count: 2_000_100)
        try? bigBody.write(to: vaultRoot.appendingPathComponent("big.md"), atomically: true, encoding: .utf8)
        let vault = DocumentModel.searchVault(root: vaultRoot, query: "关键词XYZ")
        report(vault.hits.count == 2 && vault.hits.allSatisfy { $0.file == "a.md" },
               "全文检索：命中来自小文件，大文件不参与",
               "实际: \(vault.hits.map { "\($0.file):L\($0.line)" })")
        report(vault.skippedLargeFiles == 1,
               "全文检索：超过 2 MB 的文件被跳过并计数（侧栏据此说明「未参与检索」）",
               "实际: \(vault.skippedLargeFiles)")
        report(vault.truncated == false, "全文检索：没到上限时不误报截断")
        let capped = DocumentModel.searchVault(root: vaultRoot, query: "关键词XYZ", maxHits: 1)
        report(capped.hits.count == 1 && capped.truncated,
               "全文检索：命中被上限截住时置 truncated（以前静默只显示一部分）",
               "实际: hits=\(capped.hits.count) truncated=\(capped.truncated)")
        report(DocumentModel.searchVault(root: vaultRoot, query: "根本不存在的词").truncated == false,
               "全文检索：零命中不会因此被当成「已达上限」")

        // —— 结果里的目录信息 ——
        // 只显示文件名时，chapters/一.md 和 notes/一.md 在列表里是两行一模一样的内容，
        // 点哪个全凭运气。
        try? FileManager.default.createDirectory(at: vaultRoot.appendingPathComponent("chapters", isDirectory: true),
                                                 withIntermediateDirectories: true)
        try? "关键词XYZ 在子目录里\n".write(to: vaultRoot.appendingPathComponent("chapters/一.md"),
                                          atomically: true, encoding: .utf8)
        let nested = DocumentModel.searchVault(root: vaultRoot, query: "关键词XYZ")
        report(nested.hits.contains { $0.relPath == "a.md" }, "结果路径：根目录下的文件只显示文件名")
        report(nested.hits.contains { $0.relPath == "chapters/一.md" },
               "结果路径：子目录里的命中带目录（同名的两章能区分开）",
               "实际: \(nested.hits.map { $0.relPath })")
        report(DocumentModel.relativePath(of: vaultRoot.appendingPathComponent("chapters/一.md"), under: vaultRoot)
               == "chapters/一.md", "结果路径：相对路径按目录边界算")
        report(DocumentModel.relativePath(of: otherFile, under: vaultRoot) == "other.md",
               "结果路径：工作区外的文件退回文件名（不把绝对路径塞进列表）")
        // 工作区是软链时，文件真实路径的前缀和根的字面量对不上 —— 以前整批结果都只剩文件名
        report(DocumentModel.relativePath(of: realFile, under: linkDir) == "real.md",
               "结果路径：软链工作区下仍能算出相对路径")

        // 工作区路径失效（改名 / 移走 / 外接盘没挂载）与「目录里就是空」要能分得开：
        // 两种情况侧栏都长成一片空白，但一句「目录中没有文件」会把用户引到错的方向。
        report(DocumentModel.folderExists(vaultRoot), "工作区存活判定：真目录算在")
        report(DocumentModel.folderExists(realFile) == false, "工作区存活判定：文件不算目录")
        report(DocumentModel.folderExists(idRoot.appendingPathComponent("已被移走")) == false,
               "工作区存活判定：不存在的路径判为失效")
        report(DocumentModel.folderExists(nil) == false, "工作区存活判定：没有路径时不为真")

        // 「打开最近」/ 程序坞菜单：同名章节要能分得开
        report(RecentFiles.menuTitle(for: "/书/第一卷/序.md") == "序.md — 第一卷",
               "最近文件标题：带上一级目录（两卷都有「序.md」时能区分）",
               "实际: \(RecentFiles.menuTitle(for: "/书/第一卷/序.md"))")
        report(RecentFiles.menuTitle(for: "/书/序.md") == "序.md — 书", "最近文件标题：正常带目录名")
        report(RecentFiles.menuTitle(for: "序.md") == "序.md", "最近文件标题：没有目录时只写文件名")
    }

    print("")
    print("== 预览 / 站内链接 / 正文渲染（v4.3 第二十一轮） ==")
    do {
        // —— 标题锚点：`[见第二章](#第二章)` 以前点了毫无反应 ——
        // 渲染出来的 <hN> 上根本没有 id，而预览层一直放行 fragment 导航。
        // 脚注有 id（fn-1），站内链接反而没有。
        report(MarkdownRenderer.headingSlug("标题") == "标题", "标题锚点：中文原样保留")
        report(MarkdownRenderer.headingSlug("Hello, World!") == "hello-world",
               "标题锚点：英文小写、空格转连字符、标点丢掉",
               "实际: \(MarkdownRenderer.headingSlug("Hello, World!"))")
        report(MarkdownRenderer.headingSlug("  ！！  ") == "",
               "标题锚点：纯标点算不出锚点（调用方会退到 section）",
               "实际: \(MarkdownRenderer.headingSlug("  ！！  "))")
        report(MarkdownRenderer.headingSlug("有**粗**体") == "有粗体",
               "标题锚点：先剥掉行内标记（与大纲显示同一套规则）",
               "实际: \(MarkdownRenderer.headingSlug("有**粗**体"))")
        report(MarkdownRenderer.headingSlug("第 1 章") == "第-1-章", "标题锚点：中文与数字之间的空格转连字符",
               "实际: \(MarkdownRenderer.headingSlug("第 1 章"))")

        let headed = MarkdownRenderer.render("# 第二章\n\n正文\n\n## 第二章\n")
        report(headed.contains("id=\"第二章\""), "标题锚点：渲染结果里带 id（以前一个都没有）")
        report(headed.contains("id=\"第二章-1\""), "标题锚点：同名标题自动加序号，不产生重复 id",
               "实际: \(headed)")
        report(MarkdownRenderer.render("# 一\n\n## 一\n\n### 一").components(separatedBy: "id=\"").count == 4,
               "标题锚点：三级同名标题各得一个唯一 id")
        // 光按同名次数编号会撞车：第二个「第二章」拿到 第二章-1，正好是第三个小节的 slug。
        let collided = MarkdownRenderer.render("# 第二章\n\n# 第二章\n\n# 第二章-1\n")
        let collidedIDs = collided.components(separatedBy: "id=\"").dropFirst().compactMap { part -> String? in
            guard let end = part.firstIndex(of: "\"") else { return nil }
            return String(part[part.startIndex..<end])
        }
        report(collidedIDs.count == 3 && Set(collidedIDs).count == 3,
               "标题锚点：同名标题与「带序号的名字」撞车时仍是唯一 id",
               "实际: \(collidedIDs)")
        report(MarkdownRenderer.render("# Content\n").contains("id=\"content-h\""),
               "标题锚点：与壳页 <main id=\"content\"> 同名的标题要改名",
               "实际: \(MarkdownRenderer.render("# Content\n"))")
        report(MarkdownRenderer.render("# fn-1\n").contains("id=\"fn-1-h\""),
               "标题锚点：撞上脚注 id（fn-1）的标题要改名",
               "实际: \(MarkdownRenderer.render("# fn-1\n"))")
        report(MarkdownRenderer.render("# 二\n\n[跳过去](#二)").contains("href=\"#二\""),
               "站内链接：目标与 href 用的是同一套 slug（点了能对上）")

        // —— 预览里的相对链接 ——
        let linkRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mw-selftest-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: linkRoot) }
        try? FileManager.default.createDirectory(at: linkRoot.appendingPathComponent("图", isDirectory: true),
                                                 withIntermediateDirectories: true)
        let nextChapter = linkRoot.appendingPathComponent("第二章.md")
        try? "# 二\n".write(to: nextChapter, atomically: true, encoding: .utf8)
        let cover = linkRoot.appendingPathComponent("图/封面.png")
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: cover)

        report(PreviewLink.resolve(href: "#小节", docDir: linkRoot) == .ignore,
               "相对链接：页内锚点交给 WebKit（不重复处理）")
        report(PreviewLink.resolve(href: "https://example.com/x", docDir: linkRoot) == .ignore,
               "相对链接：带协议的网址交给系统")
        report(PreviewLink.resolve(href: "mailto:a@b.com", docDir: linkRoot) == .ignore,
               "相对链接：mailto 也算带协议")
        // `//cdn.example.com/x.png`：没有协议前缀却不是本地路径。以前会被当成
        // 「根目录下的 cdn.example.com/x.png」，提示「文件不存在」，牛头不对马嘴。
        if case .openExternally(let cdnURL) = PreviewLink.resolve(href: "//cdn.example.com/x.png", docDir: linkRoot) {
            report(cdnURL.absoluteString == "https://cdn.example.com/x.png", "相对链接：`//` 开头的地址补成 https 交给系统",
                   "实际: \(cdnURL.absoluteString)")
        } else {
            report(false, "相对链接：`//` 开头的地址应交给系统，实际: \(PreviewLink.resolve(href: "//cdn.example.com/x.png", docDir: linkRoot))")
        }
        // 比较统一走 sameFile：临时目录在 mac 上是 `/var/…`，而系统随时可能把它
        // 规范化成 `/private/var/…`，按字面量比 URL 会让这些断言无故变红。
        func opensDocument(_ href: String, _ expected: URL) -> Bool {
            if case .openDocument(let u) = PreviewLink.resolve(href: href, docDir: linkRoot) {
                return DocumentModel.sameFile(u, expected)
            }
            return false
        }
        func opensExternally(_ href: String, _ expected: URL) -> Bool {
            if case .openExternally(let u) = PreviewLink.resolve(href: href, docDir: linkRoot) {
                return DocumentModel.sameFile(u, expected)
            }
            return false
        }
        report(opensDocument("第二章.md", nextChapter),
               "相对链接：同目录的 Markdown 在墨写里打开",
               "实际: \(PreviewLink.resolve(href: "第二章.md", docDir: linkRoot))")
        report(opensExternally("图/封面.png", cover),
               "相对链接：图片交给系统打开",
               "实际: \(PreviewLink.resolve(href: "图/封面.png", docDir: linkRoot))")
        report(opensDocument("第二章.md#小节", nextChapter),
               "相对链接：带上片段也认得出目标文件")
        report(opensDocument("%E7%AC%AC%E4%BA%8C%E7%AB%A0.md", nextChapter),
               "相对链接：百分号编码的中文文件名能解开")
        report(opensDocument("./第二章.md", nextChapter),
               "相对链接：`./` 前缀不影响解析")
        report(opensDocument("../" + linkRoot.lastPathComponent + "/第二章.md", nextChapter),
               "相对链接：`../` 回到同级目录也能解析")
        report(PreviewLink.resolve(href: "第二章.md", docDir: nil) == .needsSavedDocument,
               "相对链接：未保存的新稿要说「先保存」，而不是静默无事发生")
        if case .missing(let missURL) = PreviewLink.resolve(href: "第三章.md", docDir: linkRoot) {
            report(missURL.lastPathComponent == "第三章.md", "相对链接：目标不存在时给出要打开的确定路径")
        } else {
            report(false, "相对链接：目标不存在时应判为 missing")
        }
        report(PreviewLink.resolve(href: "", docDir: linkRoot) == .ignore, "相对链接：空 href 直接忽略")
        // 绝对路径与 `~/` 都不依赖当前文档的目录：新稿里写 `[看这里](/Users/…/x.md)`
        // 也该能跳，不能因为「还没保存」就一律拒掉。
        if case .openDocument(let absURL) = PreviewLink.resolve(href: nextChapter.path, docDir: nil) {
            report(DocumentModel.sameFile(absURL, nextChapter), "相对链接：绝对路径不依赖当前文档是否保存")
        } else {
            report(false, "相对链接：绝对路径应能解析成 openDocument，实际: \(PreviewLink.resolve(href: nextChapter.path, docDir: nil))")
        }
        if case .missing = PreviewLink.resolve(href: "~/墨写-不存在-\(UUID().uuidString).md", docDir: nil) {
            report(true, "相对链接：`~/` 展开成主目录，不存在时判 missing 而不是 needsSavedDocument")
        } else {
            report(false, "相对链接：`~/` 路径应展开后判 missing")
        }
        report(MarkdownRenderer.headingSlug("--标题--") == "标题",
               "标题锚点：首尾的连字符被去掉（`# --标题--` 与 `# 标题` 跳到同一处）",
               "实际: \(MarkdownRenderer.headingSlug("--标题--"))")

        // —— 预览运行时的几处硬约束 ——
        // 这些是 JS 行为，没法在本机跑浏览器，只能钉住「关键补丁还在」。
        // 以前它们全都不在：图片点击冒泡把光标拽走、渲染后恢复滚动被当成人滚、相对链接点了没反应。
        let js = HTMLTemplate.runtimeJS
        // 跨行比对前先把空白归一化：runtimeJS 是缩进过的多行原始字符串，Swift 会按
        // 闭合分隔符的缩进整体剥掉一层，源码里写几个空格、运行时实际剩几个，字面量对不上。
        // 「点图片挡住了冒泡」这条断言上一版就是这么误红的（代码本身没问题）。
        let jsFlat = js.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        report(js.contains("MW.suppressScroll"), "预览运行时：程序滚动统一走 suppressScroll（渲染后恢复滚动不再回传编辑器）")
        // 用「挡住冒泡紧挨着叠加层」这个位置关系来钉：`ev.stopPropagation();` 在运行时里
        // 出现三次（复制按钮、链接、图片），只查「出现过」等于没查。
        var imageStopsBubble = false
        if let overlayRange = jsFlat.range(of: "var overlay") {
            imageStopsBubble = jsFlat[jsFlat.startIndex..<overlayRange.lowerBound]
                .hasSuffix("ev.stopPropagation(); ")
        }
        report(imageStopsBubble,
               "预览运行时：点图片挡住了冒泡（不再顺带把编辑器光标拽到图片处）")
        report(js.contains("closest('a')"), "预览运行时：图片外套着链接时按跳转处理，不弹大图")
        report(js.contains("linkHref"), "预览运行时：相对链接回到原生侧解析（以前点了什么都不发生）")
        report(js.contains("a[href]"), "预览运行时：只给带 href 的链接挂监听（脚注回链不受影响）")
    }

    print("")
    print("== 4.3.1 整书导出和恢复保护 ==")
    checkRelease431(report)

    print("")
    print("== 4.3.2 安全、排版、CRLF 与工程回归 ==")
    do {
        // 1) 属性内暂存展开 XSS 与 EPUB XHTML 合法性
        let xss = MarkdownRenderer.render("[x](https://a.com \"![a](x/tabindex=1/autofocus/onfocus=alert(1)/x)\")")
        report(!xss.contains("<img") && xss.contains("title=\"![a](x/tabindex=1/autofocus/onfocus=alert(1)/x)\""),
               "链接 title 内图片写法不展开为未转义 HTML（防零点击 XSS）", "实际: \(xss)")
        let altCode = MarkdownRenderer.render("![`code`](fig.png)")
        report(altCode.contains("alt=\"`code`\"") && !altCode.contains("alt=\"<code>"),
               "图片 alt 内行内代码保持纯文本，不破坏 XHTML 属性", "实际: \(altCode)")
        let altMath = MarkdownRenderer.render("![公式 $E=mc^2$](fig.png)")
        report(altMath.contains("alt=\"公式 $E=mc^2$\"") && !altMath.contains("alt=\"公式 <span"),
               "图片 alt 内数学公式保持纯文本，不破坏 <img> 标签", "实际: \(altMath)")

        // 2) sanitizeURL 拦截控制字符、Tab 与 SVG data URL
        report(MarkdownRenderer.sanitizeURL("java\tscript:alert(1)") == nil, "sanitizeURL 拦截含 Tab 的 javascript:")
        report(MarkdownRenderer.sanitizeURL("\u{0001}javascript:alert(1)") == nil, "sanitizeURL 拦截含 C0 控制字符的 javascript:")
        report(MarkdownRenderer.sanitizeURL("file\t:///etc/passwd") == nil, "sanitizeURL 拦截含 Tab 的 file:")
        report(MarkdownRenderer.sanitizeURL("data:image/svg+xml,<svg/>") == nil, "sanitizeURL 拦截 data:image/svg+xml")
        report(MarkdownRenderer.sanitizeURL("data:image/png;base64,iVBOR") != nil, "sanitizeURL 放行安全栅格 data:image/png")

        // 3) 多行任务列表项不产生孤立 </p>
        let taskMulti = MarkdownRenderer.render("- [x] 第一行任务\n  第二行续行")
        report(taskMulti.contains("<p><input type=\"checkbox\"") && taskMulti.contains("</p>"),
               "多行任务列表项 <p>…</p> 成对闭合（EPUB XHTML 合法）", "实际: \(taskMulti)")

        // 4) 行内代码与行内数学保留内部反斜杠
        let codeSlash = MarkdownRenderer.render(#"`\d+\.\d+` 和 `\`"#)
        report(codeSlash.contains(#"<code>\d+\.\d+</code>"#) && codeSlash.contains(#"<code>\</code>"#),
               "行内代码保留内部反斜杠且不误吞闭合反引号", "实际: \(codeSlash)")
        let mathSlash = MarkdownRenderer.render(#"$S = \{1, 2, 3\}$ 与 $\$10$"#)
        report(mathSlash.contains(#"data-tex="S = \{1, 2, 3\}""#) && mathSlash.contains(#"data-tex="\$10""#),
               "行内数学保留 \\{ \\} 与 \\$ 等 LaTeX 转义", "实际: \(mathSlash)")
        let escDollar = MarkdownRenderer.render(#"价格 \$100 到 \$200"#)
        report(!escDollar.contains("mw-math") && escDollar.contains("$100"),
               "数学外层的 \\$ 仍正常转义为普通字符", "实际: \(escDollar)")

        // 5) align* 保留 \begin{align*}...\end{align*} 包装供 KaTeX 解析
        let alignHTML = MarkdownRenderer.render("\\begin{align*}\na &= b \\\\\nc &= d\n\\end{align*}")
        report(alignHTML.contains("\\begin{align*}") && alignHTML.contains("\\end{align*}"),
               "align* 环境保留 \\begin/\\end 包装供 KaTeX 正常排版", "实际: \(alignHTML)")

        // 6) 列表内围栏代码块含空行与 # 注释时不吞后文
        let listCode = MarkdownRenderer.render("- 示例\n\n  ```sh\n  echo hi\n\n  # 注释\n  ```\n\n后续正文保持段落。")
        report(listCode.contains("<p data-src-line=\"9\">后续正文保持段落。</p>") && listCode.contains("echo hi"),
               "列表内围栏代码块不吞掉后续正文", "实际: \(listCode)")

        // 7) 中文数字不误判为有序列表
        let cjkNum = MarkdownRenderer.render("一. 第一条\n二. 第二条")
        report(!cjkNum.contains("<ol>") && cjkNum.contains("一. 第一条"),
               "中文数字「一.」「二.」不被误判为 <ol>", "实际: \(cjkNum)")

        // 8) 单行 $$…$$ 后紧跟正文时不丢弃后文
        let inlineMathTrail = MarkdownRenderer.render("$$E = mc^2$$ 是爱因斯坦质能方程。")
        report(inlineMathTrail.contains("是爱因斯坦质能方程。") && inlineMathTrail.contains("data-tex=\"E = mc^2\""),
               "单行 $$…$$ 后紧跟正文时不丢弃后文", "实际: \(inlineMathTrail)")

        // 9) 脚注内引用另一条脚注
        let nestedFn = MarkdownRenderer.render("正文[^1]\n\n[^1]: 见另注[^2]\n\n[^2]: 补充说明")
        report(nestedFn.contains("id=\"fn-1\"") && nestedFn.contains("id=\"fn-2\"") && nestedFn.contains("补充说明"),
               "脚注内嵌套引用另一条脚注时两条均正确输出", "实际: \(nestedFn)")

        // 10) EPUB CRLF 标题提取与特殊字符图片名 ASCII 化
        let (crlfTitle, crlfBody) = EpubExporter.splitTitleAndBody("---\r\ntitle: 测试\r\n---\r\n\r\n# 第一章\r\n正文内容", fallback: "fallback")
        report(crlfTitle == "第一章" && crlfBody.contains("正文内容"),
               "EPUB splitTitleAndBody 正确处理 CRLF 与 front matter", "title=\(crlfTitle.debugDescription)")
        let imgRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mw-432-img-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: imgRoot) }
        try? FileManager.default.createDirectory(at: imgRoot, withIntermediateDirectories: true)
        let trickyImg = imgRoot.appendingPathComponent("图#1 100%.png")
        let minPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
        try? minPNG.write(to: trickyImg)
        let chFile = imgRoot.appendingPathComponent("01.md")
        try? "# 插图章\n\n![图](图%231%20100%25.png)\n".write(to: chFile, atomically: true, encoding: .utf8)
        let epubOut = imgRoot.appendingPathComponent("out.epub")
        if case .success = EpubExporter.export(root: imgRoot, output: epubOut),
           let data = try? Data(contentsOf: epubOut),
           let entries = MiniZip.read(data) {
            let hasAsciiImg = entries.contains { $0.name == "OEBPS/images/img-001.png" }
            let chap = entries.first { $0.name == "OEBPS/text/chap-001.xhtml" }.flatMap { String(data: $0.data, encoding: .utf8) } ?? ""
            report(hasAsciiImg && chap.contains("../images/img-001.png"),
                   "EPUB 含 #/%/空格的图片打包为规范 ASCII 路径", "entries=\(entries.map(\.name))")
        } else {
            report(false, "EPUB 特殊字符图片名导出应成功")
        }

        // 11) DiskStamp.read 对目录返回 nil
        report(DiskStamp.read(imgRoot) == nil, "DiskStamp.read 对目录返回 nil")

        // 12) UTF-32LE BOM 不误当 UTF-16LE 解码
        let utf32 = Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00])
        report(DocumentModel.decodeTextDetectingEncoding(utf32).text == nil,
               "UTF-32LE BOM 不被误判为带 NUL 的 UTF-16LE")

        // 13) scanTree 含 images/ 空资源目录不误报 truncated，且子目录按自然序排列
        let scanRoot = FileManager.default.temporaryDirectory.appendingPathComponent("mw-432-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scanRoot) }
        try? FileManager.default.createDirectory(at: scanRoot.appendingPathComponent("images"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: scanRoot.appendingPathComponent("第一卷"), withIntermediateDirectories: true)
        try? Data([1, 2, 3]).write(to: scanRoot.appendingPathComponent("images/a.png"))
        try? "a".write(to: scanRoot.appendingPathComponent("第一卷/10.md"), atomically: true, encoding: .utf8)
        try? "b".write(to: scanRoot.appendingPathComponent("第一卷/2.md"), atomically: true, encoding: .utf8)
        let scan = DocumentModel.scanTree(root: scanRoot)
        let subNames = scan.nodes.first(where: { $0.name == "第一卷" })?.children.map(\.name) ?? []
        report(!scan.truncated && subNames == ["2.md", "10.md"],
               "scanTree 忽略纯图片目录不误报截断，且子目录自然排序", "truncated=\(scan.truncated) kids=\(subNames)")

        // 14) CRLF 围栏配对、语言识别、空列表退出、块缩进与 HTML 属性字符串着色
        report(FencePairing.marker(in: "```\r\n")?.info == "", "CRLF 闭合围栏正确识别为空 info")
        report(SyntaxHighlighter.fenceLanguage("```swift\r\n") == "swift", "CRLF 围栏语言正确识别")
        let crlfExit = ListContinuation.analyze("- \r\n", cursorLocation: 2, insideFence: false)
        report(crlfExit?.exitPrefixRange != nil, "CRLF 空列表项回车正确退出列表")
        let crlfIndent = ListContinuation.indentBlock("a\r\nb\r\n", outdent: false)
        report(crlfIndent.text == "  a\r\n  b\r\n", "CRLF 整块缩进不产生多余尾行", "实际: \(crlfIndent.text.debugDescription)")
        let htmlTokens = SyntaxHighlighter.tokens(in: "<div class=\"hero\">hi</div>", lang: "html")
        let nsHtml = "<div class=\"hero\">hi</div>" as NSString
        report(htmlTokens.contains { nsHtml.substring(with: $0.range) == "\"hero\"" },
               "HTML 闭合标签内的属性字符串保留独立着色 token")

        // 15) 预览运行时防跳回与导出等图
        let js = HTMLTemplate.runtimeJS
        report(js.contains("MW.leafAnchors"), "预览运行时：lineAtTop 使用叶级锚点防止列表/表格内反向跳回")
        report(js.contains("MW.whenImagesReady"), "预览运行时：导出前等待图片加载解码")

        // 16) LocalSuite URL Scheme 与脱敏快照读写
        let openCmd = MarkWriteURLCommand.parse(URL(string: "markwrite://open?path=/tmp/a.md&line=12")!)
        report(openCmd == .open(path: "/tmp/a.md", line: 12), "markwrite://open 解析路径与行号")
        let appendCmd = MarkWriteURLCommand.parse(URL(string: "markwrite://append?text=hello&source=ClipStack")!)
        report(appendCmd == .append(text: "hello", image: nil, file: nil, source: "ClipStack"), "markwrite://append 解析正文与来源")
        let appendImgCmd = MarkWriteURLCommand.parse(URL(string: "markwrite://append?image=/tmp/shot.png&text=OCR%E6%96%87%E5%AD%97&source=Safari")!)
        report(appendImgCmd == .append(text: "OCR文字", image: "/tmp/shot.png", file: nil, source: "Safari"), "markwrite://append 解析截图与 OCR 参数")
        let imgInboxDir = FileManager.default.temporaryDirectory.appendingPathComponent("mw-img-inbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: imgInboxDir) }
        try? FileManager.default.createDirectory(at: imgInboxDir, withIntermediateDirectories: true)
        let fakePng = imgInboxDir.appendingPathComponent("src.png")
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: fakePng)
        let targetMd = imgInboxDir.appendingPathComponent("素材收集.md")
        let importedRel = try? SuiteCoordinator.importImageIfPresent(fakePng.path, nextTo: targetMd)
        let imgBlock = SuiteCoordinator.formatInboxBlock(text: "识别段落", imageRelativePath: importedRel, source: "ClipStack")
        report(importedRel?.hasPrefix("assets/clip-") == true && imgBlock.contains("![截图素材](assets/clip-") && imgBlock.contains("OCR 识别文字"),
               "截图导入 assets/ 并生成带 OCR 引文的 Markdown 块")
        let focusCmd = MarkWriteURLCommand.parse(URL(string: "markwrite://focus?enabled=1")!)
        report(focusCmd == .focus(enabled: true), "markwrite://focus 解析开关状态")
        let snapFile = FileManager.default.temporaryDirectory.appendingPathComponent("mw-suite-snap-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: snapFile) }
        let sampleSnap = SuiteWritingSnapshot(
            version: 1, updatedAt: "2026-12-25T12:00:00Z", today: "2026-12-25",
            workspaceName: "潮汐邮局", activeDocumentName: "01.md",
            todayWordsDelta: 520, activeDocumentWords: 2100, writingMinutes: 35
        )
        try? SuiteWritingSnapshot.write(sampleSnap, to: snapFile)
        let decodedSnap = (try? Data(contentsOf: snapFile)).flatMap { try? JSONDecoder().decode(SuiteWritingSnapshot.self, from: $0) }
        report(decodedSnap == sampleSnap, "脱敏写作快照序列化与反序列化一致")
        let searchURL = SuiteCoordinator.clipStackWorkspaceSearchURL(workspaceName: "潮汐邮局")
        report(searchURL?.scheme == "clipstack" && searchURL?.host == "search" && searchURL?.absoluteString.contains("q=") == true,
               "MarkWrite 工作区素材检索构造 clipstack://search URL")
        let quickURL = SuiteCoordinator.clipStackWorkspaceSearchURL(workspaceName: nil)
        report(quickURL?.absoluteString == "clipstack://quick",
               "无工作区时降级构造 clipstack://quick URL")
    }
    if ProcessInfo.processInfo.environment["PERF_BENCH"] == "1" {
        // 1. MarkdownRenderer.render on ~150KB mixed CJK+Markdown manuscript
        let para = "傍晚六点半，潮水退过邮局石阶，信封上的**朱砂邮戳**在湿冷的海风里依然清晰。参见 [官网](https://wanglinwuying.github.io/SuSuite/) 与 `Swift 6` 代码片段。\n\n"
        let bigDoc = (0..<500).map { i in
            (i % 20 == 0 ? "## 第 \(i / 20 + 1) 章 海风与信箱\n\n" : "") + para
        }.joined()
        let tRender0 = CFAbsoluteTimeGetCurrent()
        let renderedHTML = MarkdownRenderer.render(bigDoc)
        let renderMs = (CFAbsoluteTimeGetCurrent() - tRender0) * 1000

        // 2. MarkdownRenderer.wordCount 10x on ~150KB doc
        let tWord0 = CFAbsoluteTimeGetCurrent()
        var wcSum = 0
        for _ in 0..<10 { wcSum += MarkdownRenderer.wordCount(bigDoc) }
        let word10Ms = (CFAbsoluteTimeGetCurrent() - tWord0) * 1000

        // 3. SyntaxHighlighter.changedSpan on ~150KB doc with middle edit
        let midIdx = bigDoc.index(bigDoc.startIndex, offsetBy: bigDoc.count / 2)
        let editedDoc = String(bigDoc[..<midIdx]) + "新增润色句子" + String(bigDoc[midIdx...])
        let tSpan0 = CFAbsoluteTimeGetCurrent()
        var spanLoc = 0
        for _ in 0..<10 {
            spanLoc += SyntaxHighlighter.changedSpan(old: bigDoc, new: editedDoc).location
        }
        let span10Ms = (CFAbsoluteTimeGetCurrent() - tSpan0) * 1000

        // 4. DocumentModel.searchHits across 100 x 15KB files (98% non-matching)
        let benchFiles = (0..<100).map { i in
            let body = String(repeating: para, count: 60)
            return i == 42 || i == 84 ? body + "\n关键线索：潮汐邮局密钥\n" : body
        }
        let tSearch0 = CFAbsoluteTimeGetCurrent()
        var hitTotal = 0
        for text in benchFiles {
            hitTotal += DocumentModel.searchHits(in: text, query: "潮汐邮局密钥", maxHits: 5).count
        }
        let search100Ms = (CFAbsoluteTimeGetCurrent() - tSearch0) * 1000

        // 5. MiniZip.crc32 on 10 MB Data
        let blob = Data(repeating: 0x5A, count: 10 * 1024 * 1024)
        let tCRC0 = CFAbsoluteTimeGetCurrent()
        let crc = MiniZip.crc32(blob)
        let crc10MBMs = (CFAbsoluteTimeGetCurrent() - tCRC0) * 1000

        print(String(format: "PERF_MW | render150k=%.2fms | word10x=%.2fms | span10x=%.2fms | search100=%.2fms | crc10MB=%.2fms (html=%d wc=%d span=%d hits=%d crc=%u)",
                     renderMs, word10Ms, span10Ms, search100Ms, crc10MBMs,
                     renderedHTML.count, wcSum, spanLoc, hitTotal, crc))
    }

    print("")
    print("== 公众号 / 知乎内联排版 ==")
    let sampleBody = MarkdownRenderer.render("## 第一章\n\n海风吹过**石阶**。\n\n> 旧信封上的邮戳。")
    let wechatOut = HTMLTemplate.wechatInlineHTML(from: sampleBody)
    report(wechatOut.contains("<section style="), "公众号容器带内联字体与行距")
    report(wechatOut.contains("border-left:3px solid #C83C2E"), "二级标题与引用带朱砂红内联样式")
    report(wechatOut.contains("font-size:15.5px"), "正文段落含舒适中文行距内联样式")

    print("")
    print("== EPUB 东方美学自动封面 ==")
    if let coverPNG = EpubExporter.generateCoverPNG(bookTitle: "潮汐邮局", chapterCount: 12) {
        let isPNG = [UInt8](coverPNG.prefix(4)) == [0x89, 0x50, 0x4E, 0x47]
        report(isPNG && coverPNG.count > 4096, "自动生成 1200×1600 有效 PNG 封面")
    } else {
        report(false, "自动生成 1200×1600 有效 PNG 封面", "返回 nil")
    }
    let coverBook = EpubExporter.Book(
        chapters: [EpubExporter.Chapter(fileRef: "text/chap-001.xhtml", title: "第一章", xhtml: EpubExporter.chapterXHTML(title: "第一章", bodyHTML: "<p>正文</p>"))],
        assets: []
    )
    let epubWithCover = EpubExporter.buildEpub(book: coverBook, bookTitle: "潮汐邮局")
    let epubText = String(decoding: epubWithCover, as: UTF8.self)
    report(epubText.contains("OEBPS/cover.png") && epubText.contains("properties=\"cover-image\""), "EPUB 自动内嵌封面图片与 OPF 声明")

    print("")
    print("== 素瓷长图文卡片导出 ==")
    if let cardPNG = HTMLTemplate.renderShareCardPNG(title: "退回的信", markdown: "# 退回的信\n\n海风吹过**邮局石阶**，信封上的朱砂印依然清晰。\n\n> 愿每一封慢信都有回音。") {
        let isPNG = [UInt8](cardPNG.prefix(4)) == [0x89, 0x50, 0x4E, 0x47]
        report(isPNG && cardPNG.count > 4096, "生成 1080px 素瓷长图文有效 PNG")
    } else {
        report(false, "生成 1080px 素瓷长图文有效 PNG", "返回 nil")
    }

    print("")
    print("== 小红书 3:4 自动分页组图 & 章节时光机 ==")
    let longArticle = "# 南溪夏末\n\n" + (1...18).map { "第 \($0) 段：老槐树下的晚风把草稿纸吹得哗哗作响，窗边的橘子汽水冒着细密的气泡，把整个夏天的光都折射出来。" }.joined(separator: "\n\n")
    let carousel = HTMLTemplate.renderXiaohongshuCarouselPNGs(title: "南溪夏末", markdown: longArticle)
    report(carousel.count >= 2 && carousel.allSatisfy { [UInt8]($0.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] }, "长文自动分页生成多张 1080×1440 小红书组图 PNG（实际 \(carousel.count) 张）")

    let snapDir = FileManager.default.temporaryDirectory.appendingPathComponent("mw-snap-test-\(UUID().uuidString)")
    let snapStore = ChapterSnapshotStore(baseDirectory: snapDir, maxPerDocument: 2)
    defer { try? FileManager.default.removeItem(at: snapDir) }
    do {
        _ = try snapStore.save(text: "第一稿正文", key: "/tmp/book/01.md", title: "01.md", label: "初稿")
        usleep(15_000)
        _ = try snapStore.save(text: "第二稿正文", key: "/tmp/book/01.md", title: "01.md", label: "二稿")
        usleep(15_000)
        let latest = try snapStore.save(text: "第三稿定稿", key: "/tmp/book/01.md", title: "01.md", label: "定稿")
        let listed = snapStore.list(key: "/tmp/book/01.md")
        report(listed.count == 2 && listed.first?.id == latest.id, "章节时光机按上限淘汰旧快照并倒序排列")
        report(snapStore.loadContent(latest) == "第三稿定稿", "章节时光机读取快照正文无损一致")
    } catch {
        report(false, "章节时光机保存与恢复", "\(error)")
    }

    print("")
    print("== EPUB 四色矿物釉封面 & 创作者资料卡 ==")
    for theme in EpubExporter.EpubCoverTheme.allCases {
        if let png = EpubExporter.generateCoverPNG(bookTitle: "潮汐邮局", chapterCount: 16, theme: theme, author: "林海") {
            let ok = [UInt8](png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] && png.count > 4096
            report(ok, "EPUB「\(theme.title)」封面生成有效 1200×1600 PNG")
        } else {
            report(false, "EPUB「\(theme.title)」封面生成有效 1200×1600 PNG", "返回 nil")
        }
    }
    let authorEpub = EpubExporter.buildEpub(book: coverBook, bookTitle: "潮汐邮局", coverTheme: .lake, author: "林海")
    let authorEpubText = String(decoding: authorEpub, as: UTF8.self)
    report(authorEpubText.contains("<dc:creator>林海</dc:creator>"), "EPUB OPF 写入自定义作者署名")

    let cardDir = FileManager.default.temporaryDirectory.appendingPathComponent("mw-card-test-\(UUID().uuidString)")
    let cardStore = CreatorCardStore(baseDirectory: cardDir)
    defer { try? FileManager.default.removeItem(at: cardDir) }
    do {
        let card = CreatorCard(kind: "人物", title: "林夏", body: "旧书店掌柜，随身带一支铜笔。")
        try cardStore.save([card], workspaceKey: "/tmp/book-demo")
        let loaded = cardStore.load(workspaceKey: "/tmp/book-demo")
        report(loaded.count == 1 && loaded.first?.title == "林夏", "创作者资料卡按工作区保存与读取无损")
    } catch {
        report(false, "创作者资料卡按工作区保存与读取无损", "\(error)")
    }

    print("")
    print("== 中文成稿体检 & 小红书四色组图 ==")
    let healthSample = """
    在Mac上写2026年的小说，他说“你好”，又说「再见」，，
    林下推开旧书店的门，林夏已经站在窗边。
    """
    let healthIssues = ManuscriptHealthChecker.analyze(text: healthSample, characterNames: ["林夏"])
    let cats = Set(healthIssues.map(\.category))
    report(cats.contains("中英文混排"), "成稿体检识别中英文/数字混排缺空格")
    report(cats.contains("引号统一"), "成稿体检识别弯引号与直角引号混用")
    report(cats.contains("标点检查"), "成稿体检识别连续异常标点")
    report(cats.contains("人物名校对"), "成稿体检对照人物卡识别疑似笔误「林下 → 林夏」")
    let inkCarousel = HTMLTemplate.renderXiaohongshuCarouselPNGs(title: "夜航", markdown: "# 夜航\n\n灯塔照亮防波堤。", theme: .ink, includeCoverSlide: true, author: "林海")
    report(inkCarousel.count >= 2 && inkCarousel.allSatisfy { [UInt8]($0.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] }, "小红书 3:4 墨砚釉色含独立封面页生成有效 PNG（实际 \(inkCarousel.count) 张）")

    print("")
    print("== Wave 9：成稿一键自动修复 / 公众号四色釉+外链注 / 金句签 / 藏书票 / URL 卡片 ==")
    let rawFixSample = "在Mac上写2026年稿子，，他说「你好」，保留 `Mac2026` 与 https://example.com/a2026\n```\n在Mac2026代码块不动\n```\n"
    let fixedResult = ManuscriptHealthChecker.autoFix(text: rawFixSample)
    report(fixedResult.contains("在 Mac 上写 2026 年稿子，他说“你好”"), "成稿一键修复：自动补齐中英文/数字空格、收敛重复标点与统一引号", "实际：\(fixedResult)")
    report(fixedResult.contains("`Mac2026`") && fixedResult.contains("https://example.com/a2026") && fixedResult.contains("在Mac2026代码块不动"), "成稿一键修复：绝不误伤行内代码、URL 与代码块")

    let richWechatBody = MarkdownRenderer.render("## 引言\n\n详见 [素序官网](https://example.com/susuite)。\n\n![素瓷桌面](desk.png)")
    let pineWechat = HTMLTemplate.wechatInlineHTML(from: richWechatBody, options: .init(glaze: .pine, indentFirstLine: true))
    report(pineWechat.contains("#1E8C76") && pineWechat.contains("text-indent:2em;"), "公众号排版：支持松烟青矿物釉与段首两字缩进")
    report(pineWechat.contains("[1]") && pineWechat.contains("参考链接") && pineWechat.contains("https://example.com/susuite"), "公众号排版：外链自动转上标并在文末汇总参考链接")
    report(pineWechat.contains("<figcaption") && pineWechat.contains("素瓷桌面"), "公众号排版：图片 alt 自动渲染居中图注")

    if let bookmark = HTMLTemplate.renderQuoteBookmarkPNG(quote: "慢一点写，字句才会在纸上留住回声。", sourceTitle: "潮汐邮局", author: "林海", theme: .lake) {
        report([UInt8](bookmark.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] && bookmark.count > 4096, "书页金句签：生成有效 3:4 PNG")
    } else {
        report(false, "书页金句签：生成有效 3:4 PNG", "返回 nil")
    }
    if let exLibris = HTMLTemplate.renderExLibrisMilestonePNG(bookTitle: "潮汐邮局", totalWords: 102400, chapterCount: 28, quote: "写完最后一页时，窗外刚好天亮。", author: "林海", theme: .persimmon, focusEngraving: "素时账本印记 · 近 7 天专注 12.5 小时（18 段心流）") {
        report([UInt8](exLibris.prefix(4)) == [0x89, 0x50, 0x4E, 0x47] && exLibris.count > 4096, "完稿藏书票 Ex Libris（含素时账本专注刻痕）：生成有效 3:4 PNG")
    } else {
        report(false, "完稿藏书票 Ex Libris（含素时账本专注刻痕）：生成有效 3:4 PNG", "返回 nil")
    }

    let cardURL = URL(string: "markwrite://card?kind=%E7%81%B5%E6%84%9F&title=%E9%9B%A8%E5%A4%9C%E7%94%B5%E8%BD%A6&body=%E7%AA%97%E7%8E%BB%E7%92%83%E6%98%A0%E5%87%BA%E8%A1%97%E7%81%AF")!
    if case .saveCard(let kind, let title, let body) = MarkWriteURLCommand.parse(cardURL) {
        report(kind == "灵感" && title == "雨夜电车" && body.contains("街灯"), "跨应用 URL：markwrite://card 正确解析灵感资料卡")
    } else {
        report(false, "跨应用 URL：markwrite://card 正确解析灵感资料卡")
    }

    let goalOff = DailyWordGoalStatus.evaluate(written: 300, goal: 0)
    let goalHalf = DailyWordGoalStatus.evaluate(written: 500, goal: 1000)
    let goalDone = DailyWordGoalStatus.evaluate(written: 1200, goal: 1000)
    report(!goalOff.isEnabled && !goalOff.isReached, "每日温和字数目标：关闭时静默不触发")
    report(goalHalf.isEnabled && !goalHalf.isReached && abs(goalHalf.progress - 0.5) < 0.01, "每日温和字数目标：进行中准确计算进度")
    report(goalDone.isReached && goalDone.progress == 1.0 && goalDone.label.contains("达成"), "每日温和字数目标：达成后给出温和纪念提示")

    let wbWritingDir = FileManager.default.temporaryDirectory.appendingPathComponent("mw-wb-write-\(UUID().uuidString)")
    let wbBinaryDir = FileManager.default.temporaryDirectory.appendingPathComponent("mw-wb-bin-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: wbWritingDir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: wbBinaryDir, withIntermediateDirectories: true)
    try? "# 第一章".write(to: wbWritingDir.appendingPathComponent("ch01.md"), atomically: true, encoding: .utf8)
    try? Data([0x00, 0x01]).write(to: wbBinaryDir.appendingPathComponent("asset.png"))
    report(SuiteCoordinator.directoryContainsWritingFiles(wbWritingDir), "工作台目录提示：含 Markdown 稿件的目录正确识别")
    report(!SuiteCoordinator.directoryContainsWritingFiles(wbBinaryDir), "工作台目录提示：纯非文稿目录静默忽略，不打扰作者")
    try? FileManager.default.removeItem(at: wbWritingDir)
    try? FileManager.default.removeItem(at: wbBinaryDir)

    if failed == 0 {
        print("✅ 全部通过：\(passed) 项")
        exit(0)
    } else {
        print("❌ 失败 \(failed) 项 / 共 \(passed + failed) 项")
        exit(1)
    }
}
