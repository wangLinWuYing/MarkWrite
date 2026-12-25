import Foundation

// MARK: - 渲染 CLI（MarkWrite --render <file.md>：输出渲染后的 HTML 片段，供脚本与复核使用）

func runRenderAndExit(path: String) -> Never {
    // 与 App 内打开文件走同一套解码回退（BOM / UTF-16 / GB18030 …）：
    // 以前这里只认 UTF-8，同一份 GB18030 稿子在 App 里能开、用 --render 复核却报「无法读取」。
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let content = DocumentModel.decodeText(data) else {
        FileHandle.standardError.write(Data("无法读取文件: \(path)\n".utf8))
        exit(2)
    }
    print(MarkdownRenderer.render(content))
    exit(0)
}
