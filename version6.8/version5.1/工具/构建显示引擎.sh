#!/bin/bash
# Rebuild the isolated 4.16 source snapshot. Xcode links the two static slices
# in Engine/out/KRKR.xcframework; do not write into the shared 4.15 Engine.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/Engine/krkrsdl2"
out="$root/Engine/out"
stage="$(mktemp -d "$out/.stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
for platform in "${1:-sim}" "${2:-device}"; do
  case "$platform" in
    sim) sdk=iphonesimulator; target=arm64-apple-ios17.0-simulator; slice=ios-arm64-simulator ;;
    device) sdk=iphoneos; target=arm64-apple-ios17.0; slice=ios-arm64 ;;
    skip) continue ;;
    *) exit 2 ;;
  esac
  build="${EKI_BUILD_PREFIX:-$root/Engine/build}-$platform"
  cmake -S "$src" -B "$build" -GNinja -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_SYSROOT="$sdk" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DKRKRSDL2_IOS_CODE_SIGN_IDENTITY= \
    -DEMBED_DATA_PATH="$src/data/startup.tjs"
  cmake --build "$build" --target krkrsdl2common SDL2-static FAudio -j6
  xcrun --sdk "$sdk" clang++ -std=c++17 -target "$target" \
    -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" -DTVP_COMPILING_KRKRSDL2 \
    -I"$src/src/core" -I"$src/external/SDL/include" \
    -I"$src/external/krkrz/tjs2" -I"$src/external/krkrz/base" \
    -c "$root/Engine/shim/eki_krkr.cpp" -o "$stage/eki_krkr.o"
  lib="$build/out/library"
  xcrun libtool -static -no_warning_for_no_symbols -o "$stage/libKRKR.a" \
    "$lib/libkrkrsdl2common.a" "$lib/libSDL2.a" "$lib/libFAudio.a" "$stage/eki_krkr.o"
  dest="$out/KRKR.xcframework/$slice"
  cp "$root/Engine/shim/eki_krkr.h" "$dest/Headers/"
  mv "$stage/libKRKR.a" "$dest/libKRKR.a"
done
