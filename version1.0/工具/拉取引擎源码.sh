#!/bin/bash
# 拉取 krkrsdl2 引擎源码和它的子模块（SDL2、FAudio、krkrz 等）。
# 网络不稳，这里对每个子模块单独重试；已拉好的会跳过，可反复执行。
# 用法：bash 工具/拉取引擎源码.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE="$ROOT/Engine"
SRC="$ENGINE/krkrsdl2"

mkdir -p "$ENGINE"

if [ ! -d "$SRC/.git" ]; then
  echo "克隆 krkrsdl2..."
  rm -rf "$SRC"
  git clone --depth 1 https://github.com/krkrsdl2/krkrsdl2.git "$SRC" || exit 1
fi

cd "$SRC"

# 子模块逐个拉，每个最多重试 8 次；浅克隆，省时间和磁盘。
for module in external/zlib external/simde external/meson_toolchains external/SDL external/FAudio external/krkrz; do
  echo "== $module =="
  done_ok=0
  for attempt in 1 2 3 4 5 6 7 8; do
    if git submodule update --init --depth 1 "$module" 2>&1 | tail -1; then
      if [ -d "$module" ] && [ -n "$(ls -A "$module" 2>/dev/null)" ]; then
        done_ok=1
        break
      fi
    fi
    echo "  第 $attempt 次失败，5 秒后重试"
    sleep 5
  done
  if [ "$done_ok" = 0 ]; then
    echo "  !! $module 拉取失败，稍后重跑本脚本即可续传"
  fi
done

echo
echo "完成情况："
git submodule status
