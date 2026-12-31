# Changelog · 墨写（MarkWrite）

All notable changes to MarkWrite are documented in this file.

## [4.8.1] - 2027-01-01
### Added
- **Workbench Writing-Folder Offer (`project.activated`)**: Quietly scans incoming Personal Workbench project roots (depth ≤ 2, max 200 items) and offers a 1-click「切到此目录」banner in the sidebar only when Markdown/text manuscripts exist—never interrupting active edits.
- **Gentle Daily Word Goal Ring (`DailyWordGoalStatus`)**: Subtle status-bar progress ring that turns Pine Jade upon reaching your daily writing target, with 1-click Ex Libris milestone export.
- **Verified Focus Engraving on Ex Libris Cards**: Reads desensitized 7-day focus duration from `ActivityLogger/widget-snapshot.json` (read-only) to engrave real writing effort onto commemorative Ex Libris PNGs.
- **Menu Commands & Shortcuts**: Exposed Wave 9 proofreading & speech tools (`⌘⇧H` Manuscript Health Check, `⌥⌘L` Offline Speech Proofread) in `MarkWriteCommands` and registered `"card"` in `.handlesExternalEvents`.

### Fixed
- **Dark-Mode Vermilion Contrast**: Tuned vermilion accent contrast on dark inkstone surfaces for WCAG AA legibility.

## [4.8.0] - 2026-12-31
### Added
- **Porcelain Paper Backdrop & Typography Controls**: Warm `#F7F5F0` porcelain paper canvas, Sans/Serif/Mono font picker, and custom author signature.
- **Manuscript Health Auto-Fix (`ManuscriptHealthChecker.autoFix`)**: Fixes Chinese punctuation/spacing issues while safely skipping code fences, inline code, and URLs — automatically saving a Chapter Snapshot first.
- **WeChat Official Account Rich Formatter (`WeChatStyleOptions`)**: 4 mineral glazes, optional 2em first-line indent, external links converted to `[1]` footnotes, and `<img alt>` rendered as centered `<figcaption>`.
- **Xiaohongshu 3:4 Editorial Cover, Quote Bookmark & Ex Libris PNGs**: Complete offline creator publishing toolkit with custom author signature.
- **Offline Speech Proofreading（「听稿」）**: Uses macOS `AVSpeechSynthesizer` to catch awkward phrasing by ear.
- **Creator Cards Upgrade & `markwrite://card`**: Inline editing, full-book card search, and direct capture from ClipStack.

## [4.7.0] - 2026-12-30
### Added
- **SuSuite (`1 + 4`) Local Protocol**: `markwrite://open`, `markwrite://append`, `markwrite://focus`, writing milestone broadcasts to ActivityLogger, and cross-app theme sync.
- **305-Chapter Novel Stress Verification**: Full EPUB & multi-chapter workspace regression suite validated against real 250,000+ word Chinese manuscripts.
