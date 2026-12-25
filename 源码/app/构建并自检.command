#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
LOG="$(pwd)/build-selftest.log"
{
  date '+%Y-%m-%d %H:%M:%S'
  ./build.sh
  python3 Tests/regression.py
} 2>&1 | tee "$LOG"
echo "构建与回归测试通过。日志保存在 $LOG"
