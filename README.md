# MarkWrite

**中文** | [English](README_EN.md)

[![macOS CI](https://github.com/wangLinWuYing/MarkWrite/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/wangLinWuYing/MarkWrite/actions/workflows/ci.yml)
![macOS 13.0+](https://img.shields.io/badge/macOS-13.0+-000000?logo=apple&logoColor=white)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138?logo=swift&logoColor=white)
![Zero Dependencies](https://img.shields.io/badge/Dependencies-0-2ea44f)
![MIT License](https://img.shields.io/badge/License-MIT-blue)
[![Latest Release](https://img.shields.io/github/v/release/wangLinWuYing/MarkWrite?label=Release)](https://github.com/wangLinWuYing/MarkWrite/releases/latest)

**一款为中文长篇写作与自媒体出版设计的 macOS 原生写作台（已真实完本 25 万字长篇实战检验）。**

把一本书、论文或专栏放在一个普通本地文件夹里，每章写成一份 Markdown。墨写提供暖白素瓷稿纸、宋体/苹方切换、人物/设定/灵感资料卡、零 Git 章节时光机、中文成稿体检与一键修复、离线中文语音听稿、四色釉公众号一键排版（外链自动转 `[1]` 文末注 + 图片居中图注）、小红书 3:4 组图 / 书页金句签 / 完稿藏书票，以及一键打包四色封面 EPUB 电子书。

[安装与构建](#安装与构建) · [试写一本书](#试写一本书) · [隐私白皮书](PRIVACY.md) · [素序 1+4 官网](https://wanglinwuying.github.io/SuSuite/)

![墨写打开《潮汐邮局》工作区，左侧按卷列出章节，中间编辑 Markdown，右侧实时显示引文和潮汐表](docs/images/workspace.png)

## 写作、校对与多端出稿（v4.8.0）

- **舒适中文写作**：轻排版工具栏免背语法，支持素瓷宣纸暖底色 `#F7F5F0` 与宋体/苹方切换；状态栏内置温和的**每日字数目标环**，达成后一键导出纪念藏书票。
- **资料卡与章节时光机**：左侧「资料」栏随手记人物小传、设定与灵感（支持行内编辑、全书出场检索及 `markwrite://card` 外部收入），不污染书稿目录；大改前一键留存本地章节快照，无需学 Git。
- **中文成稿体检 + 离线听稿校对**：一键扫描中英文混排空格、引号混用、重复标点及对照人物卡揪出疑似错别字，支持**一键自动修复**（自动保护代码块/URL 并留存时光机快照）；点「听稿」用系统离线语音朗读全章，听出拗口长句。
- **一次写完，多端体面发布**：
  - **公众号 / 知乎**：四色矿物釉内联排版，支持首行缩进两字、外部链接自动转文末 `[1]` 参考链接清单、图片 `alt` 自动渲染居中图注；
  - **小红书 / 朋友圈**：导出含独立封面页的 3:4 素瓷组图、3:4 书页金句签、1080px 长图文，以及完稿里程碑「精装藏书票 Ex Libris」（支持自定义作者落款）；
  - **电子书与交稿**：单篇导出 Word、A4 PDF 或 HTML；整书一键合成四色矿物釉封面 EPUB 电子书（支持 `iCloud 云盘 / SuSuite / Books/` 零服务器跨机同步）。

## 安装与构建

### 通过 Homebrew 安装（推荐）

```bash
brew install --cask wangLinWuYing/tap/markwrite
```

### 下载预编译安装包

前往 [GitHub Releases](https://github.com/wangLinWuYing/MarkWrite/releases) 下载 `MarkWrite-v*-universal.dmg` 或 `.zip`（支持 Apple Silicon 与 Intel，需 macOS 13 及以上），拖入「应用程序」文件夹。

> 应用使用临时签名，未经过 Apple 公证。首次打开若提示未识别开发者，可执行：
> `xattr -dr com.apple.quarantine /Applications/MarkWrite.app`

### 从源码构建

需要 macOS 13 或更高版本，以及包含 macOS SDK 和 Swift 5.9 或更高版本的 Xcode 或 Command Line Tools。项目使用 Swift Package Manager（零 Swift 第三方依赖），构建脚本会把图标和离线渲染资源一起打包。

```bash
git clone https://github.com/wangLinWuYing/MarkWrite.git
cd MarkWrite
./源码/build.sh
open "./源码/app/dist/MarkWrite.app"
```

如需安装，把生成的 `MarkWrite.app` 拖到「应用程序」文件夹。

也可以执行 `make test` 运行完整回归，或用 `make package` 测试并生成 DMG、ZIP 和 SHA-256 校验文件。详见[构建与发布指南](docs/构建与发布.md)。

## 试写一本书

仓库附带短篇示例[《潮汐邮局》](示例/潮汐邮局)，包含两卷、三章和一份人物设定。

1. 按 **⇧⌘O**，选择 `示例/潮汐邮局` 文件夹。打开第一卷的《退回的信》。
2. 在侧栏搜索「石阶」，点击结果跳转。也可以在预览底部点击「下一章」，沿着文中的链接阅读。
3. 选择「文件 → 导出 EPUB（整书）」。核对清单中的三章正文，确认 `人物设定.md` 未勾选，再选择保存位置。

**章节顺序取决于相对路径。** 建议给卷名和文件名都加上数字前缀，例如 `01 第一卷/01 退回的信.md`。只写「第一卷」「第二卷」时，系统的文字排序可能和阅读顺序不同。

墨写按文件名或目录名识别常见的设定和笔记。导出前可以手动改选。空文件、无法读取的文件和符号链接会标出原因。EPUB 中的数学公式保留源码，预览里的 KaTeX 排版不会随书嵌入。

### 常用快捷键

| 操作 | 快捷键 | 操作 | 快捷键 |
| --- | --- | --- | --- |
| 打开工作区 | ⇧⌘O | 快速打开文件 | ⇧⌘P |
| 显示或隐藏侧栏 | ⇧⌘B | 显示或隐藏预览 | ⇧⌘V |
| 切换阅读模式 | ⇧⌘R | 查找并替换 | ⌥⌘F |
| 保存文稿 | ⌘S | 另存为 | ⇧⌘S |

### 草稿与原文件

按 **⌘S** 将修改写入原文件。开启自动保存后，墨写还会在停笔约 3 秒后保存恢复草稿，连续输入时约每 15 秒更新一次。草稿保存在 `~/Library/Application Support/墨写/Autosave/`。

意外退出后，下次启动可以恢复草稿。若原文件已被替换、移走，或旧版草稿缺少版本信息，墨写会恢复为副本。恢复草稿只用于意外退出后的找回，重要作品仍建议单独备份。

## 命令行与测试

以下命令在构建完成后，从仓库根目录运行。

```bash
MW="./源码/app/dist/MarkWrite.app/Contents/MacOS/MarkWrite"

# 渲染单章，输出 HTML 正文片段
"$MW" --render "示例/潮汐邮局/01 第一卷/01 退回的信.md" > 章节.html

# 按默认清单导出整书，跳过的参考资料和缺图提示会写入标准错误
"$MW" --export-epub "示例/潮汐邮局" "潮汐邮局.epub"

# 运行核心自检
"$MW" --selftest
```

完整回归测试还需要 Python 3 和可显示窗口的 macOS 桌面。运行 `./源码/app/构建并自检.command` 会重新构建应用，并用临时文稿检查多窗口、草稿恢复、跨章链接、305 章导出以及 Word 和 PDF 的正文完整性。

## 源码导航

| 入口 | 主要职责 |
| --- | --- |
| [MarkWriteApp.swift](源码/app/Sources/MarkWrite/MarkWriteApp.swift) · [WindowManager.swift](源码/app/Sources/MarkWrite/WindowManager.swift) | 应用入口、菜单和多窗口管理 |
| [DocumentModel.swift](源码/app/Sources/MarkWrite/DocumentModel.swift) · [Autosave.swift](源码/app/Sources/MarkWrite/Autosave.swift) | 文档状态、工作区、存盘和恢复 |
| [EditorView.swift](源码/app/Sources/MarkWrite/EditorView.swift) · [MarkdownRenderer.swift](源码/app/Sources/MarkWrite/MarkdownRenderer.swift) | AppKit 编辑器与 Markdown 解析 |
| [PreviewView.swift](源码/app/Sources/MarkWrite/PreviewView.swift) · [OffscreenRenderer.swift](源码/app/Sources/MarkWrite/OffscreenRenderer.swift) | WebKit 预览与单篇导出 |
| [EpubSelection.swift](源码/app/Sources/MarkWrite/EpubSelection.swift) · [EpubExporter.swift](源码/app/Sources/MarkWrite/EpubExporter.swift) | 章节筛选、跨章链接和 EPUB 打包 |
| [regression.py](源码/app/Tests/regression.py) | 端到端回归测试 |

预览使用随应用打包的 [KaTeX](源码/app/Vendor/mw-assets/licenses/LICENSE.katex) 和 [Mermaid](源码/app/Vendor/mw-assets/licenses/LICENSE.mermaid)。两者的许可证随源码保留。

## 素序 · SuSuite 原生效率生态（1 + 4）

MarkWrite 属于零依赖、纯本地开源免费效率生态 [素序 · SuSuite（1 + 4）](https://wanglinwuying.github.io/SuSuite/)（[总览仓库](https://github.com/wangLinWuYing/SuSuite)），可完全独立使用，也可与 **素序工作台（Personal Workbench）** 及三款原生助手通过 `markwrite://`（`open` / `append` / `card` / `focus`）、`DistributedNotificationCenter` 与脱敏字数快照自动联动，并支持跨应用浅色/深色外观同步：

| 应用 | 定位 | 与 MarkWrite 的联动 |
| --- | --- | --- |
| [ClipStack](https://github.com/wangLinWuYing/ClipStack) | 剪贴板历史 · OCR · 粘贴栈 | `⌘K` 一键追加到 MarkWrite `素材收集.md`；MarkWrite 内一键收藏选中段落到 ClipStack 短语 |
| [CalendarTodo](https://github.com/wangLinWuYing/CalendarTodo) | 屏幕边缘日程 · 待办 · 番茄钟 | 开启专注时 MarkWrite 自动切入专注模式；三合一周报导出后自动用 MarkWrite 打开 |
| **MarkWrite**（当前） | 中文长篇 Markdown 写作 · EPUB | 支持 `markwrite://open` / `append` / `focus`，仅输出不含正文的脱敏字数快照 |
| [ActivityLogger](https://github.com/wangLinWuYing/ActivityLogger) | 加密操作节奏 · 专注块 · 复盘 | 自动识别 MarkWrite 归类并记录脱敏写作里程碑（不含正文） |

## 许可证

[MIT License](LICENSE)
