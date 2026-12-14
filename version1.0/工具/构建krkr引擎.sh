#!/bin/bash
# 把 krkrsdl2 编译成 iOS 静态库（模拟器 + 真机），供绘匣链接。
# 依赖：Xcode 命令行工具、cmake、ninja（brew install cmake ninja）。
# 用法：bash 工具/构建krkr引擎.sh [sim|device|both]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Engine/krkrsdl2"
OUT="$ROOT/Engine/out"
MODE="${1:-both}"

if [ ! -d "$SRC/src" ]; then
  echo "还没有引擎源码，先运行：bash 工具/拉取引擎源码.sh"
  exit 1
fi

# 打个补丁：让引擎支持从「文件」里的游戏目录启动，而不是只认 App 包。
for patch_file in "$ROOT"/Engine/patches/*.patch; do
  name="$(basename "$patch_file")"
  if (cd "$SRC" && patch -p1 --dry-run < "$patch_file" >/dev/null 2>&1); then
    echo "== 应用补丁 $name =="
    (cd "$SRC" && patch -p1 < "$patch_file") || exit 1
  else
    echo "== 跳过补丁 $name（已经打过或不适用）=="
  fi
done

build () {
  local name="$1" sysroot="$2" archs="$3"
  local build="$ROOT/Engine/build-$name"
  echo "== 配置 $name =="
  cmake -S "$SRC" -B "$build" -GXcode \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$sysroot" \
    -DCMAKE_OSX_ARCHITECTURES="$archs" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
    -DKRKRSDL2_IOS_CODE_SIGN_IDENTITY="" \
    -DEMBED_DATA_PATH="$SRC/data/startup.tjs" >/dev/null
  echo "== 编译 $name：krkrsdl2common =="
  cmake --build "$build" --config Release --target krkrsdl2common 2>&1 | tail -3
  echo "== 编译 $name：SDL2-static =="
  cmake --build "$build" --config Release --target SDL2-static 2>&1 | tail -3
  mkdir -p "$OUT/$name"
  # 收集所有静态库
  find "$build" -name "*.a" -exec cp {} "$OUT/$name/" \; 2>/dev/null || true

  echo "== 编译桥接层（$name）=="
  local sdk target
  if [ "$sysroot" = "iphonesimulator" ]; then
    sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
    target="arm64-apple-ios17.0-simulator"
  else
    sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
    target="arm64-apple-ios17.0"
  fi
  clang++ -std=c++17 -c -arch arm64 -isysroot "$sdk" -target "$target" \
    -I "$SRC/src/core" -I "$SRC/external/SDL/include" \
    -I "$SRC/external/krkrz/tjs2" -I "$SRC/external/krkrz/base" \
    -o "$OUT/$name/eki_krkr.o" "$ROOT/Engine/shim/eki_krkr.cpp"
  ar rcs "$OUT/$name/libekikrkr.a" "$OUT/$name/eki_krkr.o"
  rm -f "$OUT/$name/eki_krkr.o"

  echo "== $name 产物 =="
  ls -lh "$OUT/$name" | head -20
}

case "$MODE" in
  sim) build sim iphonesimulator arm64 ;;
  device) build device iphoneos arm64 ;;
  both) build sim iphonesimulator arm64; build device iphoneos arm64 ;;
  *) echo "用法：$0 [sim|device|both]"; exit 1 ;;
esac

# 两个平台都齐了就把它们合成一个 XCFramework，Xcode 里直接拖进去即可。
if [ -f "$OUT/sim/libKRKR.a" ] || [ -f "$OUT/device/libKRKR.a" ]; then
  :
fi

combine () {
  local platform="$1"
  libtool -static -o "$OUT/combine/$platform/libKRKR.a" \
    "$OUT/$platform/libkrkrsdl2common.a" "$OUT/$platform/libSDL2.a" \
    "$OUT/$platform/libFAudio.a" "$OUT/$platform/libekikrkr.a" >/dev/null 2>&1
}

mkdir -p "$OUT/combine/sim" "$OUT/combine/device" "$OUT/headers"
cp "$ROOT/Engine/shim/eki_krkr.h" "$OUT/headers/"
[ -f "$OUT/sim/libekikrkr.a" ] && combine sim
[ -f "$OUT/device/libekikrkr.a" ] && combine device

if [ -f "$OUT/combine/sim/libKRKR.a" ] && [ -f "$OUT/combine/device/libKRKR.a" ]; then
  rm -rf "$OUT/KRKR.xcframework"
  xcodebuild -create-xcframework \
    -library "$OUT/combine/device/libKRKR.a" -headers "$OUT/headers" \
    -library "$OUT/combine/sim/libKRKR.a" -headers "$OUT/headers" \
    -output "$OUT/KRKR.xcframework" >/dev/null
  echo "已生成 $OUT/KRKR.xcframework（含模拟器与真机切片）"
fi

echo
echo "完成。静态库在 $OUT/<sim|device>/，XCFramework 在 $OUT/KRKR.xcframework。"
