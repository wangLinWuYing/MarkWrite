#!/bin/bash
# 双击运行：编译 → 组装 .app → 跑 --selftest，并把完整输出写进本目录 build-selftest.log
cd "$(dirname "$0")" || exit 1
LOG="$(pwd)/build-selftest.log"
{
  echo "=== $(date '+%Y-%m-%d %H:%M:%S') ==="
  echo "目录: $(pwd)"
  echo ""
  ./build.sh
  echo ""
  echo "--- 自检 --selftest ---"
  ./dist/墨写.app/Contents/MacOS/MarkWrite --selftest
  echo "selftest exit=$?"
} 2>&1 | tee "$LOG"
echo ""
echo "完成。日志: $LOG"
open -a TextEdit "$LOG" 2>/dev/null || true
