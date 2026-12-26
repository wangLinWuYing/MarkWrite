# MarkWrite (墨写)

[中文](README.md) | **English**

[![macOS CI](https://github.com/wangLinWuYing/MarkWrite/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/wangLinWuYing/MarkWrite/actions/workflows/ci.yml)
![macOS 13.0+](https://img.shields.io/badge/macOS-13.0+-000000?logo=apple&logoColor=white)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9+-F05138?logo=swift&logoColor=white)
![Zero Dependencies](https://img.shields.io/badge/Dependencies-0-2ea44f)
![MIT License](https://img.shields.io/badge/License-MIT-blue)
[![Latest Release](https://img.shields.io/github/v/release/wangLinWuYing/MarkWrite?label=Release)](https://github.com/wangLinWuYing/MarkWrite/releases/latest)

**A native macOS Markdown editor built for Chinese long-form writing and book publishing.**

Keep your book in a local folder with one Markdown file per chapter. MarkWrite gives you cross-chapter full-text search, live side-by-side preview, crash-safe draft recovery, single-document Word/PDF/HTML export, and full-book EPUB 3 compilation — with zero external Swift dependencies and 100% local files.

![MarkWrite editing the sample book workspace](docs/images/workspace.png)

## Key Features

- **Focused Writing** — Native AppKit `NSTextView` editor with Focus Mode, Typewriter Mode, live CJK word count & reading time, native macOS tabs/multi-window editing, syntax highlighting, smart list continuation, and Reading Mode that preserves undo history and scroll position.
- **Workspace & Outline** — Recursive folder tree, cross-chapter full-text search with line-exact jump, live heading outline, and `⇧⌘P` Quick Open.
- **Live Offline Preview** — Synchronized scrolling with a zero-dependency Markdown renderer supporting GFM tables, footnotes, task lists, fenced code blocks, offline KaTeX math, Mermaid diagrams, and drag/paste/screenshot image insertion.
- **Submission & Publishing** — Export individual chapters to `.docx` (Word), paginated A4 `.pdf` (selectable text), or standalone `.html`. Compile an entire workspace into a valid EPUB 3 book with an interactive chapter checklist, automatic reference-note exclusion, cross-chapter link rewriting, and embedded images.
- **Manuscript Protection** — Serialized autosave recovery drafts (`~/Library/Application Support/墨写/Autosave/`), `DiskStamp` external change detection, and encoding preservation (UTF-8, UTF-8/UTF-16 BOM, GB18030).

## Installation & Build

### Homebrew (Recommended)

```bash
brew install --cask wangLinWuYing/tap/markwrite
```

### Prebuilt DMG / ZIP

Download `MarkWrite-v*-universal.dmg` or `.zip` (Apple Silicon & Intel, macOS 13+) from [GitHub Releases](https://github.com/wangLinWuYing/MarkWrite/releases) and drag `MarkWrite.app` into `/Applications`.

> The app is ad-hoc signed and not notarized by Apple. If macOS Gatekeeper blocks first launch, run:
> `xattr -dr com.apple.quarantine /Applications/MarkWrite.app`

### Build from Source

Requires macOS 13+ and Xcode or Command Line Tools (Swift 5.9+).

```bash
git clone https://github.com/wangLinWuYing/MarkWrite.git
cd MarkWrite
./源码/build.sh
open "./源码/app/dist/MarkWrite.app"
```

Run `make test` for the full Debug/Release self-test and end-to-end regression suite, or `make package` to test and build verified `.dmg`, `.zip`, and `SHA256SUMS.txt` artifacts. See [Build & Release Guide (ZH)](docs/构建与发布.md).

## CLI Usage

```bash
MW="./源码/app/dist/MarkWrite.app/Contents/MacOS/MarkWrite"

# Render a Markdown file to HTML fragment
"$MW" --render "示例/潮汐邮局/01 第一卷/01 退回的信.md" > chapter.html

# Export a workspace folder to EPUB 3
"$MW" --export-epub "示例/潮汐邮局" "book.epub"

# Run headless self-test suite
"$MW" --selftest
```

## Third-Party Assets & License

Live preview bundles offline [KaTeX](源码/app/Vendor/mw-assets/licenses/LICENSE.katex) and [Mermaid](源码/app/Vendor/mw-assets/licenses/LICENSE.mermaid) assets with their original licenses preserved.

MarkWrite is released under the [MIT License](LICENSE).
