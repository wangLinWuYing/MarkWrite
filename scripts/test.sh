#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../源码/app"

swift --version
swift build -c debug -Xswiftc -warnings-as-errors
debug_bin="$(swift build -c debug --show-bin-path)/MarkWrite"
"$debug_bin" --selftest
./build.sh
python3 Tests/regression.py dist/墨写.app
