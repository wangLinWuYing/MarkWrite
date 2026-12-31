# MarkWrite · 墨写

> **The distraction-free Chinese long-form writing studio and EPUB/WeChat/Xiaohongshu publisher of [SuSuite (1 + 4)](https://github.com/wangLinWuYing/SuSuite).**  
> Built for novelists, columnists, and non-fiction authors — **100% local Markdown files, zero lock-in, MIT open-source, permanently free**.

[中文文档](README.md) · [SuSuite Portal](https://wanglinwuying.github.io/SuSuite/) · [Protocol Spec](https://github.com/wangLinWuYing/SuSuite/blob/main/PROTOCOL.md) · [Privacy](https://github.com/wangLinWuYing/SuSuite/blob/main/PRIVACY.md)

---

## Highlights

- **Porcelain Paper Sanctuary**: Warm `#F7F5F0` porcelain paper canvas (and Inkstone Dark Mode), typewriter focus mode, Sans/Serif/Mono Chinese typography, and a gentle daily word-goal ring.
- **Long-Form Novel & Book Architecture**: Multi-chapter binder, Storyboard & Plot Board, inline-editable Creator Cards (Characters / Lore / Inspiration), automatic Chapter Snapshots, and 1-click EPUB 3 export (stress-tested on 300+ chapter, 250,000+ word Chinese novels).
- **One-Click Publishing Pipeline**:
  - **WeChat Official Account**: 4 mineral glaze themes, optional 2em Chinese paragraph indent, external links → `[1]` footnotes, `<img alt>` → centered captions.
  - **Xiaohongshu 3:4 Slides**: Independent editorial cover card + auto-paginated body cards with your custom author signature.
  - **Quote Bookmarks & Ex Libris Milestone Cards**: Export 3:4 porcelain quote bookmarks or commemorative Ex Libris PNGs (optionally engraved with verified 7-day focus effort from ActivityLogger).
- **Offline Proofreading**: Safe Manuscript Health Auto-Fix (auto-snapshots first, skips code & URLs) + offline macOS `AVSpeechSynthesizer` read-aloud proofreading（「听稿」）.
- **SuSuite Integration**: Receive edited PNGs + OCR captions from ClipStack (`markwrite://append`) and inspiration excerpts directly into Creator Cards (`markwrite://card`), while syncing desensitized word-count milestones to ActivityLogger.

---

## Install (macOS 14+)

```bash
brew tap wangLinWuYing/tap
brew install --cask markwrite
```

Or download `MarkWrite-*-universal.dmg` from [GitHub Releases](https://github.com/wangLinWuYing/MarkWrite/releases).

---

## Build & Test

```bash
cd 源码/app
swift build -c release -Xswiftc -warnings-as-errors
```

---

## License

MIT © [wangLinWuYing](https://github.com/wangLinWuYing)
