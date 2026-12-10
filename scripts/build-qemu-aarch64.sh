#!/usr/bin/env bash
# 在 aarch64 主机上完整交叉编译 QEMU1（Android 4.0.4 分支），产出核心静态库。
#
# 这是路线 A 的收口脚本：把 aarch64 TCG 后端补丁落到 vendor 树，用 aarch64
# 交叉工具链跑 android-configure.sh，然后 make 出 emulator-target-arm.a 等核心库。
#
# 前置条件（Linux 宿主）：
#   sudo apt-get install gcc-aarch64-linux-gnu g++-aarch64-linux-gnu qemu-user-static
#
# 用法：
#   bash scripts/build-qemu-aarch64.sh            # 应用补丁 + configure + make
#   bash scripts/build-qemu-aarch64.sh --verify   # 额外验证 aarch64 后端符号
#   bash scripts/build-qemu-aarch64.sh --bridge   # 连同 iOS 宿主 ABI 接线一起编译
#   CLEAN=1 bash scripts/build-qemu-aarch64.sh    # 从干净状态重来
#
# 说明：这里产出的是 **Linux aarch64** 的核心库，用来证明「0.13 + aarch64 后端
# 能完整编过并链接」。它不能直接塞进 iOS App —— iOS 那一步还需要 Xcode 的
# arm64-apple-ios 工具链与 iOS SDK，以及 vl-android.c 主循环、O_DIRECT 等改造。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QEMU="$ROOT/engine/vendor/qemu-android-4.0.4_r2.1"
PATCH="$ROOT/engine/patches/tcg-aarch64/apply.sh"
PREFIX="${CROSS_PREFIX:-aarch64-linux-gnu-}"

fail() { echo "ERROR: $*" >&2; exit 1; }

# 1) 前置工具链
for tool in "${PREFIX}gcc" "${PREFIX}g++" "${PREFIX}ar" qemu-aarch64-static 2to3 python3; do
  command -v "$tool" >/dev/null 2>&1 || fail "缺少 $tool（见脚本头部的前置条件）"
done
[ -f "$QEMU/tcg/tcg.c" ] || fail "未找到 QEMU1 源码，先跑 scripts/fetch-engine.sh"

MODE="${1:-}"

# 2) 应用补丁（幂等）
echo "== 1/3 应用 aarch64 TCG 补丁"
bash "$PATCH" "$QEMU" >/dev/null
if [ "$MODE" = "--bridge" ]; then
  echo "== 1/3 应用 iOS 宿主 ABI 接线补丁"
  bash "$ROOT/engine/patches/ios-wiring/apply.sh" "$QEMU" >/dev/null
fi

# 3）configure
if [ "${CLEAN:-0}" = "1" ]; then
  rm -rf "$QEMU/objs"
fi
if [ ! -f "$QEMU/objs/config.make" ]; then
  echo "== 2/3 android-configure.sh --cross-aarch64"
  (cd "$QEMU" && ./android-configure.sh --cross-aarch64 --ignore-audio --no-gles)
else
  echo "== 2/3 已配置，跳过 configure（CLEAN=1 可强制重来）"
fi

# --bridge 时把 CONFIG_IOS_BRIDGE 注入 CFLAGS（覆盖所有编译单元，含 target lib）
if [ "$MODE" = "--bridge" ]; then
  BRIDGE_FLAG="-DCONFIG_IOS_BRIDGE=1 -I$QEMU/ios_bridge"
  if ! grep -q "CONFIG_IOS_BRIDGE" "$QEMU/objs/config.make"; then
    CFL=$(grep '^CFLAGS' "$QEMU/objs/config.make" | sed 's/^CFLAGS *:= *//')
    sed -i "s|^CFLAGS.*|CFLAGS      := $CFL $BRIDGE_FLAG|" "$QEMU/objs/config.make"
  fi
fi

# 4) 编译核心静态库 + qemu-android-arm 核心可执行
echo "== 3/3 make 核心库${MODE:+ ($MODE)}"
if [ "$MODE" = "--bridge" ]; then
  (cd "$QEMU" && make -j"${JOBS:-4}" IOS_BRIDGE=1 objs/qemu-android-arm)
else
  (cd "$QEMU" && make -j"${JOBS:-4}" objs/qemu-android-arm)
fi

LIB="$QEMU/objs/libs/emulator-target-arm.a"
BIN="$QEMU/objs/qemu-android-arm"
[ -f "$LIB" ] || fail "未产出 $LIB"
[ -f "$BIN" ] || fail "未产出 $BIN"

echo "AARCH64_QEMU_LIB=$LIB ($(du -h "$LIB" | cut -f1))"
echo "AARCH64_QEMU_BIN=$BIN ($(du -h "$BIN" | cut -f1))"
file "$BIN" | sed 's/^/  /'

if [ "$MODE" = "--verify" ] || [ "$MODE" = "--bridge" ]; then
  echo "== 验证 aarch64 后端符号"
  aarch64-linux-gnu-nm "$LIB" | grep -E "aarch64_op_defs|tcg_cond_to_aarch64|tcg_target_reg_alloc_order" \
    || fail "静态库中找不到 aarch64 TCG 后端符号"
  echo "AARCH64_BACKEND_SYMBOLS=OK"
fi
if [ "$MODE" = "--bridge" ]; then
  echo "== 验证宿主 ABI 接线符号"
  aarch64-linux-gnu-nm "$BIN" | grep -E "qemu_ios_glue_on_frame|qemu_ios_glue_pump_events|qemu_ios_vm_started|qemu_ios_vm_stopped" \
    || fail "找不到宿主 ABI 接线符号"
  echo "IOS_BRIDGE_SYMBOLS=OK"
fi

echo "AARCH64_QEMU_BUILD=PASS"
