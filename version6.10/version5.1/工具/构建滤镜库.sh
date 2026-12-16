#!/bin/bash
# 构建滤镜框架的 iOS 静态库（模拟器 + 真机），并合成 XCFramework。
# 纯 C++17，无第三方依赖；不依赖引擎，可单独构建。
# 用法：bash 工具/构建滤镜库.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Engine3/filters"
OUT="$ROOT/Engine3/out"

build () {
  local name="$1" sdk="$2" target="$3"
  local dir="$OUT/$name"
  mkdir -p "$dir"
  local sysroot
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  for file in registry executor builtin_plugins dispatcher; do
    clang++ -std=c++17 -stdlib=libc++ -O2 -fPIC -arch arm64 -isysroot "$sysroot" -target "$target" \
      -I "$SRC/include" -I "$SRC/src" \
      -c "$SRC/src/$file.cpp" -o "$dir/$file.o"
  done
  ar rcs "$dir/libekifilters.a" "$dir"/*.o
  rm -f "$dir"/*.o
}

echo "== 模拟器 =="
build sim iphonesimulator arm64-apple-ios17.0-simulator
echo "== 真机 =="
build device iphoneos arm64-apple-ios17.0

mkdir -p "$OUT/headers"
cp "$SRC/include/eki_filters.h" "$OUT/headers/"

rm -rf "$OUT/EkiFilters.xcframework"
xcodebuild -create-xcframework \
  -library "$OUT/device/libekifilters.a" -headers "$OUT/headers" \
  -library "$OUT/sim/libekifilters.a" -headers "$OUT/headers" \
  -output "$OUT/EkiFilters.xcframework" >/dev/null

ls -lh "$OUT/EkiFilters.xcframework"/*/libekifilters.a
echo "已生成 $OUT/EkiFilters.xcframework"
