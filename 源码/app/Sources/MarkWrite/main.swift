import Foundation

let arguments = CommandLine.arguments

// 命令行自检模式：MarkWrite --selftest（无头运行，验证渲染引擎等核心逻辑）
if arguments.contains("--selftest") {
    runSelfTestAndExit()
}

// 渲染模式：MarkWrite --render <file.md>（打印渲染后的 HTML，供外部校验）
if let index = arguments.firstIndex(of: "--render"), index + 1 < arguments.count {
    runRenderAndExit(path: arguments[index + 1])
}

// 整书导出模式：MarkWrite --export-epub <workspace目录> <output.epub>（无头导出，供脚本与复核）
if let wi = arguments.firstIndex(of: "--export-epub"), wi + 2 < arguments.count {
    runEpubExportAndExit(root: arguments[wi + 1], output: arguments[wi + 2])
}

MarkWriteApp.main()
