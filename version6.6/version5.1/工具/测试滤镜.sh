#!/bin/bash
# 在 macOS 上直接编译并运行滤镜框架的单元测试（不依赖 Xcode 工程）。
# 用法：bash 工具/测试滤镜.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Engine3/filters"
OUT="${TMPDIR:-/tmp}/eki-filter-tests"

clang++ -std=c++17 -O1 -Wall -Wextra \
  -I "$SRC/include" -I "$SRC/src" \
  "$SRC/src/registry.cpp" "$SRC/src/executor.cpp" "$SRC/src/builtin_plugins.cpp" \
  "$SRC/src/dispatcher.cpp" "$SRC/tests/test_filters.cpp" \
  -o "$OUT"
"$OUT"
