#!/bin/bash
# 把当前工程快照成下一个版本目录：version1.N → version1.(N+1)
# 只保留最新的 10 个版本，超出时删掉最旧的。
# 用法：在任意目录执行  bash 工具/新版本.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ -n "${1:-}" ]; then
  next="$1"   # 显式指定，例如 bash 工具/新版本.sh 2.1 开一个新系列
else
  latest=""
  for dir in "$ROOT"/version*.*; do
    [ -d "$dir" ] || continue
    latest="$(basename "$dir" | sed 's/^version//')"
  done
  if [ -z "$latest" ]; then
    next="1.1"
  else
    major="${latest%%.*}"
    minor="${latest##*.}"
    next="$major.$((minor + 1))"
  fi
fi

dest="$ROOT/version$next"
mkdir -p "$dest"
rsync -a --delete \
  --exclude '.build/' --exclude '.spm-cache/' --exclude '.module-cache/' --exclude '.tmp/' \
  --exclude '.DS_Store' \
  "$ROOT/Eki" "$ROOT/EkiCore" "$ROOT/Eki.xcodeproj" "$ROOT/README.md" "$ROOT/.gitignore" \
  "$ROOT/工具" "$dest/"
mkdir -p "$dest/Engine"
cp -R "$ROOT/Engine/README.md" "$ROOT/Engine/patches" "$ROOT/Engine/shim" "$dest/Engine/" 2>/dev/null || true
# 3.x：KrKr2-Next 的分析与 host 骨架
mkdir -p "$dest/Engine3"
cp -R "$ROOT/Engine3/README.md" "$ROOT/Engine3/host" "$dest/Engine3/" 2>/dev/null || true
[ -d "$ROOT/Engine3/KrKr2-Next" ] && ln -sfn "$ROOT/Engine3/KrKr2-Next" "$dest/Engine3/KrKr2-Next"
[ -d "$ROOT/Engine3/out" ] && ln -sfn "$ROOT/Engine3/out" "$dest/Engine3/out"
# 引擎源码和静态库很大，版本目录里用符号链接指回主工作区，避免每个版本复制几百 MB。
[ -d "$ROOT/Engine/krkrsdl2" ] && ln -sfn "$ROOT/Engine/krkrsdl2" "$dest/Engine/krkrsdl2"
[ -d "$ROOT/Engine/out" ] && ln -sfn "$ROOT/Engine/out" "$dest/Engine/out"
echo "已生成 $dest"

# 只留最近 10 个版本
versions=()
while IFS= read -r version; do
  versions+=("$version")
done < <(ls -d "$ROOT"/version*.* 2>/dev/null | sort -V)
count="${#versions[@]}"
if [ "$count" -gt 10 ]; then
  for ((i = 0; i < count - 10; i++)); do
    rm -rf "${versions[$i]}"
    echo "已删除旧版本 $(basename "${versions[$i]}")"
  done
fi
