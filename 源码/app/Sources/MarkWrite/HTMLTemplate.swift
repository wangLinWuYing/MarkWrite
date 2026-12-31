import AppKit
import Foundation

// MARK: - 离线资源加载（KaTeX / Mermaid，来自 app Resources/mw-assets；缺失时优雅降级）

enum MwAssets {
    struct Assets {
        var katexCSS: String?
        var katexJS: String?
        var mermaidJS: String?
        var available: Bool { katexCSS != nil || katexJS != nil || mermaidJS != nil }
    }

    static let shared: Assets = load()

    private static func load() -> Assets {
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("mw-assets", isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/mw-assets", isDirectory: true))
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        candidates.append(exe.deletingLastPathComponent().appendingPathComponent("mw-assets", isDirectory: true))

        for dir in candidates {
            let css = read(dir.appendingPathComponent("katex.inlined.css"))
            let kjs = read(dir.appendingPathComponent("katex.min.js"))
            let mjs = read(dir.appendingPathComponent("mermaid.min.js"))
            if css != nil || kjs != nil || mjs != nil {
                return Assets(
                    katexCSS: css,
                    katexJS: kjs.map(sanitizeScript),
                    mermaidJS: mjs.map(sanitizeScript)
                )
            }
        }
        return Assets(katexCSS: nil, katexJS: nil, mermaidJS: nil)
    }

    private static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 内联到 <script> 前的安全处理：避免源码中的 "</script" 提前终止脚本块
    private static func sanitizeScript(_ s: String) -> String {
        s.replacingOccurrences(of: "</script", with: "<\\/script")
    }
}

// MARK: - 预览壳与导出模板（共享同一套阅读样式）

enum HTMLTemplate {

    /// 独立导出：完整、自包含的 HTML 文档（无脚本；公式与图表已由导出流水线处理为静态结果）
    static func exportDocument(title: String, body: String) -> String {
        var style = css
        if let katexCSS = MwAssets.shared.katexCSS {
            style += "\n" + katexCSS
        }
        return wrapPage(title: title, body: body, style: style, scripts: "")
    }

    /// 微信公众号排版配置（4 色矿物釉 + 可选段首缩进 2em + 外链转文末注 + 图片自动图注）
    struct WeChatStyleOptions {
        enum Glaze: String, CaseIterable, Identifiable {
            case vermilion  // 朱砂红
            case pine       // 松烟青
            case lake       // 山湖蓝
            case persimmon  // 暖柿橙

            var id: String { rawValue }
            var title: String {
                switch self {
                case .vermilion: return "素瓷朱砂"
                case .pine: return "松烟青"
                case .lake: return "山湖蓝"
                case .persimmon: return "暖柿橙"
                }
            }
            var hex: String {
                switch self {
                case .vermilion: return "#C83C2E"
                case .pine: return "#1E8C76"
                case .lake: return "#2B5B78"
                case .persimmon: return "#DF6B27"
                }
            }
        }

        var glaze: Glaze = .vermilion
        var indentFirstLine: Bool = false
        var convertExternalLinksToFootnotes: Bool = true
        var renderImageAltCaptions: Bool = true
    }

    /// 微信公众号 / 知乎富文本粘贴专用：所有核心排版样式全部内联到标签 style 属性，
    /// 避免公众号后台清空 <style> 导致排版失效。支持四色矿物釉、段首缩进、外链文末注与图片图注。
    static func wechatInlineHTML(from body: String, options: WeChatStyleOptions = .init()) -> String {
        let accent = options.glaze.hex
        let pIndent = options.indentFirstLine ? "text-indent:2em;" : ""

        var html = body

        // 1. 外部链接自动转为 [1] 上标并在文末生成「参考链接」（解决公众号外链不可点痛点）
        var refURLs: [String] = []
        if options.convertExternalLinksToFootnotes,
           let linkRegex = try? NSRegularExpression(pattern: #"<a\s+[^>]*href="((?:https?)://[^"]+)"[^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = html as NSString
            let matches = linkRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
            var rebuilt = ""
            var cursor = 0
            for m in matches {
                if m.range.location > cursor {
                    rebuilt += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                }
                let urlStr = ns.substring(with: m.range(at: 1))
                let inner = ns.substring(with: m.range(at: 2))
                let idx: Int
                if let existing = refURLs.firstIndex(of: urlStr) {
                    idx = existing + 1
                } else {
                    refURLs.append(urlStr)
                    idx = refURLs.count
                }
                rebuilt += "<span style=\"color:\(accent);border-bottom:1px dashed \(accent);\">\(inner)</span><sup style=\"color:\(accent);font-size:11px;margin-left:2px;\">[\(idx)]</sup>"
                cursor = m.range.location + m.range.length
            }
            if cursor < ns.length {
                rebuilt += ns.substring(from: cursor)
            }
            html = rebuilt
        }

        // 2. 图片 alt 文本自动渲染居中灰色图注
        if options.renderImageAltCaptions,
           let imgRegex = try? NSRegularExpression(pattern: #"<img([^>]*alt="([^"]+)"[^>]*)>"#, options: [.caseInsensitive]) {
            let range = NSRange(html.startIndex..., in: html)
            html = imgRegex.stringByReplacingMatches(
                in: html,
                range: range,
                withTemplate: "<figure style=\"margin:16px 0;text-align:center;\"><img$1><figcaption style=\"font-size:12.5px;color:#7E8087;margin-top:6px;\">$2</figcaption></figure>"
            )
        }

        let replacements: [(pattern: String, template: String)] = [
            ("<h1([^>]*)>", "<h1$1 style=\"font-size:22px;font-weight:700;color:#1B1C1E;line-height:1.4;margin:28px 0 14px;padding-bottom:8px;border-bottom:1px solid #E8E3D9;\">"),
            ("<h2([^>]*)>", "<h2$1 style=\"font-size:19px;font-weight:700;color:#1B1C1E;line-height:1.45;margin:26px 0 12px;padding-left:10px;border-left:3px solid \(accent);\">"),
            ("<h3([^>]*)>", "<h3$1 style=\"font-size:17px;font-weight:600;color:#2C2E33;line-height:1.5;margin:22px 0 10px;\">"),
            ("<p([^>]*)>", "<p$1 style=\"font-size:15.5px;color:#2C2E33;line-height:1.85;margin:0 0 16px;letter-spacing:0.02em;text-align:justify;\(pIndent)\">"),
            ("<blockquote([^>]*)>", "<blockquote$1 style=\"margin:18px 0;padding:12px 16px;background:#F7F5F0;border-left:3px solid \(accent);color:#52555B;border-radius:4px;\">"),
            ("<ul([^>]*)>", "<ul$1 style=\"margin:0 0 16px;padding-left:22px;color:#2C2E33;line-height:1.8;\">"),
            ("<ol([^>]*)>", "<ol$1 style=\"margin:0 0 16px;padding-left:22px;color:#2C2E33;line-height:1.8;\">"),
            ("<li([^>]*)>", "<li$1 style=\"margin:6px 0;font-size:15.5px;\">"),
            ("<strong([^>]*)>", "<strong$1 style=\"font-weight:700;color:#1B1C1E;\">"),
            ("<hr([^>]*)>", "<hr$1 style=\"border:none;border-top:1px solid #E4DFD5;margin:26px 0;\">"),
            ("<pre([^>]*)>", "<pre$1 style=\"background:#F5F2EB;padding:14px 16px;border-radius:8px;overflow-x:auto;font-size:13.5px;line-height:1.65;margin:16px 0;\">"),
            ("<code([^>]*)>", "<code$1 style=\"font-family:Menlo,Monaco,Consolas,monospace;font-size:13.5px;background:#F2EFE8;color:\(accent);padding:2px 5px;border-radius:4px;\">"),
            ("<img([^>]*)>", "<img$1 style=\"max-width:100%;height:auto;border-radius:6px;margin:14px auto;display:block;\">")
        ]

        for item in replacements {
            if let regex = try? NSRegularExpression(pattern: item.pattern, options: [.caseInsensitive]) {
                let range = NSRange(html.startIndex..., in: html)
                html = regex.stringByReplacingMatches(in: html, options: [], range: range, withTemplate: item.template)
            }
        }

        if !refURLs.isEmpty {
            let items = refURLs.enumerated().map {
                "<p style=\"font-size:12.5px;color:#6E7078;line-height:1.6;margin:4px 0;word-break:break-all;\">[\($0.offset + 1)] \($0.element)</p>"
            }.joined()
            html += "<section style=\"margin-top:28px;padding-top:14px;border-top:1px solid #E8E3D9;\"><p style=\"font-size:13px;font-weight:600;color:#5C5E64;margin:0 0 8px;\">参考链接</p>\(items)</section>"
        }

        return "<section style=\"font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Hiragino Sans GB','Microsoft YaHei',sans-serif;color:#2C2E33;line-height:1.85;\">\(html)</section>"
    }

    /// 小红书 / 朋友圈「素瓷长图文卡片」PNG 渲染器（1080px 宽，自适应正文高度，纯原生零依赖）
    static func renderShareCardPNG(title: String, markdown: String, author: String = "") -> Data? {
        let width: CGFloat = 1080
        let padX: CGFloat = 96
        let contentWidth = width - padX * 2

        // 将 Markdown 清洗为干净的阅读段落，去掉原始符号便于大众读者直接分享
        let cleanedBody = plainReadingText(from: markdown, stripTitle: title)
        let displayText = cleanedBody.isEmpty ? "（当前文稿暂无正文内容）" : cleanedBody

        let titleFont = NSFont(name: "Songti SC", size: 54) ?? NSFont.systemFont(ofSize: 48, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: 30, weight: .regular)
        let metaFont = NSFont.systemFont(ofSize: 22, weight: .medium)

        let titlePara = NSMutableParagraphStyle()
        titlePara.lineSpacing = 12
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 1),
            .paragraphStyle: titlePara
        ]

        let bodyPara = NSMutableParagraphStyle()
        bodyPara.lineSpacing = 16
        bodyPara.paragraphSpacing = 22
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: NSColor(calibratedRed: 0.180, green: 0.188, blue: 0.204, alpha: 1),
            .paragraphStyle: bodyPara
        ]

        let titleRect = NSString(string: title).boundingRect(
            with: NSSize(width: contentWidth, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: titleAttrs
        )
        let bodyRect = NSString(string: displayText).boundingRect(
            with: NSSize(width: contentWidth, height: 12000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: bodyAttrs
        )

        let topMargin: CGFloat = 112
        let titleH = ceil(titleRect.height)
        let bodyH = min(11500, ceil(bodyRect.height))
        let footerH: CGFloat = 170
        let totalHeight = max(1350, Int(ceil(topMargin + titleH + 64 + bodyH + footerH)))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width),
            pixelsHigh: totalHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: width, height: CGFloat(totalHeight))

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx

        let porcelain = NSColor(calibratedRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
        let cardBg = NSColor.white.withAlphaComponent(0.78)
        let vermilion = NSColor(calibratedRed: 0.784, green: 0.235, blue: 0.180, alpha: 1)
        let hairline = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 0.10)
        let muted = NSColor(calibratedRed: 0.43, green: 0.44, blue: 0.47, alpha: 1)

        porcelain.setFill()
        NSRect(x: 0, y: 0, width: width, height: CGFloat(totalHeight)).fill()

        let cardRect = NSRect(x: 44, y: 44, width: width - 88, height: CGFloat(totalHeight) - 88)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 24, yRadius: 24)
        cardBg.setFill()
        cardPath.fill()
        hairline.setStroke()
        cardPath.lineWidth = 1.5
        cardPath.stroke()

        // 顶部朱砂细饰线
        vermilion.setFill()
        NSRect(x: padX, y: CGFloat(totalHeight) - 88, width: 56, height: 5).fill()

        // 标题
        let titleY = CGFloat(totalHeight) - topMargin - titleH
        NSString(string: title).draw(in: NSRect(x: padX, y: titleY, width: contentWidth, height: titleH), withAttributes: titleAttrs)

        // 分隔细线
        let dividerY = titleY - 28
        hairline.setFill()
        NSRect(x: padX, y: dividerY, width: contentWidth, height: 1.5).fill()

        // 正文
        let bodyY = dividerY - 36 - bodyH
        NSString(string: displayText).draw(in: NSRect(x: padX, y: bodyY, width: contentWidth, height: bodyH), withAttributes: bodyAttrs)

        // 底部素序墨写印记
        let footerY: CGFloat = 78
        let sealRect = NSRect(x: padX, y: footerY, width: 46, height: 46)
        let sealPath = NSBezierPath(roundedRect: sealRect, xRadius: 8, yRadius: 8)
        vermilion.setFill()
        sealPath.fill()
        let sealPara = NSMutableParagraphStyle()
        sealPara.alignment = .center
        NSString(string: "墨").draw(
            in: NSRect(x: padX, y: footerY + 8, width: 46, height: 30),
            withAttributes: [
                .font: NSFont(name: "Songti SC", size: 24) ?? NSFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: sealPara
            ]
        )

        let wordCount = MarkdownRenderer.wordCount(markdown)
        let signature = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let brandText = signature.isEmpty ? "墨写 MarkWrite · 共 \(wordCount) 字" : "\(signature) · 共 \(wordCount) 字"
        NSString(string: brandText).draw(
            in: NSRect(x: padX + 60, y: footerY + 10, width: 640, height: 28),
            withAttributes: [.font: metaFont, .foregroundColor: muted]
        )

        return rep.representation(using: .png, properties: [:])
    }

    static func plainReadingText(from markdown: String, stripTitle: String) -> String {
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // 去掉 YAML front matter
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            if let endIdx = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                lines.removeSubrange(0...endIdx)
            }
        }
        var out: [String] = []
        var skippedFirstTitle = false
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { continue }
            if line.hasPrefix("#") {
                let heading = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !skippedFirstTitle && heading == stripTitle {
                    skippedFirstTitle = true
                    continue
                }
                line = "【\(heading)】"
            } else if line.hasPrefix("> ") {
                line = "「" + line.dropFirst(2) + "」"
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = "· " + line.dropFirst(2)
            }
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "~~", with: "")
                .replacingOccurrences(of: "`", with: "")
            out.append(line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 小红书标准 3:4（1080×1440）自动分页组图 PNG 导出：支持四色矿物釉主题、可选独立封面首图与自定义署名。
    static func renderXiaohongshuCarouselPNGs(
        title: String,
        markdown: String,
        theme: EpubExporter.EpubCoverTheme = .porcelain,
        includeCoverSlide: Bool = false,
        author: String = ""
    ) -> [Data] {
        let width: CGFloat = 1080
        let height: CGFloat = 1440
        let padX: CGFloat = 96
        let contentWidth = width - padX * 2

        let cleaned = plainReadingText(from: markdown, stripTitle: title)
        let rawParas = cleaned
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let paragraphs = rawParas.isEmpty ? ["（当前文稿暂无正文内容）"] : rawParas

        let porcelain: NSColor
        let cardBg: NSColor
        let inkColor: NSColor
        let bodyColor: NSColor
        let vermilion: NSColor
        let hairline: NSColor
        let muted: NSColor
        switch theme {
        case .porcelain:
            porcelain = NSColor(calibratedRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
            cardBg = NSColor.white.withAlphaComponent(0.82)
            inkColor = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 1)
            bodyColor = NSColor(calibratedRed: 0.180, green: 0.188, blue: 0.204, alpha: 1)
            vermilion = NSColor(calibratedRed: 0.784, green: 0.235, blue: 0.180, alpha: 1)
            hairline = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 0.10)
            muted = NSColor(calibratedRed: 0.43, green: 0.44, blue: 0.47, alpha: 1)
        case .ink:
            porcelain = NSColor(calibratedRed: 0.082, green: 0.090, blue: 0.106, alpha: 1)
            cardBg = NSColor(calibratedRed: 0.133, green: 0.145, blue: 0.165, alpha: 1)
            inkColor = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 1)
            bodyColor = NSColor(calibratedRed: 0.855, green: 0.851, blue: 0.835, alpha: 1)
            vermilion = NSColor(calibratedRed: 0.855, green: 0.369, blue: 0.298, alpha: 1)
            hairline = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 0.14)
            muted = NSColor(calibratedRed: 0.63, green: 0.65, blue: 0.69, alpha: 1)
        case .lake:
            porcelain = NSColor(calibratedRed: 0.922, green: 0.949, blue: 0.957, alpha: 1)
            cardBg = NSColor.white.withAlphaComponent(0.84)
            inkColor = NSColor(calibratedRed: 0.110, green: 0.176, blue: 0.220, alpha: 1)
            bodyColor = NSColor(calibratedRed: 0.192, green: 0.271, blue: 0.322, alpha: 1)
            vermilion = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 1)
            hairline = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 0.14)
            muted = NSColor(calibratedRed: 0.36, green: 0.45, blue: 0.51, alpha: 1)
        case .persimmon:
            porcelain = NSColor(calibratedRed: 0.980, green: 0.945, blue: 0.918, alpha: 1)
            cardBg = NSColor.white.withAlphaComponent(0.84)
            inkColor = NSColor(calibratedRed: 0.200, green: 0.122, blue: 0.094, alpha: 1)
            bodyColor = NSColor(calibratedRed: 0.294, green: 0.204, blue: 0.169, alpha: 1)
            vermilion = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 1)
            hairline = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 0.16)
            muted = NSColor(calibratedRed: 0.51, green: 0.37, blue: 0.31, alpha: 1)
        }

        let titleFont = NSFont(name: "Songti SC", size: 52) ?? NSFont.systemFont(ofSize: 46, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: 31, weight: .regular)
        let metaFont = NSFont.systemFont(ofSize: 22, weight: .medium)

        let titlePara = NSMutableParagraphStyle()
        titlePara.lineSpacing = 12
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: inkColor,
            .paragraphStyle: titlePara
        ]

        let bodyPara = NSMutableParagraphStyle()
        bodyPara.lineSpacing = 16
        bodyPara.paragraphSpacing = 22
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: bodyColor,
            .paragraphStyle: bodyPara
        ]

        let titleH = ceil(NSString(string: title).boundingRect(
            with: NSSize(width: contentWidth, height: 320),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: titleAttrs
        ).height)

        let firstPageBudget = height - (112 + titleH + 64) - 165
        let nextPageBudget = height - 180 - 165

        // 按实际测量高度切分页
        var pages: [[String]] = []
        var current: [String] = []
        var usedH: CGFloat = 0
        var budget = firstPageBudget

        for para in paragraphs {
            let paraH = ceil(NSString(string: para).boundingRect(
                with: NSSize(width: contentWidth, height: 4000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: bodyAttrs
            ).height) + 22
            if !current.isEmpty && usedH + paraH > budget {
                pages.append(current)
                current = [para]
                usedH = paraH
                budget = nextPageBudget
            } else {
                current.append(para)
                usedH += paraH
            }
        }
        if !current.isEmpty { pages.append(current) }

        let totalPages = pages.count + (includeCoverSlide ? 1 : 0)
        let wordCount = MarkdownRenderer.wordCount(markdown)
        let readingMins = max(1, (wordCount + 399) / 400)
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let footerBrand = trimmedAuthor.isEmpty ? "墨写 MarkWrite" : trimmedAuthor
        let sealChar = trimmedAuthor.isEmpty ? "墨" : String(trimmedAuthor.prefix(1))

        var results: [Data] = []

        if includeCoverSlide,
           let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width),
                pixelsHigh: Int(height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
           ) {
            rep.size = NSSize(width: width, height: height)
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                porcelain.setFill()
                NSRect(x: 0, y: 0, width: width, height: height).fill()

                let frameRect = NSRect(x: 56, y: 56, width: width - 112, height: height - 112)
                let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 28, yRadius: 28)
                cardBg.setFill()
                framePath.fill()
                hairline.setStroke()
                framePath.lineWidth = 2
                framePath.stroke()

                // 顶部朱砂印条 + 分类眉标
                vermilion.setFill()
                NSRect(x: padX, y: height - 156, width: 72, height: 6).fill()
                NSString(string: "\(footerBrand) · 精选长文").draw(
                    in: NSRect(x: padX, y: height - 210, width: contentWidth, height: 32),
                    withAttributes: [.font: metaFont, .foregroundColor: muted]
                )

                // 大号封面主标题
                let coverTitleFont = NSFont(name: "Songti SC", size: 74) ?? NSFont.systemFont(ofSize: 66, weight: .bold)
                let coverTitlePara = NSMutableParagraphStyle()
                coverTitlePara.lineSpacing = 18
                let coverTitleAttrs: [NSAttributedString.Key: Any] = [
                    .font: coverTitleFont,
                    .foregroundColor: inkColor,
                    .paragraphStyle: coverTitlePara
                ]
                NSString(string: title).draw(
                    in: NSRect(x: padX, y: height - 620, width: contentWidth, height: 340),
                    withAttributes: coverTitleAttrs
                )

                // 首段引语摘要
                let excerpt = String(paragraphs.first?.prefix(96) ?? "")
                if !excerpt.isEmpty {
                    let quoteRect = NSRect(x: padX, y: 310, width: contentWidth, height: 220)
                    vermilion.withAlphaComponent(0.65).setFill()
                    NSRect(x: padX, y: 330, width: 4, height: 168).fill()
                    NSString(string: excerpt).draw(
                        in: NSRect(x: quoteRect.minX + 26, y: quoteRect.minY, width: quoteRect.width - 26, height: quoteRect.height),
                        withAttributes: bodyAttrs
                    )
                }

                // 底部阅读时长 + 页数提示
                hairline.setFill()
                NSRect(x: padX, y: 170, width: contentWidth, height: 1.5).fill()
                NSString(string: "全文 \(wordCount) 字 · 约读 \(readingMins) 分钟 · 向右滑动阅读").draw(
                    in: NSRect(x: padX, y: 108, width: contentWidth - 140, height: 32),
                    withAttributes: [.font: metaFont, .foregroundColor: muted]
                )
                let pagePara = NSMutableParagraphStyle()
                pagePara.alignment = .right
                NSString(string: "1 / \(totalPages)").draw(
                    in: NSRect(x: width - padX - 140, y: 108, width: 140, height: 32),
                    withAttributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .medium),
                        .foregroundColor: muted,
                        .paragraphStyle: pagePara
                    ]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                results.append(png)
            }
        }

        let pageOffset = includeCoverSlide ? 1 : 0
        for (idx, pageParas) in pages.enumerated() {
            let displayIndex = idx + pageOffset
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width),
                pixelsHigh: Int(height),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { continue }
            rep.size = NSSize(width: width, height: height)

            NSGraphicsContext.saveGraphicsState()
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
                NSGraphicsContext.restoreGraphicsState()
                continue
            }
            NSGraphicsContext.current = ctx

            porcelain.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()

            let cardRect = NSRect(x: 44, y: 44, width: width - 88, height: height - 88)
            let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 24, yRadius: 24)
            cardBg.setFill()
            cardPath.fill()
            hairline.setStroke()
            cardPath.lineWidth = 1.5
            cardPath.stroke()

            let bodyText = pageParas.joined(separator: "\n")
            if idx == 0 && !includeCoverSlide {
                vermilion.setFill()
                NSRect(x: padX, y: height - 88, width: 56, height: 5).fill()
                let titleY = height - 112 - titleH
                NSString(string: title).draw(in: NSRect(x: padX, y: titleY, width: contentWidth, height: titleH), withAttributes: titleAttrs)
                let dividerY = titleY - 26
                hairline.setFill()
                NSRect(x: padX, y: dividerY, width: contentWidth, height: 1.5).fill()
                let bodyBoxH = dividerY - 34 - 140
                NSString(string: bodyText).draw(in: NSRect(x: padX, y: 140, width: contentWidth, height: max(100, bodyBoxH)), withAttributes: bodyAttrs)
            } else {
                NSString(string: title).draw(
                    in: NSRect(x: padX, y: height - 114, width: contentWidth, height: 32),
                    withAttributes: [.font: metaFont, .foregroundColor: muted]
                )
                hairline.setFill()
                NSRect(x: padX, y: height - 134, width: contentWidth, height: 1.5).fill()
                NSString(string: bodyText).draw(in: NSRect(x: padX, y: 140, width: contentWidth, height: height - 170 - 140), withAttributes: bodyAttrs)
            }

            // 底部落款与页码
            let footerY: CGFloat = 76
            if displayIndex == totalPages - 1 {
                let sealRect = NSRect(x: padX, y: footerY, width: 42, height: 42)
                let sealPath = NSBezierPath(roundedRect: sealRect, xRadius: 8, yRadius: 8)
                vermilion.setFill()
                sealPath.fill()
                let sealPara = NSMutableParagraphStyle()
                sealPara.alignment = .center
                NSString(string: sealChar).draw(
                    in: NSRect(x: padX, y: footerY + 7, width: 42, height: 28),
                    withAttributes: [
                        .font: NSFont(name: "Songti SC", size: 22) ?? NSFont.systemFont(ofSize: 20, weight: .bold),
                        .foregroundColor: NSColor.white,
                        .paragraphStyle: sealPara
                    ]
                )
                NSString(string: "\(footerBrand) · 共 \(wordCount) 字").draw(
                    in: NSRect(x: padX + 54, y: footerY + 8, width: 520, height: 26),
                    withAttributes: [.font: metaFont, .foregroundColor: muted]
                )
            } else {
                NSString(string: footerBrand).draw(
                    in: NSRect(x: padX, y: footerY + 8, width: 320, height: 26),
                    withAttributes: [.font: metaFont, .foregroundColor: muted]
                )
            }

            let pagePara = NSMutableParagraphStyle()
            pagePara.alignment = .right
            NSString(string: "\(displayIndex + 1) / \(totalPages)").draw(
                in: NSRect(x: width - padX - 180, y: footerY + 8, width: 180, height: 26),
                withAttributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .medium),
                    .foregroundColor: muted,
                    .paragraphStyle: pagePara
                ]
            )

            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                results.append(png)
            }
        }
        return results
    }

    /// 3:4 书页金句签 PNG 渲染器（1080×1440，选中一段文字或摘录自动生成精致书签卡）
    static func renderQuoteBookmarkPNG(
        quote: String,
        sourceTitle: String,
        author: String = "",
        theme: EpubExporter.EpubCoverTheme = .porcelain
    ) -> Data? {
        let width: CGFloat = 1080
        let height: CGFloat = 1440
        let padX: CGFloat = 112
        let contentWidth = width - padX * 2
        let trimmedQuote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuote.isEmpty else { return nil }

        let bg: NSColor
        let cardBg: NSColor
        let ink: NSColor
        let accent: NSColor
        let muted: NSColor
        let line: NSColor
        switch theme {
        case .porcelain:
            bg = NSColor(calibratedRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
            cardBg = NSColor.white.withAlphaComponent(0.90)
            ink = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 1)
            accent = NSColor(calibratedRed: 0.784, green: 0.235, blue: 0.180, alpha: 1)
            muted = NSColor(calibratedRed: 0.43, green: 0.44, blue: 0.47, alpha: 1)
            line = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 0.12)
        case .ink:
            bg = NSColor(calibratedRed: 0.082, green: 0.090, blue: 0.106, alpha: 1)
            cardBg = NSColor(calibratedRed: 0.133, green: 0.145, blue: 0.165, alpha: 1)
            ink = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 1)
            accent = NSColor(calibratedRed: 0.855, green: 0.369, blue: 0.298, alpha: 1)
            muted = NSColor(calibratedRed: 0.63, green: 0.65, blue: 0.69, alpha: 1)
            line = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 0.14)
        case .lake:
            bg = NSColor(calibratedRed: 0.922, green: 0.949, blue: 0.957, alpha: 1)
            cardBg = NSColor.white.withAlphaComponent(0.88)
            ink = NSColor(calibratedRed: 0.110, green: 0.176, blue: 0.220, alpha: 1)
            accent = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 1)
            muted = NSColor(calibratedRed: 0.36, green: 0.45, blue: 0.51, alpha: 1)
            line = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 0.16)
        case .persimmon:
            bg = NSColor(calibratedRed: 0.980, green: 0.945, blue: 0.918, alpha: 1)
            cardBg = NSColor.white.withAlphaComponent(0.88)
            ink = NSColor(calibratedRed: 0.200, green: 0.122, blue: 0.094, alpha: 1)
            accent = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 1)
            muted = NSColor(calibratedRed: 0.51, green: 0.37, blue: 0.31, alpha: 1)
            line = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 0.18)
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width),
            pixelsHigh: Int(height),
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

        bg.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let cardRect = NSRect(x: 68, y: 68, width: width - 136, height: height - 136)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 28, yRadius: 28)
        cardBg.setFill()
        cardPath.fill()
        line.setStroke()
        cardPath.lineWidth = 2
        cardPath.stroke()

        // 书签顶部引号装饰
        let markFont = NSFont(name: "Songti SC", size: 120) ?? NSFont.systemFont(ofSize: 110, weight: .bold)
        NSString(string: "“").draw(
            in: NSRect(x: padX - 10, y: height - 290, width: 140, height: 140),
            withAttributes: [.font: markFont, .foregroundColor: accent.withAlphaComponent(0.32)]
        )

        let quoteSize: CGFloat = trimmedQuote.count > 110 ? 34 : (trimmedQuote.count > 55 ? 40 : 48)
        let quoteFont = NSFont(name: "Songti SC", size: quoteSize) ?? NSFont.systemFont(ofSize: quoteSize, weight: .medium)
        let quotePara = NSMutableParagraphStyle()
        quotePara.lineSpacing = 22
        quotePara.paragraphSpacing = 20
        let quoteAttrs: [NSAttributedString.Key: Any] = [
            .font: quoteFont,
            .foregroundColor: ink,
            .paragraphStyle: quotePara
        ]
        let measuredH = min(760, ceil(NSString(string: trimmedQuote).boundingRect(
            with: NSSize(width: contentWidth, height: 760),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: quoteAttrs
        ).height))
        let quoteY = max(320, (height - measuredH) / 2 + 24)
        NSString(string: trimmedQuote).draw(
            in: NSRect(x: padX, y: quoteY, width: contentWidth, height: measuredH + 16),
            withAttributes: quoteAttrs
        )

        // 底部书名与署名印章
        line.setFill()
        NSRect(x: padX, y: 230, width: contentWidth, height: 1.5).fill()

        let metaFont = NSFont.systemFont(ofSize: 24, weight: .medium)
        let cleanTitle = sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let srcLabel = cleanTitle.isEmpty ? "摘录书签" : "——《\(cleanTitle)》"
        NSString(string: srcLabel).draw(
            in: NSRect(x: padX, y: 158, width: contentWidth - 80, height: 36),
            withAttributes: [.font: NSFont(name: "Songti SC", size: 28) ?? metaFont, .foregroundColor: ink]
        )

        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let byline = trimmedAuthor.isEmpty ? "墨写 MarkWrite" : trimmedAuthor
        NSString(string: byline).draw(
            in: NSRect(x: padX, y: 112, width: contentWidth - 80, height: 32),
            withAttributes: [.font: metaFont, .foregroundColor: muted]
        )

        let sealRect = NSRect(x: width - padX - 54, y: 120, width: 54, height: 54)
        let sealPath = NSBezierPath(roundedRect: sealRect, xRadius: 10, yRadius: 10)
        accent.setFill()
        sealPath.fill()
        let sealPara = NSMutableParagraphStyle()
        sealPara.alignment = .center
        let sealGlyph = trimmedAuthor.isEmpty ? "墨" : String(trimmedAuthor.prefix(1))
        NSString(string: sealGlyph).draw(
            in: NSRect(x: sealRect.minX, y: sealRect.minY + 11, width: 54, height: 34),
            withAttributes: [
                .font: NSFont(name: "Songti SC", size: 28) ?? NSFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: sealPara
            ]
        )

        return rep.representation(using: .png, properties: [:])
    }

    /// 完稿里程碑「精装藏书票 Ex Libris」PNG（1080×1440，记录书名、总字数、章节数、自选金句与可选素时专注刻痕）
    static func renderExLibrisMilestonePNG(
        bookTitle: String,
        totalWords: Int,
        chapterCount: Int,
        quote: String = "",
        author: String = "",
        theme: EpubExporter.EpubCoverTheme = .porcelain,
        focusEngraving: String = ""
    ) -> Data? {
        let width: CGFloat = 1080
        let height: CGFloat = 1440
        let padX: CGFloat = 120
        let contentWidth = width - padX * 2

        let bg: NSColor
        let ink: NSColor
        let accent: NSColor
        let muted: NSColor
        let border: NSColor
        switch theme {
        case .porcelain:
            bg = NSColor(calibratedRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
            ink = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 1)
            accent = NSColor(calibratedRed: 0.784, green: 0.235, blue: 0.180, alpha: 1)
            muted = NSColor(calibratedRed: 0.43, green: 0.44, blue: 0.47, alpha: 1)
            border = NSColor(calibratedRed: 0.106, green: 0.110, blue: 0.118, alpha: 0.22)
        case .ink:
            bg = NSColor(calibratedRed: 0.082, green: 0.090, blue: 0.106, alpha: 1)
            ink = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 1)
            accent = NSColor(calibratedRed: 0.855, green: 0.369, blue: 0.298, alpha: 1)
            muted = NSColor(calibratedRed: 0.63, green: 0.65, blue: 0.69, alpha: 1)
            border = NSColor(calibratedRed: 0.953, green: 0.945, blue: 0.922, alpha: 0.24)
        case .lake:
            bg = NSColor(calibratedRed: 0.922, green: 0.949, blue: 0.957, alpha: 1)
            ink = NSColor(calibratedRed: 0.110, green: 0.176, blue: 0.220, alpha: 1)
            accent = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 1)
            muted = NSColor(calibratedRed: 0.36, green: 0.45, blue: 0.51, alpha: 1)
            border = NSColor(calibratedRed: 0.169, green: 0.357, blue: 0.471, alpha: 0.25)
        case .persimmon:
            bg = NSColor(calibratedRed: 0.980, green: 0.945, blue: 0.918, alpha: 1)
            ink = NSColor(calibratedRed: 0.200, green: 0.122, blue: 0.094, alpha: 1)
            accent = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 1)
            muted = NSColor(calibratedRed: 0.51, green: 0.37, blue: 0.31, alpha: 1)
            border = NSColor(calibratedRed: 0.875, green: 0.420, blue: 0.153, alpha: 0.26)
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width),
            pixelsHigh: Int(height),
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

        bg.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        // 双线古典藏书票框
        border.setStroke()
        let outer = NSBezierPath(rect: NSRect(x: 64, y: 64, width: width - 128, height: height - 128))
        outer.lineWidth = 3
        outer.stroke()
        let inner = NSBezierPath(rect: NSRect(x: 82, y: 82, width: width - 164, height: height - 164))
        inner.lineWidth = 1.2
        inner.stroke()

        let centerPara = NSMutableParagraphStyle()
        centerPara.alignment = .center

        // EX LIBRIS 眉标
        NSString(string: "EX LIBRIS · 完 稿 藏 书 票").draw(
            in: NSRect(x: padX, y: height - 210, width: contentWidth, height: 34),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: accent,
                .paragraphStyle: centerPara
            ]
        )

        // 书名
        let titleFont = NSFont(name: "Songti SC", size: 68) ?? NSFont.systemFont(ofSize: 60, weight: .bold)
        let titlePara = NSMutableParagraphStyle()
        titlePara.alignment = .center
        titlePara.lineSpacing = 14
        let displayBook = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名手稿" : "《\(bookTitle)》"
        NSString(string: displayBook).draw(
            in: NSRect(x: padX, y: height - 490, width: contentWidth, height: 220),
            withAttributes: [.font: titleFont, .foregroundColor: ink, .paragraphStyle: titlePara]
        )

        // 大字数碑文
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 82, weight: .bold)
        let formattedWords = NumberFormatter.localizedString(from: NSNumber(value: max(0, totalWords)), number: .decimal)
        NSString(string: formattedWords).draw(
            in: NSRect(x: padX, y: 690, width: contentWidth, height: 100),
            withAttributes: [.font: numFont, .foregroundColor: accent, .paragraphStyle: centerPara]
        )
        let statCaption = chapterCount > 1 ? "总字数 · 共 \(chapterCount) 章节" : "总字数 · 本篇完稿纪念"
        NSString(string: statCaption).draw(
            in: NSRect(x: padX, y: 642, width: contentWidth, height: 36),
            withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: muted, .paragraphStyle: centerPara]
        )
        let cleanEngraving = focusEngraving.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanEngraving.isEmpty {
            NSString(string: cleanEngraving).draw(
                in: NSRect(x: padX, y: 602, width: contentWidth, height: 32),
                withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .medium), .foregroundColor: accent.withAlphaComponent(0.85), .paragraphStyle: centerPara]
            )
        }

        // 中线 + 可选书摘
        border.setFill()
        NSRect(x: width / 2 - 120, y: 580, width: 240, height: 1.5).fill()

        let trimmedQuote = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayQuote = trimmedQuote.isEmpty ? "落笔成章，字句皆有回音。" : trimmedQuote
        let qPara = NSMutableParagraphStyle()
        qPara.alignment = .center
        qPara.lineSpacing = 16
        NSString(string: displayQuote).draw(
            in: NSRect(x: padX + 24, y: 340, width: contentWidth - 48, height: 200),
            withAttributes: [
                .font: NSFont(name: "Songti SC", size: 30) ?? NSFont.systemFont(ofSize: 28, weight: .regular),
                .foregroundColor: ink.withAlphaComponent(0.86),
                .paragraphStyle: qPara
            ]
        )

        // 朱砂印章与日期
        let sealRect = NSRect(x: width / 2 - 34, y: 224, width: 68, height: 68)
        let sealPath = NSBezierPath(roundedRect: sealRect, xRadius: 12, yRadius: 12)
        accent.setFill()
        sealPath.fill()
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let sealChar = trimmedAuthor.isEmpty ? "墨" : String(trimmedAuthor.prefix(1))
        NSString(string: sealChar).draw(
            in: NSRect(x: sealRect.minX, y: sealRect.minY + 14, width: 68, height: 42),
            withAttributes: [
                .font: NSFont(name: "Songti SC", size: 34) ?? NSFont.systemFont(ofSize: 30, weight: .bold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: centerPara
            ]
        )

        let df = DateFormatter()
        df.dateFormat = "yyyy 年 MM 月 dd 日"
        let who = trimmedAuthor.isEmpty ? "墨写 MarkWrite" : trimmedAuthor
        NSString(string: "\(who) · \(df.string(from: Date()))").draw(
            in: NSRect(x: padX, y: 148, width: contentWidth, height: 32),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .medium),
                .foregroundColor: muted,
                .paragraphStyle: centerPara
            ]
        )

        return rep.representation(using: .png, properties: [:])
    }

    private static let cachedPreviewShell: String = {
        var style = css
        if let katexCSS = MwAssets.shared.katexCSS {
            style += "\n" + katexCSS
        }
        var scripts = ""
        if let katexJS = MwAssets.shared.katexJS {
            scripts += "<script>\n\(katexJS)\n</script>\n"
        }
        if let mermaidJS = MwAssets.shared.mermaidJS {
            scripts += "<script>\n\(mermaidJS)\n</script>\n"
        }
        scripts += "<script>\n" + runtimeJS + "\n</script>"
        return wrapPage(title: "预览", body: "", style: style, scripts: scripts, bodyClass: "mw-preview")
    }()

    /// 预览壳：空页面 + 内联运行时（含 KaTeX / Mermaid 资源），渲染结果通过 __mw.render 注入
    static func previewShell() -> String {
        cachedPreviewShell
    }

    private static func wrapPage(title: String, body: String, style: String, scripts: String,
                                 bodyClass: String = "") -> String {
        let safeTitle = MarkdownRenderer.escapeHTML(title)
        // 预览壳要带 mw-preview 类：空文档的占位提示只在预览里出现，导出件里不能印出来
        let classAttr = bodyClass.isEmpty ? "" : " class=\"\(bodyClass)\""
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="color-scheme" content="light dark">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(safeTitle)</title>
        <style>
        \(style)
        </style>
        </head>
        <body\(classAttr)>
        <main id="content" class="markdown-body">\(body)</main>
        \(scripts)
        </body>
        </html>
        """
    }

    // MARK: 运行时（渲染后处理：KaTeX / Mermaid；滚动同步；导出序列化）

    static let runtimeJS = #"""
    (function () {
      'use strict';
      var MW = {
        SYNC: true,
        _suppress: false,
        _suppressTimer: null,
        _lastLine: -1,
        _mermaidReady: false,
        _theme: 'auto',
        _lastHTML: null
      };

      MW.postprocess = function () {
        return new Promise(function (resolve) {
          try {
            if (window.katex) {
              var mathNodes = document.querySelectorAll('#content .mw-math, #content .mw-math-block');
              for (var i = 0; i < mathNodes.length; i++) {
                var node = mathNodes[i];
                if (node.dataset.mwRendered) continue;
                node.dataset.mwRendered = '1';
                var tex = node.getAttribute('data-tex') || '';
                var display = node.classList.contains('mw-math-display') || node.classList.contains('mw-math-block');
                try {
                  katex.render(tex, node, { displayMode: display, throwOnError: false });
                } catch (err) { }
              }
            }
          } catch (err) { }
          var allDiagrams = document.querySelectorAll('#content .mermaid');
          var diagrams = [];
          for (var dIdx = 0; dIdx < allDiagrams.length; dIdx++) {
            if (!allDiagrams[dIdx].dataset.mwRendered) {
              allDiagrams[dIdx].dataset.mwRendered = '1';
              diagrams.push(allDiagrams[dIdx]);
            }
          }
          if (window.mermaid && diagrams.length > 0) {
            try {
              if (typeof mermaid.initialize === 'function' && !MW._mermaidReady) {
                mermaid.initialize({
                  startOnLoad: false,
                  securityLevel: 'strict',
                  theme: MW._theme === 'dark' ? 'dark' : (MW._theme === 'light' ? 'default' : ((window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches) ? 'dark' : 'default'))
                });
                MW._mermaidReady = true;
              }
              var arr = Array.prototype.slice.call(diagrams);
              var p = null;
              if (typeof mermaid.run === 'function') {
                p = mermaid.run({ nodes: arr, suppressErrors: true });
              } else if (typeof mermaid.init === 'function') {
                p = mermaid.init(undefined, arr);
              }
              if (p && typeof p.then === 'function') {
                p.then(function () { resolve(); }, function () { resolve(); });
                return;
              }
            } catch (err) { }
          }
          resolve();
        });
      };

      MW.blockFor = function (line) {
        var anchors = MW.anchors();
        if (anchors.length === 0) return null;
        // 锚点按源码行号升序排列：二分找「最后一个 line <= 目标」的块。
        // 以前每次滚动事件都 querySelectorAll + 逐个 parseInt 线性扫一遍，
        // 长文（几千个段落/列表项）里拖动滚动条会明显掉帧。
        var lo = 0, hi = anchors.length - 1, best = -1;
        while (lo <= hi) {
          var mid = (lo + hi) >> 1;
          if (anchors[mid].line <= line) { best = mid; lo = mid + 1; } else { hi = mid - 1; }
        }
        if (best < 0) return anchors[0].el;
        return anchors[best].el;
      };

      // 锚点缓存：渲染后重建一次，滚动时只做二分 / 几何查询
      MW._anchors = null;
      MW._leafAnchors = null;
      MW.anchors = function () {
        if (MW._anchors) return MW._anchors;
        var nodes = document.querySelectorAll('#content [data-src-line]');
        var list = [];
        for (var i = 0; i < nodes.length; i++) {
          var l = parseInt(nodes[i].getAttribute('data-src-line'), 10);
          if (!isNaN(l)) list.push({ line: l, el: nodes[i] });
        }
        list.sort(function (a, b) { return a.line - b.line; });
        MW._anchors = list;
        return list;
      };

      // 仅含叶级锚点：O(N) 栈过滤（替代 O(N²) 逐节点 querySelector）
      MW.leafAnchors = function () {
        if (MW._leafAnchors) return MW._leafAnchors;
        var all = MW.anchors();
        var leaves = [];
        for (var i = 0; i < all.length; i++) {
          var el = all[i].el;
          var next = (i + 1 < all.length) ? all[i + 1].el : null;
          if (next && el.contains(next)) continue;
          leaves.push(all[i]);
        }
        MW._leafAnchors = leaves.length ? leaves : all;
        return MW._leafAnchors;
      };

      MW.scrollToLine = function (line) {
        if (!MW.SYNC) return;
        var el = MW.blockFor(line);
        if (!el) return;
        MW._lastLine = line;
        MW.suppressScroll(150);
        var top = el.getBoundingClientRect().top + window.scrollY - 10;
        window.scrollTo(0, Math.max(0, top));
      };

      MW.lineAtTop = function () {
        var anchors = MW.leafAnchors();
        var probe = 12;
        // 出现在视口顶部的块必定是连续的几段：从中间二分找到第一个 bottom > probe 的锚点起点，
        // 再往回退一点兜住高度为 0 的块（例如空的 <p>）。
        var lo = 0, hi = anchors.length - 1, found = -1;
        while (lo <= hi) {
          var mid = (lo + hi) >> 1;
          var r = anchors[mid].el.getBoundingClientRect();
          if (r.bottom > probe) { found = mid; hi = mid - 1; } else { lo = mid + 1; }
        }
        if (found < 0) return anchors.length ? anchors[anchors.length - 1].line : -1;
        // 往回收：同一源码行可能对应多个块（列表项、引用内段落），取最靠前的那个
        var i = found;
        while (i > 0 && anchors[i - 1].el.getBoundingClientRect().bottom > probe &&
               anchors[i - 1].line === anchors[found].line) { i -= 1; }
        return anchors[i].line;
      };

      MW.onScroll = function () {
        if (!MW.SYNC || MW._suppress) return;
        var line = MW.lineAtTop();
        if (line < 0 || line === MW._lastLine) return;
        MW._lastLine = line;
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mwSync) {
            window.webkit.messageHandlers.mwSync.postMessage({ line: line });
          }
        } catch (err) { }
      };

      MW.copyText = function (text) {
        var ok = false;
        try {
          var ta = document.createElement('textarea');
          ta.value = text;
          ta.style.position = 'fixed';
          ta.style.opacity = '0';
          document.body.appendChild(ta);
          ta.select();
          ok = document.execCommand('copy');
          ta.remove();
        } catch (err) { ok = false; }
        return ok;
      };

      MW.enhance = function () {
        try {
          var pres = document.querySelectorAll('#content pre');
          for (var i = 0; i < pres.length; i++) {
            var pre = pres[i];
            if (pre.querySelector('.mw-copy')) continue;
            pre.style.position = 'relative';
            var btn = document.createElement('button');
            btn.className = 'mw-copy';
            btn.type = 'button';
            btn.textContent = '复制';
            btn.addEventListener('click', function (ev) {
              ev.stopPropagation();
              var preEl = ev.target.closest('pre');
              var codeEl = preEl ? preEl.querySelector('code') : null;
              // textContent / innerText 都会把按钮自己的「复制」算进代码：克隆一份、摘掉按钮再取文本
              var text = '';
              if (codeEl) {
                text = codeEl.textContent || '';
              } else if (preEl) {
                var clone = preEl.cloneNode(true);
                var btnInClone = clone.querySelector('.mw-copy');
                if (btnInClone) btnInClone.remove();
                text = clone.textContent || '';
              }
              var ok = MW.copyText(text || '');
              ev.target.textContent = ok ? '已复制' : '复制失败';
              setTimeout(function () { ev.target.textContent = '复制'; }, 1200);
            });
            pre.appendChild(btn);
          }
        } catch (err) { }
        try {
          // 正文里的链接：<a href> 分三种，只有中间那种以前是完全没反应的。
          //   • `https://…` → navigationDelegate 送给系统浏览器；
          //   • `#小节`   → 页内跳转（标题现在有 id 了）；
          //   • `第二章.md` / `图/流程.png` / `../附录.md` → 相对路径。WebKit 拿
          //     about:blank 当基址，解析出来什么都不是，navigationDelegate 又只认
          //     带协议的 URL，于是点下去既不跳转也不报错 —— 章与章之间的链接全废。
          //     这类 href 原样交给原生侧：按当前文档目录解析，能在墨写里打开就打开，
          //     是图片 / PDF 就交给系统。
          var links = document.querySelectorAll('#content a[href]');
          for (var k = 0; k < links.length; k++) {
            if (links[k].dataset.mwLink) continue;
            links[k].dataset.mwLink = '1';
            links[k].addEventListener('click', function (ev) {
              // 链接已经自己占用了这次点击，别再让正文的「点哪跳哪」把光标拽走
              ev.stopPropagation();
              var href = (this.getAttribute('href') || '').trim();
              if (!href) return;
              // 页内锚点与带协议的一律交给 navigationDelegate（它知道该怎么开）。
              // 只有「没有协议」的相对路径才需要回到原生侧解析。
              if (href.charAt(0) === '#' || /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(href)) return;
              ev.preventDefault();
              try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mwSync) {
                  window.webkit.messageHandlers.mwSync.postMessage({ linkHref: href });
                }
              } catch (err) { }
            });
          }
        } catch (err) { }
        try {
          var imgs = document.querySelectorAll('#content img');
          for (var j = 0; j < imgs.length; j++) {
            if (imgs[j].dataset.mwLightbox) continue;
            imgs[j].dataset.mwLightbox = '1';
            imgs[j].style.cursor = 'zoom-in';
            imgs[j].addEventListener('click', function (ev) {
              // 图片外面还套着链接（`[![封面](cover.png)](第一章.md)` 这种写法很常见）：
              // 这次点击的意思是要跳转，不是要放大，交给 <a> 上的监听处理。
              if (ev.target.closest && ev.target.closest('a')) return;
              // 必须挡住冒泡：正文上挂着一个「点到哪一块就把编辑器跳到哪一行」的监听，
              // 复制按钮早就做了这件事，图片没有 —— 点开大图的同时编辑器光标和滚动位置
              // 一起被拽到图片所在的段落，关掉蒙层还停在那儿，像是「看一眼图稿子就跑了」。
              ev.stopPropagation();
              var overlay = document.createElement('div');
              overlay.className = 'mw-lightbox';
              var big = document.createElement('img');
              big.src = ev.target.src;
              overlay.appendChild(big);
              overlay.addEventListener('click', function () { overlay.remove(); });
              document.body.appendChild(overlay);
            });
          }
        } catch (err) { }
      };

      // 在接下来的 ms 毫秒里把「滚动」当成程序自己造成的，不要回传给编辑器。
      // 计时器是共享的一个：后一次设置必须覆盖前一次的剩余时间，否则先设的短计时器
      // 会提前把 _suppress 关掉（渲染后的滚动恢复正好落在这个空档里）。
      MW.suppressScroll = function (ms) {
        MW._suppress = true;
        if (MW._suppressTimer) clearTimeout(MW._suppressTimer);
        MW._suppressTimer = setTimeout(function () { MW._suppress = false; }, ms);
      };

      MW.morphChildren = function (el, html) {
        if (!el.firstChild || !html) {
          el.innerHTML = html;
          return;
        }
        var tmp = document.createElement('div');
        tmp.innerHTML = html;
        var newNodes = Array.prototype.slice.call(tmp.childNodes);
        var oldNodes = Array.prototype.slice.call(el.childNodes);
        var common = Math.min(oldNodes.length, newNodes.length);
        var prefix = 0;
        while (prefix < common) {
          var o = oldNodes[prefix], n = newNodes[prefix];
          if (o.nodeType === n.nodeType &&
              ((o.nodeType === 1 && o.dataset && o.dataset.mwRaw === n.outerHTML) ||
               (o.nodeType === 3 && o.nodeValue === n.nodeValue))) {
            prefix += 1;
          } else {
            break;
          }
        }
        var oldEnd = oldNodes.length - 1;
        var newEnd = newNodes.length - 1;
        while (oldEnd >= prefix && newEnd >= prefix) {
          var o2 = oldNodes[oldEnd], n2 = newNodes[newEnd];
          if (o2.nodeType === n2.nodeType &&
              ((o2.nodeType === 1 && o2.dataset && o2.dataset.mwRaw === n2.outerHTML) ||
               (o2.nodeType === 3 && o2.nodeValue === n2.nodeValue))) {
            oldEnd -= 1;
            newEnd -= 1;
          } else {
            break;
          }
        }
        var anchor = (oldEnd + 1 < oldNodes.length) ? oldNodes[oldEnd + 1] : null;
        for (var r = prefix; r <= oldEnd; r++) {
          el.removeChild(oldNodes[r]);
        }
        for (var a = prefix; a <= newEnd; a++) {
          var ins = newNodes[a];
          if (ins.nodeType === 1) ins.dataset.mwRaw = ins.outerHTML;
          el.insertBefore(ins, anchor);
        }
      };

      MW.render = function (html) {
        var el = document.getElementById('content');
        if (!el) return;
        MW._lastHTML = html;
        var max = document.documentElement.scrollHeight - window.innerHeight;
        var ratio = (max > 8) ? (window.scrollY / max) : 0;
        MW.suppressScroll(180);
        MW.morphChildren(el, html);
        if (el.children.length > 0 && !el.children[0].dataset.mwRaw) {
          for (var c = 0; c < el.children.length; c++) {
            if (!el.children[c].dataset.mwRaw) el.children[c].dataset.mwRaw = el.children[c].outerHTML;
          }
        }
        MW._anchors = null;
        MW._leafAnchors = null;
        MW.enhance();
        MW.postprocess().then(function () {
          MW._anchors = null;
          MW._leafAnchors = null;
          var max2 = document.documentElement.scrollHeight - window.innerHeight;
          if (max2 > 8) {
            MW.suppressScroll(200);
            window.scrollTo(0, Math.min(max2, Math.max(0, ratio * max2)));
          }
        }, function () { });
      };

      MW.setZoom = function (z) {
        document.documentElement.style.setProperty('--mw-zoom', z);
      };

      MW.setSync = function (on) {
        MW.SYNC = !!on;
      };

      MW.setTheme = function (t) {
        var next = t || 'auto';
        var changed = next !== MW._theme;
        MW._theme = next;
        document.body.setAttribute('data-mw-theme', MW._theme);
        // 只有页面里真有图表时才重渲染：以前 window.mermaid 存在就整篇重排，
        // 切一次深浅色，每个窗口都全文重建 + KaTeX 重排一遍，几万字的稿子会明显顿一下。
        if (changed && MW._lastHTML && window.mermaid &&
            document.querySelector('#content .mermaid')) {
          // Mermaid 已渲染的图不会自动换肤：清空内容并整体重渲染一次
          MW._mermaidReady = false;
          var contentEl = document.getElementById('content');
          if (contentEl) contentEl.innerHTML = '';
          MW.render(MW._lastHTML);
        }
      };

      // 公式排版完成要等 KaTeX 的字体真的 ready：字体晚到时公式宽度会变，
      // 导出 PDF 会按旧宽度排版，出现公式溢出或被截断。
      MW.whenMathReady = function () {
        try {
          if (document.fonts && document.fonts.ready && typeof document.fonts.ready.then === 'function') {
            return document.fonts.ready;
          }
        } catch (err) { }
        return Promise.resolve();
      };

      MW.whenImagesReady = function () {
        var imgs = Array.prototype.slice.call(document.querySelectorAll('#content img'));
        if (!imgs.length) return Promise.resolve();
        var waitAll = Promise.all(imgs.map(function (img) {
          if (img.complete) {
            return (typeof img.decode === 'function') ? img.decode().catch(function () { }) : Promise.resolve();
          }
          return new Promise(function (resolve) {
            img.addEventListener('load', resolve, { once: true });
            img.addEventListener('error', resolve, { once: true });
          });
        }));
        var timeout = new Promise(function (resolve) { setTimeout(resolve, 6000); });
        return Promise.race([waitAll, timeout]);
      };

      // 「渲染完了」与「渲染结果非空」必须分开记：以前只看结果是否为空串，
      // 空文档（或只剩 front matter 的文档）正文本来就是空的，轮询会一直等到超时，
      // 用户点一次导出要干等半分钟，还收到一句不成立的「渲染超时」。
      MW.renderForExport = function (html) {
        window.__mwExportResult = null;
        window.__mwExportDone = false;
        var el = document.getElementById('content');
        if (!el) { window.__mwExportDone = true; window.__mwExportResult = ''; return; }
        el.innerHTML = html;
        MW.postprocess().then(function () {
          return Promise.all([MW.whenMathReady(), MW.whenImagesReady()]);
        }).then(function () {
          window.__mwExportDone = true;
          window.__mwExportResult = el.innerHTML;
        }, function () {
          window.__mwExportDone = true;
          window.__mwExportResult = el.innerHTML;
        });
      };

      MW.exportBody = function () {
        var el = document.getElementById('content');
        return el ? el.innerHTML : '';
      };

      window.__mw = MW;
      window.addEventListener('scroll', function () { MW.onScroll(); }, { passive: true });
      var contentEl = document.getElementById('content');
      if (contentEl) {
        contentEl.addEventListener('click', function (e) {
          var el = e.target;
          while (el && el !== document.body) {
            if (el.getAttribute && el.getAttribute('data-src-line')) {
              try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mwSync) {
                  window.webkit.messageHandlers.mwSync.postMessage({ clickLine: parseInt(el.getAttribute('data-src-line'), 10) });
                }
              } catch (err) { }
              return;
            }
            el = el.parentElement;
          }
        });
      }
    })();
    """#

    // MARK: 样式（浅色/深色自动切换）

    static let css = """
    :root {
      --mw-zoom: 1;
      --mw-bg: #ffffff;
      --mw-fg: #1f2328;
      --mw-muted: #59636e;
      --mw-border: #d1d9e0;
      --mw-soft: #f6f8fa;
      --mw-link: #0969da;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --mw-bg: #0d1117;
        --mw-fg: #e6edf3;
        --mw-muted: #9198a1;
        --mw-border: #3d444d;
        --mw-soft: #151b23;
        --mw-link: #4493f8;
      }
    }
    /* 主题强制覆盖（跟随系统时不设置，走上面的媒体查询） */
    body[data-mw-theme="dark"] {
      --mw-bg: #0d1117;
      --mw-fg: #e6edf3;
      --mw-muted: #9198a1;
      --mw-border: #3d444d;
      --mw-soft: #151b23;
      --mw-link: #4493f8;
    }
    body[data-mw-theme="light"] {
      --mw-bg: #ffffff;
      --mw-fg: #1f2328;
      --mw-muted: #59636e;
      --mw-border: #d1d9e0;
      --mw-soft: #f6f8fa;
      --mw-link: #0969da;
    }
    * { box-sizing: border-box; }
    html { -webkit-text-size-adjust: 100%; }
    body {
      margin: 0;
      background: var(--mw-bg);
      color: var(--mw-fg);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", Arial, sans-serif;
      font-size: calc(15px * var(--mw-zoom));
      line-height: 1.75;
      overflow-wrap: break-word;
    }
    .markdown-body { max-width: 820px; margin: 0 auto; padding: 28px 34px 88px; }
    .markdown-body > :first-child { margin-top: 0; }
    h1, h2, h3, h4, h5, h6 { margin: 1.6em 0 0.6em; line-height: 1.35; font-weight: 600; }
    h1 { font-size: 1.9em; padding-bottom: 0.3em; border-bottom: 1px solid var(--mw-border); }
    h2 { font-size: 1.5em; padding-bottom: 0.3em; border-bottom: 1px solid var(--mw-border); }
    h3 { font-size: 1.25em; }
    h4 { font-size: 1.1em; }
    h5 { font-size: 1em; }
    h6 { font-size: 0.95em; color: var(--mw-muted); }
    p { margin: 0.8em 0; }
    a { color: var(--mw-link); text-decoration: none; }
    a:hover { text-decoration: underline; }
    strong { font-weight: 650; }
    del { color: var(--mw-muted); }
    blockquote { margin: 0.9em 0; padding: 0.2em 1em; color: var(--mw-muted); border-left: 0.25em solid var(--mw-border); }
    blockquote > :first-child { margin-top: 0.4em; }
    blockquote > :last-child { margin-bottom: 0.4em; }
    ul, ol { padding-left: 1.7em; margin: 0.7em 0; }
    li { margin: 0.25em 0; }
    li > ul, li > ol { margin: 0.3em 0; }
    li.task { list-style: none; margin-left: -1.45em; }
    li.task input { margin-right: 0.55em; transform: translateY(1px); }
    code {
      font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, Consolas, monospace;
      font-size: 0.88em;
      background: var(--mw-soft);
      padding: 0.15em 0.4em;
      border-radius: 5px;
    }
    pre {
      background: var(--mw-soft);
      border: 1px solid var(--mw-border);
      border-radius: 8px;
      padding: 14px 16px;
      overflow-x: auto;
      margin: 0.9em 0;
    }
    pre code { background: transparent; padding: 0; font-size: 0.86em; line-height: 1.65; }
    table { border-collapse: collapse; margin: 0.9em 0; display: block; overflow-x: auto; max-width: 100%; }
    th, td { border: 1px solid var(--mw-border); padding: 6px 13px; }
    th { background: var(--mw-soft); font-weight: 600; }
    tr:nth-child(2n) td { background: var(--mw-soft); }
    hr { border: 0; border-top: 1px solid var(--mw-border); margin: 1.5em 0; }
    img { max-width: 100%; border-radius: 8px; }
    /* 只给预览壳：导出空文档时这句界面提示不能印进成品 */
    body.mw-preview #content:empty::before { content: "在左侧输入 Markdown，右侧会实时预览。"; color: var(--mw-muted); }
    /* v2：数学 / 图表 / 脚注 */
    .mw-math { font-size: 1.05em; }
    .mw-math-block, .mw-math-display { display: block; text-align: center; margin: 1em 0; overflow-x: auto; overflow-y: hidden; }
    pre { position: relative; }
    .mermaid { display: flex; justify-content: center; margin: 1.1em 0; overflow-x: auto; }
    .mw-copy {
      position: absolute; top: 8px; right: 8px;
      font-size: 11px; font-family: -apple-system, "PingFang SC", system-ui, sans-serif;
      color: var(--mw-muted); background: var(--mw-bg);
      border: 1px solid var(--mw-border); border-radius: 4px;
      padding: 2px 8px; cursor: pointer; opacity: 0;
      transition: opacity 0.15s;
    }
    pre:hover .mw-copy { opacity: 1; }
    .mw-lightbox {
      position: fixed; left: 0; top: 0; right: 0; bottom: 0;
      background: rgba(0, 0, 0, 0.78);
      display: flex; align-items: center; justify-content: center;
      z-index: 999; cursor: zoom-out;
    }
    .mw-lightbox img { max-width: 92%; max-height: 92%; border-radius: 6px; }
    .mermaid svg { max-width: 100%; height: auto; }
    sup.footnote-ref { font-size: 0.72em; }
    sup.footnote-ref a { text-decoration: none; padding: 0 2px; }
    section.footnotes { margin-top: 2.4em; font-size: 0.92em; color: var(--mw-muted); }
    section.footnotes ol { padding-left: 1.6em; }
    section.footnotes li { margin: 0.35em 0; }
    .footnote-back { text-decoration: none; margin-left: 0.35em; }
    /* 同一脚注被引用多次时，文末会有一排小回链（↩1 ↩2 …），别让它们把行撑开 */
    .footnote-back + .footnote-back { margin-left: 0.15em; font-size: 0.85em; }
    .katex { font-size: 1.06em; }
    /* 打印（⌘P）：预览里的交互件与缩放不能带到纸上 */
    @media print {
      /* 预览缩放是屏幕偏好；纸上按 1.0 排，否则调到 180% 的人打出来全是换行 */
      body { font-size: 15px; background: #fff !important; color: #000 !important; }
      .markdown-body { max-width: none; padding: 0; }
      /* 代码块的「复制」按钮、点开的大图蒙层都不该出现在纸面上 */
      .mw-copy, .mw-lightbox { display: none !important; }
      /* 长代码块 / 表格 / 图不要被页边界切断，整块挪到下一页 */
      pre, table, .mermaid, blockquote { break-inside: avoid; page-break-inside: avoid; }
      h1, h2, h3, h4 { break-after: avoid; page-break-after: avoid; }
      /* 纸面上的链接看不出下划线，至少别把颜色印成浅蓝一片看不清 */
      a { color: #000; text-decoration: underline; }
      /* 屏幕上是横向滚动的，纸上滚不了：让它按纸宽折行。
         表格还必须把 display:block 改回 table，否则列宽全靠内容撑，
         宽表会被挤成一列一列的碎字 */
      pre, table, .mw-math-block, .mermaid { overflow: visible; }
      table { display: table; }
      /* 代码块用 pre-wrap 折行（pre 默认不折行，长行直接被裁掉右半边） */
      pre { white-space: pre-wrap; overflow-wrap: anywhere; }
      img { max-width: 100%; }
    }
    """
}
