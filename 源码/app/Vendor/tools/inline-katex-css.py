#!/usr/bin/env python3
"""inline-katex-css.py — 将 KaTeX 官方 katex.min.css 改造为零外部依赖单文件 CSS。

做法：
  1. 把每个 url(fonts/<name>.woff2) 引用替换为 base64 data-URI（仅保留 woff2 字体）；
  2. 删除 src 列表中 woff / ttf 的 fallback 条目（WKWebView 等现代浏览器均支持 woff2）；
  3. 完整性校验：输出中不允许再出现任何非 data: 的 url( 引用，否则非零退出。

复现方式（在已下载 katex.min.css 与 dist/fonts/*.woff2 的目录下执行）：
  python3 inline-katex-css.py \
      --css      ./katex.min.css \
      --fonts-dir ./fonts \
      --out      ./katex.inlined.css

依赖：Python 3.8+，仅标准库。
"""
import argparse
import base64
import re
import sys
from pathlib import Path

# woff2 引用：url(fonts/KaTeX_Main-Regular.woff2)
WOFF2_URL_RE = re.compile(r"url\(fonts/([^)]+\.woff2)\)")
# woff + ttf fallback 整对（含前面的逗号）：,url(fonts/X.woff) format("woff"),url(fonts/X.ttf) format("truetype")
WOFF_TTF_FALLBACK_RE = re.compile(
    r',\s*url\(fonts/[^)]+\.woff\)\s*format\("woff"\)'
    r',\s*url\(fonts/[^)]+\.ttf\)\s*format\("truetype"\)'
)
# 任意残留的非 data: url( 引用，用于最终校验
ANY_NON_DATA_URL_RE = re.compile(r"url\((?!data:)[^)]*\)")


def main() -> int:
    ap = argparse.ArgumentParser(description="Inline KaTeX woff2 fonts into a single-file CSS.")
    ap.add_argument("--css", required=True, help="输入: katex.min.css 路径")
    ap.add_argument("--fonts-dir", required=True, help="输入: 存放 *.woff2 的字体目录")
    ap.add_argument("--out", required=True, help="输出: katex.inlined.css 路径")
    args = ap.parse_args()

    css_path = Path(args.css)
    fonts_dir = Path(args.fonts_dir)
    out_path = Path(args.out)

    if not css_path.is_file():
        print(f"[ERROR] css not found: {css_path}", file=sys.stderr)
        return 2
    if not fonts_dir.is_dir():
        print(f"[ERROR] fonts dir not found: {fonts_dir}", file=sys.stderr)
        return 2

    css = css_path.read_text(encoding="utf-8")

    # --- Pass 1: woff2 -> base64 data URI ---
    used_fonts = []

    def _to_data_uri(m: "re.Match") -> str:
        font_name = m.group(1)
        font_file = fonts_dir / font_name
        if not font_file.is_file():
            raise FileNotFoundError(f"referenced font missing: {font_file}")
        b64 = base64.b64encode(font_file.read_bytes()).decode("ascii")
        used_fonts.append((font_name, font_file.stat().st_size))
        return f"url(data:font/woff2;base64,{b64})"

    css, n_woff2 = WOFF2_URL_RE.subn(_to_data_uri, css)
    print(f"[1/3] inlined {n_woff2} woff2 font(s) as base64 data-URI")

    # --- Pass 2: drop woff/ttf fallbacks ---
    css, n_fallback = WOFF_TTF_FALLBACK_RE.subn("", css)
    print(f"[2/3] removed {n_fallback} woff/ttf fallback pair(s)")

    # --- Pass 3: integrity check ---
    leftovers = ANY_NON_DATA_URL_RE.findall(css)
    if leftovers:
        print(f"[ERROR] {len(leftovers)} non-data url() reference(s) remain:", file=sys.stderr)
        for u in leftovers[:10]:
            print(f"        {u}", file=sys.stderr)
        return 3
    if "fonts/" in css:
        print("[ERROR] residual 'fonts/' string found in output", file=sys.stderr)
        return 3
    if n_woff2 == 0:
        print("[ERROR] zero woff2 replacements — wrong input file?", file=sys.stderr)
        return 3

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(css, encoding="utf-8")

    out_size = out_path.stat().st_size
    print(f"[3/3] OK — wrote {out_path} ({out_size:,} bytes)")
    print(f"      fonts inlined: {n_woff2}, raw font bytes: {sum(s for _, s in used_fonts):,}")
    for name, size in used_fonts:
        print(f"        - {name} ({size:,} B)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
