#!/usr/bin/env bash
# 拉取并校验引擎源码。
#
# 目标引擎：AOSP 的 QEMU 分支（platform/external/qemu @ android-4.0.4_r2.1）。
# 选它的唯一理由：**只有这个分支带 goldfish 设备模型**，而 Android SDK 的
# 4.0.4 ARM 镜像就是给 goldfish 板子编译的。上游 qemu/qemu 没有 goldfish 机器。
#
# 为什么用 git clone 而不是下载 tarball：
#   android.googlesource.com 的 `+archive/<ref>.tar.gz` 是**服务端动态打包**，
#   每次请求的字节数都不一样（实测两次分别是 4033978 与 4033332），
#   用文件 SHA256 锁定必然误报。git 的 commit 哈希才是可复现的锚点，
#   因此这里浅克隆到 tag，再核对 HEAD 是否等于预期 commit。
#
# 用法：
#   bash scripts/fetch-engine.sh
#   ENGINE_DEST=/path bash scripts/fetch-engine.sh
set -eo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${ENGINE_DEST:-$ROOT/engine/vendor}"

REPO_URL="https://android.googlesource.com/platform/external/qemu"
TAG="android-4.0.4_r2.1"
EXPECTED_COMMIT="7c36dab6d61ab61b2a2f8034938fc686c68d4960"
DIR_NAME="qemu-android-4.0.4_r2.1"

mkdir -p "$DEST"
TARGET="$DEST/$DIR_NAME"

if [ -f "$TARGET/.commit" ]; then
  CURRENT="$(cat "$TARGET/.commit" 2>/dev/null || echo "")"
  if [ "$CURRENT" = "$EXPECTED_COMMIT" ]; then
    echo "== 引擎源码已就位，commit 校验通过，跳过"
    echo "  $TARGET"
    echo "  $CURRENT"
    exit 0
  fi
  echo "== 现有源码 commit 不符（$CURRENT），重新克隆"
  rm -rf "$TARGET"
fi

echo "== 浅克隆引擎源码"
echo "  repo   : $REPO_URL"
echo "  tag    : $TAG"
echo "  commit : $EXPECTED_COMMIT"

# --depth 1 只取目标提交，21 MB 左右；android.googlesource.com 偶发 5xx，交给 git 重试
rm -rf "$TARGET"
if ! git clone --depth 1 --branch "$TAG" --single-branch "$REPO_URL" "$TARGET"; then
  echo "ERROR: 克隆失败" >&2
  exit 1
fi

ACTUAL="$(git -C "$TARGET" rev-parse HEAD)"
if [ "$ACTUAL" != "$EXPECTED_COMMIT" ]; then
  echo "ERROR: commit 不符" >&2
  echo "  expected: $EXPECTED_COMMIT" >&2
  echo "  actual  : $ACTUAL" >&2
  exit 1
fi
echo "  commit 校验通过"

# 去掉 .git，省空间也避免被 Tuist / 打包脚本扫到；改用戳文件记录已校验的 commit
rm -rf "$TARGET/.git"
printf '%s\n' "$ACTUAL" > "$TARGET/.commit"

if [ ! -f "$TARGET/hw/goldfish_pipe.c" ]; then
  echo "ERROR: 找不到 hw/goldfish_pipe.c —— 源码结构不符预期" >&2
  exit 1
fi

echo "== goldfish 设备模型"
ls "$TARGET/hw/" | grep '^goldfish' | sed 's/^/  /'

echo
echo "OK: $TARGET"
echo "    构建入口是 android-configure.sh（不是上游 configure）"
