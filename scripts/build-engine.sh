#!/usr/bin/env bash
# 构建引擎宿主 ABI 层（libqemu_ios_host.a）。
#
# 用法：
#   bash scripts/build-engine.sh --self-test   # Linux / macOS 本地验证，不需要 Xcode
#   bash scripts/build-engine.sh --ios         # 需要 Xcode，产出 arm64 iphoneos 静态库
#   bash scripts/build-engine.sh --check       # 只报告 QEMU 核心是否具备编译条件
#
# 注意：本脚本**只**构建宿主 ABI 层。QEMU 核心的 aarch64 移植尚未完成，
# 因此不会产出 libqemu-arm.a，也不会把 App 伪装成「引擎已链接」。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_DIR="$ROOT/engine/host"
OUT_DIR="$ROOT/engine/prebuilt"
mkdir -p "$OUT_DIR"

CC_BIN="${CC:-clang}"

self_test() {
  local tmp
  tmp="$(mktemp -d)"
  "$CC_BIN" -std=c11 -Wall -Wextra -Werror \
    "$HOST_DIR/qemu_ios_ui.c" \
    "$HOST_DIR/qemu_ios_glue.c" \
    "$HOST_DIR/test_qemu_ios_ui.c" \
    "$HOST_DIR/test_user_events_stub.c" \
    -o "$tmp/test" -lpthread
  "$tmp/test"
  rm -rf "$tmp"
  echo "HOST_ABI_SELF_TEST=PASS"
}

build_ios() {
  if ! command -v xcrun >/dev/null 2>&1; then
    echo "ERROR: --ios 需要 macOS + Xcode（xcrun 不在 PATH 中）" >&2
    exit 2
  fi
  local sdk clang_bin
  sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
  clang_bin="$(xcrun --find clang)"

  local obj="$OUT_DIR/qemu_ios_ui.o" obj2="$OUT_DIR/qemu_ios_glue.o"
  "$clang_bin" -std=c11 -O2 -fPIC -fvisibility=hidden \
    -arch arm64 -miphoneos-version-min=15.0 -isysroot "$sdk" \
    -I"$HOST_DIR" -c "$HOST_DIR/qemu_ios_ui.c" -o "$obj"
  "$clang_bin" -std=c11 -O2 -fPIC -fvisibility=hidden \
    -arch arm64 -miphoneos-version-min=15.0 -isysroot "$sdk" \
    -I"$HOST_DIR" -c "$HOST_DIR/qemu_ios_glue.c" -o "$obj2"
  rm -f "$OUT_DIR/libqemu_ios_host.a"
  ar rcs "$OUT_DIR/libqemu_ios_host.a" "$obj" "$obj2"
  echo "HOST_ABI_IOS_LIB=$OUT_DIR/libqemu_ios_host.a"
  file "$OUT_DIR/libqemu_ios_host.a"
}

check_readiness() {
  local blockers=0
  echo "== 引擎就绪检查 =="
  echo "-- host ABI 源码：$(test -f "$HOST_DIR/qemu_ios_ui.c" && echo OK || echo MISSING)"

  local qemu_src="$ROOT/engine/vendor/qemu-android-4.0.4_r2.1"
  if [ -d "$qemu_src" ]; then
    echo "-- QEMU1 源码：OK ($qemu_src)"
  else
    echo "-- QEMU1 源码：MISSING（先跑 bash scripts/fetch-engine.sh）"
    blockers=$((blockers + 1))
  fi

  # 决定性阻塞：AOSP 4.0.4 的 QEMU1 只有 32 位 ARM host 的 TCG 后端；
  # iOS 15 只允许 arm64 且不允许 32 位进程，所以必须补 tcg/aarch64。
  if [ -d "$qemu_src/tcg/aarch64" ]; then
    echo "-- tcg/aarch64 后端：OK"
  else
    echo "-- tcg/aarch64 后端：MISSING —— QEMU 0.13 只有 tcg/arm(32bit)/i386/x86_64/ppc/sparc"
    echo "   iOS 15 是 arm64-only，32 位宿主二进制无法安装；这是硬阻塞。"
    blockers=$((blockers + 1))
  fi

  # QEMU1 核心的 aarch64 交叉编译产物（证明后端可完整编过并链接）。
  # 注意：这是 Linux aarch64 库，不是 iOS arm64 库，不能据此声称 App 可链接。
  local core_lib="$qemu_src/objs/libs/emulator-target-arm.a"
  if [ -f "$core_lib" ]; then
    echo "-- QEMU1 aarch64 核心库：OK ($core_lib, 交叉编译验证用)"
  else
    echo "-- QEMU1 aarch64 核心库：MISSING —— 跑 bash scripts/build-qemu-aarch64.sh"
  fi

  if [ -f "$ROOT/engine/prebuilt/libqemu-arm.a" ]; then
    echo "-- libqemu-arm.a (iOS arm64)：OK"
  else
    echo "-- libqemu-arm.a (iOS arm64)：MISSING —— App 仍以 SHELL_ONLY 构建（如实标注）"
    echo "   核心库已能交叉编过；但 iOS 链接还需 Xcode/iOS SDK + 主循环与 O_DIRECT 等改造。"
    blockers=$((blockers + 1))
  fi

  echo "BLOCKERS=$blockers"
  [ "$blockers" -eq 0 ]
}

case "${1:---self-test}" in
  --self-test) self_test ;;
  --ios)       build_ios; check_readiness || true ;;
  --check)     check_readiness ;;
  *)
    echo "用法: $0 [--self-test|--ios|--check]" >&2
    exit 64
    ;;
esac
