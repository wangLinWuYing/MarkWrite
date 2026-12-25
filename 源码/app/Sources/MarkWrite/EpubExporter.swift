import Foundation

// MARK: - EPUB 3 整书导出（v4.0：工作区 → 一本书）
// 章节 = 工作区内的 Markdown / 文本文件（相对路径自然排序）；标题取首个 H1/H2，缺省用文件名
// 数学公式以等宽原文样式呈现（不经 KaTeX 管线，保证 EPUB 离线自包含）

enum EpubExporter {

    struct Chapter {
        let fileRef: String      // OEBPS 内相对路径，如 text/chap-001.xhtml
        let title: String
        let xhtml: String
    }

    /// 书内图片：href 是 OEBPS 内的相对路径（images/xxx.png）
    struct Asset {
        let href: String
        let data: Data
        let mime: String
    }

    /// 一本待写的书：章节、图片、是否被 300 篇上限截断。
    /// 以前章节和图片分别躺在 `lastAssets` 这样的 static 变量里，`buildEpub` 再去读 ——
    /// 两次导出只要有一点重叠（工作区导出 + 另一窗口导出），图片就可能串到别人的书里。
    /// 现在全部按值传递，没有任何跨调用的共享状态。
    struct Book {
        let chapters: [Chapter]
        let assets: [Asset]
        let truncated: Bool
    }

    struct ExportReport {
        let chapterCount: Int
        /// 工作区文件超过上限、只收录了前 maxFiles 篇
        let truncated: Bool
    }

    // MARK: 对外入口

    @discardableResult
    static func export(root: URL, output: URL, bookTitle: String? = nil) -> Result<ExportReport, Error> {
        do {
            let book = buildBook(root: root)
            guard !book.chapters.isEmpty else {
                return .failure(NSError(domain: "mw.epub", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: "工作区中没有可收录的 Markdown / 文本文件"]))
            }
            let data = buildEpub(book: book, bookTitle: bookTitle ?? root.lastPathComponent)
            // 空包说明体积越过了 ZIP32 的 4 GiB 上限：宁可明确报错，也不写一个打不开的 .epub
            guard !data.isEmpty else {
                return .failure(NSError(domain: "mw.epub", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "书太大了（超过 4 GB），无法写入单个 EPUB。请减少内嵌图片，或拆成两本书分别导出。"]))
            }
            try data.write(to: output, options: .atomic)
            return .success(ExportReport(chapterCount: book.chapters.count, truncated: book.truncated))
        } catch {
            return .failure(error)
        }
    }

    // MARK: 章节收集

    /// 收集结果带上「是否被截断」，不再往 static 变量里塞
    static func collectSources(root: URL, maxFiles: Int = 300) -> (files: [URL], truncated: Bool) {
        var files: [URL] = []
        var queue = [root]
        var cursor = 0
        // 游标走队首，不用 removeFirst()（每次都要把整个数组往前挪一格）
        while cursor < queue.count, files.count < maxFiles {
            let dir = queue[cursor]
            cursor += 1
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for item in items {
                if DocumentModel.workspaceSkipDirs.contains(item.lastPathComponent) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir { queue.append(item) }
                else if DocumentModel.workspaceTextExts.contains(item.pathExtension.lowercased()) { files.append(item) }
            }
        }
        let truncated = files.count >= maxFiles
        let rootPath = root.path + "/"
        let sorted = files
            .map { (url: $0, rel: String($0.path.dropFirst(rootPath.count))) }
            .sorted { $0.rel.localizedStandardCompare($1.rel) == .orderedAscending }
            .map { $0.url }
        return (sorted, truncated)
    }

    static func buildBook(root: URL) -> Book {
        let (sources, truncated) = collectSources(root: root)

        // 第一遍：给每个文件分配章节文件名，建立「源文件路径 → 章节」映射（跨章链接改写用）
        var plans: [(url: URL, fileRef: String, text: String, fallback: String)] = []
        var refByPath: [String: String] = [:]
        for (idx, url) in sources.enumerated() {
            guard let data = try? Data(contentsOf: url) else { continue }
            // 与打开文件共用解码回退：UTF-8 解不了的 GB18030 稿子以前会整章变成替换符
            guard let text = DocumentModel.decodeText(data) else { continue }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let fileRef = String(format: "text/chap-%03d.xhtml", idx + 1)
            refByPath[url.resolvingSymlinksInPath().path] = fileRef
            plans.append((url, fileRef, text, (url.lastPathComponent as NSString).deletingPathExtension))
        }

        var chapters: [Chapter] = []
        var usedTitles = Set<String>()
        var assets: [String: Asset] = [:]
        var usedAssetHrefs = Set<String>()

        for plan in plans {
            let (title, body) = splitTitleAndBody(plan.text, fallback: plan.fallback)
            var unique = title
            var n = 2
            while usedTitles.contains(unique) { unique = "\(title) (\(n))"; n += 1 }
            usedTitles.insert(unique)

            // 跨章链接：[第二章](chap2.md) → 对应的 xhtml；图片 → OEBPS/images 内实体文件
            var html = rewriteChapterLinks(body, sourceDir: plan.url.deletingLastPathComponent(),
                                           refByPath: refByPath, currentRef: plan.fileRef)
            html = packImages(html, sourceDir: plan.url.deletingLastPathComponent(),
                              assets: &assets, usedHrefs: &usedAssetHrefs)
            chapters.append(Chapter(fileRef: plan.fileRef, title: unique,
                                    xhtml: chapterXHTML(title: unique, bodyHTML: html)))
        }
        return Book(chapters: chapters, assets: Array(assets.values), truncated: truncated)
    }

    /// 跨章链接：Markdown 里指向工作区内另一篇文档的相对链接，改写为对应章节文件
    private static func rewriteChapterLinks(_ html: String, sourceDir: URL,
                                            refByPath: [String: String], currentRef: String) -> String {
        guard !refByPath.isEmpty else { return html }
        guard let re = try? NSRegularExpression(pattern: "href=\"([^\"#]+)(#[^\"]*)?\"", options: []) else { return html }
        let ns = html as NSString
        let matches = re.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        var out = html
        for m in matches.reversed() {
            let raw = m.group(1, in: ns)
            if raw.contains("://") || raw.hasPrefix("mailto:") { continue }
            let decoded = raw.removingPercentEncoding ?? raw
            let target = URL(fileURLWithPath: decoded, relativeTo: sourceDir).standardizedFileURL
            let anchor = m.group(2, in: ns)
            guard let ref = refByPath[target.resolvingSymlinksInPath().path] else { continue }
            if ref == currentRef {
                // 章内互链（chap1.md#part 写在 chap1.md 自己里）：EPUB 里没有 .md 这个文件，
                // 留着原样就是一条死链。有锚点就退化成纯锚点，没有锚点则保持不动。
                if !anchor.isEmpty {
                    out = (out as NSString).replacingCharacters(in: m.range, with: "href=\"\(anchor)\"")
                }
                continue
            }
            out = (out as NSString).replacingCharacters(
                in: m.range, with: "href=\"\(relativeHref(from: currentRef, to: ref))\(anchor)\"")
        }
        return out
    }

    /// 两个 OEBPS 内相对路径之间的相对引用。
    /// 以前是 `ref.replacingOccurrences(of: "text/", with: "")`：只要章节目录叫 text/ 就碰巧对，
    /// 路径里别处出现 "text/"（比如 assets/text/…）会被一起吃掉。改成逐段比较。
    static func relativeHref(from currentRef: String, to ref: String) -> String {
        let curDirs = currentRef.split(separator: "/").dropLast().map(String.init)
        let target = ref.split(separator: "/").map(String.init)
        guard let file = target.last else { return ref }
        let tgtDirs = Array(target.dropLast())
        var common = 0
        while common < curDirs.count, common < tgtDirs.count, curDirs[common] == tgtDirs[common] { common += 1 }
        var parts = Array(repeating: "..", count: curDirs.count - common)
        parts.append(contentsOf: tgtDirs[common...])
        parts.append(file)
        return parts.joined(separator: "/")
    }

    /// 本地图片打包进 EPUB：读文件、按 PNG/JPEG/GIF/SVG/WebP 定 MIME，重名自动加序号
    private static func packImages(_ html: String, sourceDir: URL,
                                   assets: inout [String: Asset], usedHrefs: inout Set<String>) -> String {
        // 只认 <img 的 src：全文匹配 src="…" 会把页内脚本 / SVG 里的同名属性也算进来
        guard let re = try? NSRegularExpression(pattern: "<img\\b[^>]*?\\ssrc=\"([^\"]+)\"", options: []) else { return html }
        let ns = html as NSString
        let matches = re.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        var out = html
        for m in matches.reversed() {
            let raw = m.group(1, in: ns)
            let lower = raw.lowercased()
            // 网络图片与 data: 图片保持原样（EPUB 允许远程资源，且 data: 在部分阅读器上不显示）
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") { continue }
            let decoded = raw.removingPercentEncoding ?? raw
            let file: URL
            if decoded.hasPrefix("/") {
                file = URL(fileURLWithPath: decoded)
            } else if decoded.hasPrefix("~/") {
                file = URL(fileURLWithPath: NSString(string: decoded).expandingTildeInPath)
            } else {
                file = sourceDir.appendingPathComponent(decoded)
            }
            let ext = file.pathExtension.lowercased()
            // 不是图片就别往书里塞：default 曾经把 notes.txt / 目录也当 image/png 打包，
            // 阅读器打开就是一张破图，而且整个文件仍占着 EPUB 体积。
            guard DocumentModel.imageExts.contains(ext) else { continue }
            guard let data = try? Data(contentsOf: file) else { continue }
            let mime: String
            switch ext {
            case "jpg", "jpeg": mime = "image/jpeg"
            case "gif": mime = "image/gif"
            case "svg": mime = "image/svg+xml"
            case "webp": mime = "image/webp"
            case "bmp": mime = "image/bmp"
            case "tif", "tiff": mime = "image/tiff"
            case "heic": mime = "image/heic"
            default: mime = "image/png"
            }
            // 文件名可能重名（不同目录下的 1.png）：缓存键用绝对路径，href 冲突时加序号
            let key = file.resolvingSymlinksInPath().path
            let asset: Asset
            if let hit = assets[key] {
                asset = hit
            } else {
                var name = file.lastPathComponent.isEmpty ? "image.\(ext.isEmpty ? "png" : ext)" : file.lastPathComponent
                var suffix = 2
                let stem = (name as NSString).deletingPathExtension
                let extPart = (name as NSString).pathExtension
                while usedHrefs.contains("images/" + name) {
                    name = extPart.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(extPart)"
                    suffix += 1
                }
                usedHrefs.insert("images/" + name)
                asset = Asset(href: "images/" + name, data: data, mime: mime)
                assets[key] = asset
            }
            // 章节文件在 OEBPS/text/ 下，图片在 OEBPS/images/ 下。
            // 输出要经 XML 转义：中文文件名里的空格、& 直接写进属性会让 XHTML 解析失败、整屏空白。
            guard let srcRange = m.groupRange(1) else { continue }
            out = (out as NSString).replacingCharacters(in: srcRange, with: "../" + escapeXML(asset.href))
        }
        return out
    }

    /// 标题 = 文件内首个 H1/H2（含 # 前缀行）；正文 = 去掉标题行后的渲染结果
    static func splitTitleAndBody(_ text: String, fallback: String) -> (String, String) {
        var lines = text.components(separatedBy: "\n")
        // YAML front matter 先跳过，否则第一篇通常是 `---` 开头，标题永远取不到、退回文件名。
        // 关键：这段**只用来找标题**，不能真的从 lines 里删掉 —— 没有标题时下面会把整个
        // lines 当正文，一删就把 front matter 之后的开头几行（常常正是首段）永久丢了。
        var searchFrom = 0
        if let first = lines.first?.trimmingCharacters(in: .whitespaces), first == "---" {
            var end = -1
            var k = 1
            while k < lines.count {
                let t = lines[k].trimmingCharacters(in: .whitespaces)
                if t == "---" || t == "..." { end = k; break }
                if t.isEmpty { break }
                k += 1
            }
            if end > 0 { searchFrom = end + 1 }
        }
        var title: String?
        var start = 0
        // 从 front matter 之后开始找标题，但 start 仍是相对整篇的行号
        for i in min(searchFrom, lines.count)..<lines.count {
            let raw = lines[i]
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { start = i + 1; continue }
            // 只认行首一到两个 #；代码围栏的 ``` 不是标题
            if t.hasPrefix("# ") {
                title = String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                start = i + 1
            } else if t.hasPrefix("## ") {
                title = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                start = i + 1
            }
            break
        }
        // 去掉两处 title! ：空标题在这里就归一成 fallback，下面只有一条路径。
        let resolved: String
        if let t = title, !t.isEmpty, start > 0, start <= lines.count {
            resolved = t
            // 标题行若在文件头（前几行内），从其后开始渲染，避免书内重复大标题
            lines.removeSubrange(0..<start)
        } else {
            // 没找到标题：整篇（含 front matter 之后的全部行）都当正文，不从任何地方截断
            resolved = fallback
        }
        let bodyText = lines.joined(separator: "\n")
        let html = MarkdownRenderer.render(bodyText.isEmpty ? text : bodyText)
        return (resolved, html)
    }

    // MARK: XHTML

    /// HTML → 可嵌入 EPUB 的 XHTML 片段：<img>/<br>/<hr> 等自闭合； data-src-line 属性去除
    static func sanitizeXHTML(_ html: String) -> String {
        var s = html
        // data-src-line 只在代码块折叠时可能带 "-2" 之类的后缀，一并去掉
        s = s.replacingOccurrences(of: " data-src-line=\"[^\"]*\"", with: "", options: .regularExpression)
        // 一次正则取出「标签名 + 属性」，已是 /> 的跳过、否则只补一个斜杠。
        // 以前每个标签跑两遍全局替换，靠 "/>/>" 事后补丁去重，遇到 <source-map> 这类自定义标签会切错。
        guard let re = try? NSRegularExpression(
            pattern: "<(img|br|hr|input|source)(?=[\\s/>])((?:[^>\"]|\"[^\"]*\")*)>",
            options: []
        ) else { return s }
        let ns = s as NSString
        let matches = re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            let inner = m.group(2, in: ns)
            if inner.trimmingCharacters(in: .whitespaces).hasSuffix("/") { continue }
            let tag = m.group(1, in: ns)
            s = (s as NSString).replacingCharacters(in: m.range, with: "<\(tag)\(inner)/>")
        }
        return s
    }

    static func chapterXHTML(title: String, bodyHTML: String) -> String {
        let body = sanitizeXHTML(bodyHTML)
        // 正文里的未配对 & 和裸 < 会让 XHTML 解析直接失败，阅读器里整章空白。
        // escapeHTML 生成的标记都是合法的，这里只做「补齐」：先保住已有实体，再转义漏网的 &。
        let safeBody = repairEntities(body)
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
        <head>
          <title>\(escapeXML(title))</title>
          <link rel="stylesheet" type="text/css" href="../style.css"/>
        </head>
        <body>
        <h1 class="chapter-title">\(escapeXML(title))</h1>
        \(safeBody)
        </body>
        </html>
        """
    }

    /// 把正文里没转义的 & 补成 &amp;（跳过 &amp; &lt; &gt; &quot; &apos; &#123; 这类既有实体）
    static func repairEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        guard let re = try? NSRegularExpression(pattern: "&(?!(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#\\d{1,7}|#[xX][0-9a-fA-F]{1,6});)", options: []) else { return s }
        let ns = s as NSString
        let matches = re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        var cursor = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += "&amp;"
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    // MARK: EPUB 组装

    static func buildEpub(book: Book, bookTitle: String) -> Data {
        let chapters = book.chapters
        let assets = book.assets.sorted(by: { $0.href < $1.href })
        let uuid = UUID().uuidString
        let date = ISO8601DateFormatter().string(from: Date())   // 形如 2026-09-22T14:44:09Z，符合 dcterms:modified

        var entries: [MiniZip.Entry] = []
        // EPUB 规范：mimetype 必须第一个条目且未压缩（本写码器全 STORE）
        entries.append(MiniZip.Entry(name: "mimetype", data: Data("application/epub+zip".utf8)))

        let container = """
        <?xml version="1.0" encoding="utf-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        entries.append(MiniZip.Entry(name: "META-INF/container.xml", data: Data(container.utf8)))

        // 章节文件
        for ch in chapters {
            entries.append(MiniZip.Entry(name: "OEBPS/" + ch.fileRef, data: Data(ch.xhtml.utf8)))
        }

        // 图片资源
        for asset in assets {
            entries.append(MiniZip.Entry(name: "OEBPS/" + asset.href, data: asset.data))
        }

        // nav.xhtml（EPUB 3 导航）
        var navItems = ""
        for ch in chapters {
            navItems += "      <li><a href=\"\(ch.fileRef)\">\(escapeXML(ch.title))</a></li>\n"
        }
        let nav = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN" lang="zh-CN">
        <head><title>目录</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
        <body>
          <nav epub:type="toc" id="toc">
            <h1>目录</h1>
            <ol>
        \(navItems)    </ol>
          </nav>
        </body>
        </html>
        """
        entries.append(MiniZip.Entry(name: "OEBPS/nav.xhtml", data: Data(nav.utf8)))

        // content.opf
        var manifest = ""
        var spine = ""
        for (i, ch) in chapters.enumerated() {
            let id = "chap\(i+1)"
            manifest += "    <item id=\"\(id)\" href=\"\(ch.fileRef)\" media-type=\"application/xhtml+xml\"/>\n"
            spine += "    <itemref idref=\"\(id)\"/>\n"
        }
        for (i, asset) in assets.enumerated() {
            // href 必须转义：章节里的 src 已经转义过了，这里以前漏掉，
            // 图片叫 `Tom & Jerry.png` 时 content.opf 就不是良构 XML，阅读器直接判「书损坏」。
            manifest += "    <item id=\"img\(i+1)\" href=\"\(escapeXML(asset.href))\" media-type=\"\(asset.mime)\"/>\n"
        }
        manifest += "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n"
        manifest += "    <item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>\n"
        spine += "    <itemref idref=\"nav\" linear=\"no\"/>\n"
        let opf = """
        <?xml version="1.0" encoding="utf-8"?>
        <package version="3.0" xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" xml:lang="zh-CN">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="bookid">urn:uuid:\(uuid)</dc:identifier>
            <dc:title>\(escapeXML(bookTitle))</dc:title>
            <dc:creator>墨写 MarkWrite</dc:creator>
            <dc:language>zh-CN</dc:language>
            <dc:date>\(date)</dc:date>
            <meta property="dcterms:modified">\(date)</meta>
          </metadata>
          <manifest>
        \(manifest)  </manifest>
          <spine>
        \(spine)  </spine>
        </package>
        """
        entries.append(MiniZip.Entry(name: "OEBPS/content.opf", data: Data(opf.utf8)))

        let css = """
        body { font-family: "PingFang SC", "Songti SC", serif; line-height: 1.7; margin: 1.2em; }
        h1.chapter-title { font-size: 1.5em; text-align: center; margin: 1.5em 0 1em; }
        h1, h2, h3 { font-weight: 600; }
        pre { background: #f4f4f4; padding: 0.6em; overflow-x: hidden; white-space: pre-wrap; word-break: break-all; font-size: 0.85em; }
        code { font-family: Menlo, monospace; font-size: 0.9em; }
        blockquote { border-left: 3px solid #bbb; margin-left: 0; padding-left: 0.9em; color: #555; }
        table { border-collapse: collapse; width: 100%; font-size: 0.92em; }
        th, td { border: 1px solid #ccc; padding: 0.35em 0.5em; }
        img { max-width: 100%; }
        .mw-math, .mw-math-block { font-family: "Times New Roman", serif; font-style: italic; }
        .mw-math-block { display: block; text-align: center; margin: 0.8em 0; white-space: pre-wrap; }
        """
        entries.append(MiniZip.Entry(name: "OEBPS/style.css", data: Data(css.utf8)))

        return MiniZip.archive(entries)
    }

    static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&apos;")
    }
}

// MARK: CLI 入口（MarkWrite --export-epub <workspace> <output.epub>）

func runEpubExportAndExit(root: String, output: String) -> Never {
    let rootURL = URL(fileURLWithPath: root)
    guard FileManager.default.fileExists(atPath: rootURL.path) else {
        FileHandle.standardError.write(Data("工作区不存在: \(root)\n".utf8))
        exit(2)
    }
    switch EpubExporter.export(root: rootURL, output: URL(fileURLWithPath: output)) {
    case .success(let report):
        // 这里以前打印的是整个 ExportReport 结构（改成值类型后字符串插值走默认反射，
        // 输出成了 `ExportReport(chapterCount: 12, truncated: false)`，脚本按 chapters= 取值就取不到了）
        let truncated = report.truncated ? " truncated=1" : ""
        print("EPUB-OK chapters=\(report.chapterCount)\(truncated) output=\(output)")
        exit(0)
    case .failure(let error):
        FileHandle.standardError.write(Data("EPUB-FAIL: \(error.localizedDescription)\n".utf8))
        exit(3)
    }
}
