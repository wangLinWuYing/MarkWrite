import AppKit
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

    struct Book {
        let chapters: [Chapter]
        let assets: [Asset]
        var warnings: [String] = []
    }

    struct ExportReport {
        let chapterCount: Int
        let warnings: [String]
    }

    enum EpubCoverTheme: String, CaseIterable, Identifiable {
        case porcelain
        case ink
        case lake
        case persimmon

        var id: String { rawValue }
        var title: String {
            switch self {
            case .porcelain: return "素瓷"
            case .ink: return "墨砚"
            case .lake: return "山湖"
            case .persimmon: return "暖柿"
            }
        }
    }

    static func export(root: URL, output: URL, bookTitle: String? = nil,
                       selection: [Source]? = nil,
                       coverTheme: EpubCoverTheme = .porcelain,
                       author: String = "") -> Result<ExportReport, Error> {
        do {
            let selected: [Source]
            var warnings: [String] = []
            if let selection {
                selected = selection
            } else {
                let list = try collectSources(root: root)
                for item in list where item.issue != nil || item.reference {
                    warnings.append("\(item.path) · \(item.issue ?? "参考资料未选入")")
                }
                selected = list.filter { $0.issue == nil && !$0.reference }
            }
            guard output.pathExtension.lowercased() == "epub" else {
                throw ExportError("输出文件名应以 .epub 结尾。")
            }
            try validate(selected)
            let book = try buildBook(sources: selected)
            let data = buildEpub(book: book, bookTitle: bookTitle ?? root.lastPathComponent, coverTheme: coverTheme, author: author)
            guard !data.isEmpty else { throw ExportError("超出 ZIP 格式的容量或条目上限，请分卷导出。") }
            try validate(selected)
            try data.write(to: output, options: .atomic)
            return .success(ExportReport(chapterCount: book.chapters.count, warnings: warnings + book.warnings))
        } catch { return .failure(error) }
    }

    static func buildBook(sources: [Source]) throws -> Book {
        var refByPath: [String: String] = [:]
        for (idx, source) in sources.enumerated() {
            refByPath[source.url.resolvingSymlinksInPath().path] = String(format: "text/chap-%03d.xhtml", idx + 1)
        }
        var warnings: [String] = []
        var chapters: [Chapter] = []
        var usedTitles = Set<String>()
        var assets: [String: Asset] = [:]
        var usedAssetHrefs = Set<String>()

        for source in sources {
            guard let fileRef = refByPath[source.url.resolvingSymlinksInPath().path] else { throw ExportError(source.path) }
            let text: String
            do { text = try readText(source.url) }
            catch { throw ExportError("\(source.path) · \(error.localizedDescription)") }
            let plan = (url: source.url, fileRef: fileRef, text: text, fallback: source.url.deletingPathExtension().lastPathComponent)
            let (title, body) = splitTitleAndBody(plan.text, fallback: plan.fallback)
            var unique = title
            var n = 2
            while usedTitles.contains(unique) { unique = "\(title) (\(n))"; n += 1 }
            usedTitles.insert(unique)

            // 跨章链接：[第二章](chap2.md) → 对应的 xhtml；图片 → OEBPS/images 内实体文件
            var html = rewriteChapterLinks(body, sourceDir: plan.url.deletingLastPathComponent(),
                                           refByPath: refByPath, currentRef: plan.fileRef)
            html = packImages(html, sourceDir: plan.url.deletingLastPathComponent(),
                              assets: &assets, usedHrefs: &usedAssetHrefs, warn: { warnings.append(source.path + " · " + $0) })
            chapters.append(Chapter(fileRef: plan.fileRef, title: unique,
                                    xhtml: chapterXHTML(title: unique, bodyHTML: html)))
        }
        return Book(chapters: chapters, assets: Array(assets.values), warnings: warnings)
    }

    private static let hrefRegex = try! NSRegularExpression(pattern: "href=\"([^\"#]+)(#[^\"]*)?\"")
    private static let imgSrcRegex = try! NSRegularExpression(pattern: "<img\\b[^>]*?\\ssrc=\"([^\"]+)\"")
    private static let srcLineAttrRegex = try! NSRegularExpression(pattern: " data-src-line=\"[^\"]*\"")
    private static let voidTagRegex = try! NSRegularExpression(pattern: "<(img|br|hr|input|source)(?=[\\s/>])((?:[^>\"]|\"[^\"]*\")*)>")
    private static let bareAmpRegex = try! NSRegularExpression(pattern: "&(?!(?:[a-zA-Z][a-zA-Z0-9]{1,31}|#\\d{1,7}|#[xX][0-9a-fA-F]{1,6});)")

    /// 跨章链接：Markdown 里指向工作区内另一篇文档的相对链接，改写为对应章节文件（单趟前向拼装，O(L)）
    private static func rewriteChapterLinks(_ html: String, sourceDir: URL,
                                            refByPath: [String: String], currentRef: String) -> String {
        guard !refByPath.isEmpty, html.contains("href=\"") else { return html }
        let ns = html as NSString
        let matches = hrefRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var out = ""
        out.reserveCapacity(html.count)
        var cursor = 0
        for m in matches {
            let raw = m.group(1, in: ns)
            if raw.contains("://") || raw.hasPrefix("mailto:") { continue }
            let unescaped = raw.replacingOccurrences(of: "&amp;", with: "&")
            let decoded = unescaped.removingPercentEncoding ?? unescaped
            let target = URL(fileURLWithPath: decoded, relativeTo: sourceDir).standardizedFileURL
            let anchor = m.group(2, in: ns)
            guard let ref = refByPath[target.resolvingSymlinksInPath().path] else { continue }
            let replacement: String
            if ref == currentRef {
                guard !anchor.isEmpty else { continue }
                replacement = "href=\"\(anchor)\""
            } else {
                replacement = "href=\"\(relativeHref(from: currentRef, to: ref))\(anchor)\""
            }
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += replacement
            cursor = m.range.location + m.range.length
        }
        guard cursor > 0 else { return html }
        out += ns.substring(from: cursor)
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

    /// 本地图片打包进 EPUB：读文件、按 PNG/JPEG/GIF/SVG/WebP 定 MIME，重名自动加序号（单趟 O(L)）
    private static func packImages(_ html: String, sourceDir: URL,
                                   assets: inout [String: Asset], usedHrefs: inout Set<String>, warn: (String) -> Void) -> String {
        guard html.contains("<img") else { return html }
        let ns = html as NSString
        let matches = imgSrcRegex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var out = ""
        out.reserveCapacity(html.count)
        var cursor = 0
        for m in matches {
            let raw = m.group(1, in: ns)
            let lower = raw.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") { continue }
            let unescaped = raw.replacingOccurrences(of: "&amp;", with: "&")
            let decoded = unescaped.removingPercentEncoding ?? unescaped
            let file: URL
            if decoded.hasPrefix("/") {
                file = URL(fileURLWithPath: decoded)
            } else if decoded.hasPrefix("~/") {
                file = URL(fileURLWithPath: NSString(string: decoded).expandingTildeInPath)
            } else {
                file = sourceDir.appendingPathComponent(decoded)
            }
            let ext = file.pathExtension.lowercased()
            guard DocumentModel.imageExts.contains(ext), let data = try? Data(contentsOf: file), !data.isEmpty else {
                warn("图片未打包：\(decoded)")
                continue
            }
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
            let key = file.resolvingSymlinksInPath().path
            let asset: Asset
            if let hit = assets[key] {
                asset = hit
            } else {
                let safeExt = ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                let fileExt = safeExt.isEmpty ? "png" : safeExt
                var seq = usedHrefs.count + 1
                var href = String(format: "images/img-%03d.%@", seq, fileExt)
                while usedHrefs.contains(href) {
                    seq += 1
                    href = String(format: "images/img-%03d.%@", seq, fileExt)
                }
                usedHrefs.insert(href)
                asset = Asset(href: href, data: data, mime: mime)
                assets[key] = asset
            }
            guard let srcRange = m.groupRange(1), srcRange.location >= cursor else { continue }
            out += ns.substring(with: NSRange(location: cursor, length: srcRange.location - cursor))
            out += "../" + escapeXML(asset.href)
            cursor = srcRange.location + srcRange.length
        }
        guard cursor > 0 else { return html }
        out += ns.substring(from: cursor)
        return out
    }

    /// 标题 = 文件内首个 H1/H2（含 # 前缀行）；正文 = 去掉标题行后的渲染结果
    static func splitTitleAndBody(_ text: String, fallback: String) -> (String, String) {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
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

    /// HTML → 可嵌入 EPUB 的 XHTML 片段：<img>/<br>/<hr> 等自闭合； data-src-line 属性去除（O(L)）
    static func sanitizeXHTML(_ html: String) -> String {
        var s = html
        if s.contains("data-src-line=") {
            let ns0 = s as NSString
            s = srcLineAttrRegex.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: ns0.length), withTemplate: "")
        }
        let ns = s as NSString
        let matches = voidTagRegex.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        out.reserveCapacity(s.count + matches.count)
        var cursor = 0
        for m in matches {
            let inner = m.group(2, in: ns)
            if inner.trimmingCharacters(in: .whitespaces).hasSuffix("/") { continue }
            let tag = m.group(1, in: ns)
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += "<\(tag)\(inner)/>"
            cursor = m.range.location + m.range.length
        }
        guard cursor > 0 else { return s }
        out += ns.substring(from: cursor)
        return out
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
        guard s.utf8.contains(0x26) else { return s }
        let ns = s as NSString
        let matches = bareAmpRegex.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        out.reserveCapacity(s.count + matches.count * 4)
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

    static func buildEpub(book: Book, bookTitle: String,
                          coverTheme: EpubCoverTheme = .porcelain,
                          author: String = "") -> Data {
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

        // 自动生成极简东方美学 EPUB 封面（四色矿物釉 + 书脊线 + 印章 + 可选作者署名）
        let coverData = generateCoverPNG(bookTitle: bookTitle, chapterCount: chapters.count, theme: coverTheme, author: author)
        if let coverData {
            entries.append(MiniZip.Entry(name: "OEBPS/cover.png", data: coverData))
            let coverXHTML = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN" lang="zh-CN">
            <head>
              <title>\(escapeXML(bookTitle))</title>
              <style>body{margin:0;padding:0;background:#F7F5F0;text-align:center;}img{max-width:100%;max-height:100vh;display:block;margin:0 auto;}</style>
            </head>
            <body><img src="cover.png" alt="\(escapeXML(bookTitle))"/></body>
            </html>
            """
            entries.append(MiniZip.Entry(name: "OEBPS/cover.xhtml", data: Data(coverXHTML.utf8)))
        }

        // content.opf
        var manifest = ""
        var spine = ""
        if coverData != nil {
            manifest += "    <item id=\"cover-img\" href=\"cover.png\" media-type=\"image/png\" properties=\"cover-image\"/>\n"
            manifest += "    <item id=\"cover\" href=\"cover.xhtml\" media-type=\"application/xhtml+xml\"/>\n"
            spine += "    <itemref idref=\"cover\"/>\n"
        }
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
            <dc:creator>\(escapeXML(author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "MarkWrite" : author.trimmingCharacters(in: .whitespacesAndNewlines)))</dc:creator>
            <dc:language>zh-CN</dc:language>
            <dc:date>\(date)</dc:date>
            <meta property="dcterms:modified">\(date)</meta>
            \(coverData != nil ? "<meta name=\"cover\" content=\"cover-img\"/>" : "")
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

    /// 纯原生绘制 1200×1600 极简东方美学电子书封面（素瓷 / 墨砚 / 山湖 / 暖柿四色矿物釉 + 装帧线 + 印章）
    static func generateCoverPNG(bookTitle: String, chapterCount: Int,
                                 theme: EpubCoverTheme = .porcelain,
                                 author: String = "") -> Data? {
        let width = 1200
        let height = 1600
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx

        let bg: NSColor
        let ink: NSColor
        let inkSecondary: NSColor
        let accent: NSColor
        let rule: NSColor
        switch theme {
        case .porcelain:
            bg = NSColor(calibratedRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
            ink = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 1)
            inkSecondary = NSColor(calibratedRed: 0.420, green: 0.431, blue: 0.455, alpha: 1)
            accent = NSColor(calibratedRed: 0.784, green: 0.235, blue: 0.180, alpha: 1)
            rule = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 0.12)
        case .ink:
            bg = NSColor(calibratedRed: 0.094, green: 0.102, blue: 0.118, alpha: 1)
            ink = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 1)
            inkSecondary = NSColor(calibratedRed: 0.671, green: 0.686, blue: 0.714, alpha: 1)
            accent = NSColor(calibratedRed: 0.855, green: 0.369, blue: 0.298, alpha: 1)
            rule = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 0.16)
        case .lake:
            bg = NSColor(calibratedRed: 0.933, green: 0.957, blue: 0.961, alpha: 1)
            ink = NSColor(calibratedRed: 0.110, green: 0.176, blue: 0.220, alpha: 1)
            inkSecondary = NSColor(calibratedRed: 0.329, green: 0.424, blue: 0.478, alpha: 1)
            accent = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 1)
            rule = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 0.16)
        case .persimmon:
            bg = NSColor(calibratedRed: 0.980, green: 0.949, blue: 0.925, alpha: 1)
            ink = NSColor(calibratedRed: 0.200, green: 0.122, blue: 0.094, alpha: 1)
            inkSecondary = NSColor(calibratedRed: 0.486, green: 0.341, blue: 0.286, alpha: 1)
            accent = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 1)
            rule = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 0.20)
        }

        bg.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        // 左侧传统线装书脊细线
        rule.setFill()
        NSRect(x: 118, y: 0, width: 2, height: height).fill()
        NSRect(x: 130, y: 0, width: 1, height: height).fill()

        // 封面内框
        let frame = NSBezierPath(rect: NSRect(x: 186, y: 120, width: 894, height: 1360))
        rule.setStroke()
        frame.lineWidth = 1.5
        frame.stroke()

        // 顶部细标记线
        accent.setFill()
        NSRect(x: 248, y: 1340, width: 72, height: 6).fill()

        // 书名排版
        let titleFont = NSFont(name: "Songti SC", size: 84) ?? NSFont.systemFont(ofSize: 76, weight: .semibold)
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineSpacing = 18
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: ink,
            .paragraphStyle: titlePara
        ]
        NSString(string: bookTitle).draw(
            in: NSRect(x: 248, y: 760, width: 760, height: 500),
            withAttributes: titleAttrs
        )

        let cleanAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanAuthor.isEmpty {
            let authorAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont(name: "Songti SC", size: 36) ?? NSFont.systemFont(ofSize: 34, weight: .medium),
                .foregroundColor: ink.withAlphaComponent(0.88)
            ]
            NSString(string: "\(cleanAuthor) 著").draw(
                in: NSRect(x: 248, y: 382, width: 680, height: 56),
                withAttributes: authorAttrs
            )
        }

        // 章节数说明
        let metaText = chapterCount > 0 ? "全书共 \(chapterCount) 章" : "电子书定稿"
        let metaAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .regular),
            .foregroundColor: inkSecondary
        ]
        NSString(string: metaText).draw(
            in: NSRect(x: 248, y: 310, width: 600, height: 50),
            withAttributes: metaAttrs
        )

        // 左下角矿物釉小印章（墨写）
        let sealRect = NSRect(x: 248, y: 190, width: 78, height: 78)
        let sealPath = NSBezierPath(roundedRect: sealRect, xRadius: 10, yRadius: 10)
        accent.setFill()
        sealPath.fill()
        let sealPara = NSMutableParagraphStyle()
        sealPara.alignment = .center
        let sealAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: "Songti SC", size: 30) ?? NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: sealPara
        ]
        NSString(string: "墨写").draw(in: NSRect(x: 248, y: 208, width: 78, height: 42), withAttributes: sealAttrs)

        return rep.representation(using: .png, properties: [:])
    }

    static func escapeXML(_ s: String) -> String {
        var needsEscape = false
        for b in s.utf8 {
            if b == 0x26 || b == 0x3C || b == 0x3E || b == 0x22 || b == 0x27 {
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
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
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
        for warning in report.warnings { FileHandle.standardError.write(Data("EPUB-WARN \(warning)\n".utf8)) }
        print("EPUB-OK chapters=\(report.chapterCount) output=\(output)")
        exit(0)
    case .failure(let error):
        FileHandle.standardError.write(Data("EPUB-FAIL: \(error.localizedDescription)\n".utf8))
        exit(3)
    }
}
