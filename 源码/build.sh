#!/bin/bash
# 墨写 MarkWrite — 一键构建脚本（v5）
# 说明：本目录是「源码」总目录；当前版本的工程在 app/ 下（v4.1.1，含 EPUB 导出）。
#       本脚本会转到 app/ 里构建，产物在 app/dist/。
#       同级 Vendor/ 会被 app/build.sh 自动向上找到。
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -d "app" ]; then
  echo "✗ 找不到 app/ 子目录（当前版本工程）"; exit 1
fi

exec "app/build.sh" "$@"
