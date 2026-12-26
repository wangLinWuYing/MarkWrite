#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../源码/app"

swift --version
swift build -c debug -Xswiftc -warnings-as-errors
debug_bin="$(swift build -c debug --show-bin-path)/MarkWrite"
"$debug_bin" --selftest
./build.sh
if [ "${MW_HEADLESS:-0}" = "1" ]; then
  python3 Tests/regression.py dist/MarkWrite.app --headless
else
  python3 Tests/regression.py dist/MarkWrite.app
fi
