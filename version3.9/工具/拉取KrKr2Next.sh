#!/bin/bash
# 拉取 KrKr2-Next 引擎源码（固定 commit，方便复现）。
# 只拉仓库本身；vcpkg 依赖在构建脚本里按需安装。
# 用法：bash 工具/拉取KrKr2Next.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT/Engine3/KrKr2-Next"
COMMIT="1abd1ed4e8aec7abd5d2524c3a9ad7886880602f" # 2026-04-21 的快照

mkdir -p "$ROOT/Engine3"

if [ ! -d "$TARGET/.git" ]; then
  echo "克隆 KrKr2-Next..."
  rm -rf "$TARGET"
  git clone https://github.com/reAAAq/KrKr2-Next.git "$TARGET" || exit 1
fi

cd "$TARGET"
git fetch --depth 1 origin "$COMMIT" 2>/dev/null || true
git checkout "$COMMIT" 2>/dev/null || echo "（保留当前分支；固定 commit 拉取失败时不影响继续）"
echo "当前版本：$(git log -1 --format='%h %cs')"
