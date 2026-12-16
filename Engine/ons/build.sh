#!/bin/bash
# 编 ONScripter 静态库。SDL / FreeType 用绘匣里已有的那份，避免两套符号叠在一起。
# 图像走 ImageIO，声音是 WAV、Ogg（stb）和 MP3（dr_mp3）。
set -e
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ONS="$ROOT/Engine/ons"
KRKR="$ROOT/Engine/krkrsdl2"
SRC="$ONS/third_party"
OUT="$ROOT/Engine/out"
mkdir -p "$SRC" "$OUT"

if [ ! -d "$SRC/SDL_image" ]; then
    cp -R /tmp/SDL_image-release-2.0.5 "$SRC/SDL_image"
    cp -R /tmp/SDL_ttf-release-2.0.15 "$SRC/SDL_ttf"
    cp -R /tmp/SDL_mixer-release-2.6.3 "$SRC/SDL_mixer"
fi

PREFIX="$ONS/prefix/SDL2"
mkdir -p "$PREFIX"
# SDL2/SDL.h 指向已经链进 KRKR 的那套头文件。卫星库的头放在同一层。
find "$KRKR/external/SDL/include" -maxdepth 1 -name '*.h' -exec ln -sf {} "$PREFIX/" \;
cp -f "$SRC/SDL_image/SDL_image.h" "$PREFIX/SDL_image.h"
cp -f "$SRC/SDL_ttf/SDL_ttf.h" "$PREFIX/SDL_ttf.h"
cp -f "$SRC/SDL_mixer/include/SDL_mixer.h" "$PREFIX/SDL_mixer.h"

build_one() {
    SDK="$1"
    TARGET="$2"
    DEST="$3"
    rm -rf "$DEST"
    mkdir -p "$DEST"
    CC="$(xcrun -sdk "$SDK" -find clang)"
    CXX="$(xcrun -sdk "$SDK" -find clang++)"
    SYSROOT="$(xcrun -sdk "$SDK" --show-sdk-path)"
    common=(-isysroot "$SYSROOT" -target "$TARGET" -miphoneos-version-min=17.0 -O2 -w -fvisibility=hidden)
    inc=(
        -I"$ONS/prefix" -I"$KRKR/external/SDL/include"
        -I"$KRKR/external/krkrz/external/freetype/include"
        -I"$SRC/SDL_image" -I"$SRC/SDL_ttf"
        -I"$SRC/SDL_mixer/include" -I"$SRC/SDL_mixer/src" -I"$SRC/SDL_mixer/src/codecs"
    )
    cd "$DEST"

    for file in "$SRC/SDL_image"/*.c; do
        name="$(basename "$file")"
        case "$name" in
            IMG_WIC.c|showimage.c) continue ;;
        esac
        echo "cc $name"
        "$CC" "${common[@]}" "${inc[@]}" -c "$file" -o "${name%.c}.o"
    done
    echo "cc IMG_ImageIO.m"
    "$CC" "${common[@]}" "${inc[@]}" -fno-objc-arc -c "$SRC/SDL_image/IMG_ImageIO.m" -o IMG_ImageIO.o

    echo "cc SDL_ttf.c"
    "$CC" "${common[@]}" "${inc[@]}" -c "$SRC/SDL_ttf/SDL_ttf.c" -o SDL_ttf.o

    mixdef=(-DMUSIC_WAV -DMUSIC_OGG -DOGG_USE_STB -DMUSIC_MP3_DRMP3)
    for file in \
        "$SRC/SDL_mixer/src/mixer.c" \
        "$SRC/SDL_mixer/src/music.c" \
        "$SRC/SDL_mixer/src/utils.c" \
        "$SRC/SDL_mixer/src/effects_internal.c" \
        "$SRC/SDL_mixer/src/effect_position.c" \
        "$SRC/SDL_mixer/src/effect_stereoreverse.c" \
        "$SRC/SDL_mixer/src/codecs/load_aiff.c" \
        "$SRC/SDL_mixer/src/codecs/load_voc.c" \
        "$SRC/SDL_mixer/src/codecs/music_wav.c" \
        "$SRC/SDL_mixer/src/codecs/music_ogg_stb.c" \
        "$SRC/SDL_mixer/src/codecs/music_drmp3.c" \
        "$SRC/SDL_mixer/src/codecs/mp3utils.c"
    do
        name="$(basename "$file")"
        echo "cc $name"
        "$CC" "${common[@]}" "${inc[@]}" "${mixdef[@]}" -c "$file" -o "${name%.c}.o"
    done

    cxxdef=(-DIOS -DUSE_FILELOG -DENABLE_1BYTE_CHAR -std=c++17)
    cxxinc=(-I"$ONS/onsyuri" -I"$ONS/shim" "${inc[@]}")
    for file in \
        AnimationInfo.cpp coding2utf16.cpp DirectReader.cpp DirtyRect.cpp FontInfo.cpp \
        gbk2utf16.cpp NsaReader.cpp ONScripter.cpp ONScripter_animation.cpp \
        ONScripter_command.cpp ONScripter_effect.cpp ONScripter_effect_breakup.cpp \
        ONScripter_event.cpp ONScripter_file.cpp ONScripter_file2.cpp ONScripter_image.cpp \
        ONScripter_lut.cpp ONScripter_rmenu.cpp ONScripter_sound.cpp ONScripter_text.cpp \
        resize_image.cpp SarReader.cpp ScriptHandler.cpp ScriptParser.cpp \
        ScriptParser_command.cpp sjis2utf16.cpp
    do
        echo "cxx $file"
        "$CXX" "${common[@]}" "${cxxdef[@]}" "${cxxinc[@]}" -c "$ONS/onsyuri/$file" -o "${file%.cpp}.o"
    done
    echo "cxx eki_ons.cpp"
    "$CXX" "${common[@]}" -fvisibility=default "${cxxdef[@]}" "${cxxinc[@]}" -c "$ONS/shim/eki_ons.cpp" -o eki_ons.o

    xcrun libtool -static -o libONS.a *.o
    echo "built $DEST/libONS.a"
}

build_one iphonesimulator arm64-apple-ios17.0-simulator "$OUT/ons-sim"
build_one iphoneos arm64-apple-ios17.0 "$OUT/ons-device"

HDR="$OUT/ons-headers"
rm -rf "$HDR" "$OUT/ONS.xcframework"
mkdir -p "$HDR"
cp "$ONS/include/eki_ons.h" "$HDR/"
xcodebuild -create-xcframework \
    -library "$OUT/ons-sim/libONS.a" -headers "$HDR" \
    -library "$OUT/ons-device/libONS.a" -headers "$HDR" \
    -output "$OUT/ONS.xcframework"
echo "ONS.xcframework ready"
