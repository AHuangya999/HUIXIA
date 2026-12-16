#!/bin/bash
# 用 KrKr2-Next 自带的 CMake iOS 预设编译引擎静态库。
# 依赖：cmake、ninja（brew install cmake ninja）。首次会跑 vcpkg 装 ANGLE 等依赖，耗时较长。
# 用法：bash 工具/构建KrKr2Next引擎.sh [debug|release]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Engine3/KrKr2-Next"
OUT="$ROOT/Engine3/out"
TYPE="${1:-debug}"

if [ ! -d "$SRC/cpp" ]; then
  echo "还没有引擎源码，先运行：bash 工具/拉取KrKr2Next.sh"
  exit 1
fi

cd "$SRC"
export PATH="/opt/homebrew/bin:$PATH" # cmake / ninja

# 上游预设：iOS Config → 静态库 libengine_api.a，产物在 out/ios/<type>/
cmake --preset "iOS ${TYPE^} Config"
cmake --build --preset "iOS ${TYPE^} Build"

mkdir -p "$OUT"
# 把静态库和头文件收出来，供 Xcode 链接
find "$SRC/out/ios/$TYPE" -name "libengine_api.a" -exec cp {} "$OUT/" \; 2>/dev/null || true
find "$SRC/out/ios/$TYPE" -name "*.a" -exec cp {} "$OUT/" \; 2>/dev/null || true
mkdir -p "$OUT/include"
cp "$SRC/bridge/engine_api/include/engine_api.h" "$OUT/include/" 2>/dev/null || true

echo
echo "产物："
ls -lh "$OUT" | head -20
echo
echo "下一步：把 $OUT 里的静态库和 include 加进 Xcode 目标，并打开 EKI_KRKR2NEXT_ENGINE。"
