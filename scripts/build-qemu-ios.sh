#!/usr/bin/env bash
# 用 Xcode 的 arm64-apple-ios 工具链交叉编译 QEMU1 核心库，产出
# engine/prebuilt/libqemu-arm.a —— 这是 build-engine.sh --check 里 BLOCKERS=1 的唯一来源。
#
# 只能在 macOS + Xcode 上跑；本地 Linux 开发机请用 build-qemu-aarch64.sh 做
# 「后端能否编过」的等价验证。本脚本编排：
#   ① 生成 xcrun wrapper（cc/ar/ranlib）——configure 把 $CC 当单条命令调用，
#      带空格的 xcrun 参数不可靠，故用 wrapper 文件。
#   ② 依次应用 tcg-aarch64 / ios-wiring / ios-cross 三个幂等补丁。
#   ③ android-configure.sh --cross-ios 生成 darwin-aarch64 配置（跳过执行型探针）。
#   ④ make 静态库目标（不链接可执行：iOS 禁止运行任意代码且 main 在 Swift 侧）。
#   ⑤ 把 emulator-{target-arm,libqemu,common,libelff}.a 合并成 libqemu-arm.a。
#
# 用法：
#   bash scripts/build-qemu-ios.sh --diagnose          # 首次诊断：收集编译错误，失败不中断后续分析
#   bash scripts/build-qemu-ios.sh                     # 正式构建：任何一步失败即退出
#   IOS_PREFIX=/path/to/prefix bash scripts/build-qemu-ios.sh
#   CLEAN=1 bash scripts/build-qemu-ios.sh             # 清理 objs 从零构建
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# QEMU_DIR 可由调用方覆盖：CI 里 fetch-engine.sh 用 ENGINE_DEST=$WORK/engine，
# 源码实际落在 $WORK/engine/qemu-android-4.0.4_r2.1，而非默认 engine/vendor。
QEMU="${QEMU_DIR:-$ROOT/engine/vendor/qemu-android-4.0.4_r2.1}"
OUT="$ROOT/engine/prebuilt"
WORK="${WORK:-$ROOT/.engine-work}"
IOS_PREFIX="${IOS_PREFIX:-$WORK/sysroot/prefix}"
TOOLCHAIN="$WORK/ios-toolchain"
LOG_DIR="$WORK/ios-core-logs"
MODE="${1:-}"

fail() { echo "ERROR: $*" >&2; exit 1; }

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: iOS 交叉编译只能在 macOS 上运行（当前 $(uname -s)）" >&2
  echo "  本地 Linux 请改用: bash scripts/build-qemu-aarch64.sh --verify" >&2
  exit 2
fi
command -v xcrun >/dev/null 2>&1 || fail "找不到 xcrun，需要 macOS + Xcode"
[ -f "$QEMU/tcg/tcg.c" ] || fail "未找到 QEMU1 源码，先跑 bash scripts/fetch-engine.sh"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SDKVER="$(xcrun --sdk iphoneos --show-sdk-version)"
MIN_IOS="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"
mkdir -p "$OUT" "$TOOLCHAIN" "$LOG_DIR"

echo "== iOS 核心库构建环境 =="
echo "  macOS     : $(sw_vers -productVersion) / $(uname -m)"
echo "  iphoneos  : $SDKVER"
echo "  min iOS   : $MIN_IOS"
echo "  deps      : $IOS_PREFIX"
echo "  mode      : ${MODE:-build}"
echo

# ---- ① 生成工具链 wrapper -------------------------------------------------------
# wrapper 内固化 -arch/-isysroot/-miphoneos-version-min；configure 把 $CC 当
# 单条命令调用，直接写带空格的 xcrun 参数会解析错。
cc_wrap="$TOOLCHAIN/ios-qemu-cc"
ar_wrap="$TOOLCHAIN/ios-qemu-ar"
ranlib_wrap="$TOOLCHAIN/ios-qemu-ranlib"
cat > "$cc_wrap" <<EOF
#!/bin/sh
exec xcrun --sdk iphoneos clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min=$MIN_IOS "\$@"
EOF
cat > "$ar_wrap" <<EOF
#!/bin/sh
exec xcrun --sdk iphoneos ar "\$@"
EOF
cat > "$ranlib_wrap" <<EOF
#!/bin/sh
exec xcrun --sdk iphoneos ranlib "\$@"
EOF
chmod +x "$cc_wrap" "$ar_wrap" "$ranlib_wrap"
export IOS_AR="$ar_wrap"
echo "== 工具链 wrapper =="
echo "  CC     : $cc_wrap"
echo "  AR     : $ar_wrap"
echo "  RANLIB : $ranlib_wrap"
"$cc_wrap" --version | head -1

# 依赖 prefix 必须存在（glib/pixman 头与库）。诊断模式允许缺失，只报 warning。
if [ ! -d "$IOS_PREFIX/include/glib-2.0" ]; then
  echo "::warning::iOS 依赖 prefix 不完整（${IOS_PREFIX}），编译很可能在 glib 头文件处失败"
fi

# ---- ② 应用补丁 -----------------------------------------------------------------
echo "== 应用补丁（幂等）=="
bash "$ROOT/engine/patches/tcg-aarch64/apply.sh" "$QEMU" >/dev/null
bash "$ROOT/engine/patches/ios-wiring/apply.sh" "$QEMU" >/dev/null
bash "$ROOT/engine/patches/ios-cross/apply.sh" "$QEMU" >/dev/null
bash "$ROOT/engine/patches/ios-jit/apply.sh" "$QEMU" >/dev/null
echo "  tcg-aarch64 + ios-wiring + ios-cross + ios-jit = OK"

# Python2 脚本转 Python3（幂等）
for py in android/tools/gen-hw-config.py gen-charmap.py gen-skin.py; do
  f="$QEMU/$py"
  [ -f "$f" ] || continue
  python3 "$(command -v 2to3 || echo /usr/bin/2to3)" -w -n --no-diffs "$f" >/dev/null 2>&1 || true
done

# ---- ③ configure ----------------------------------------------------------------
if [ "${CLEAN:-0}" = "1" ]; then
  rm -rf "$QEMU/objs"
fi
CFG_LOG="$LOG_DIR/configure.log"
echo "== configure --cross-ios =="
if (cd "$QEMU" && ./android-configure.sh \
      --cross-ios="$cc_wrap" \
      --ios-prefix="$IOS_PREFIX" \
      --ignore-audio --no-gles) >"$CFG_LOG" 2>&1; then
  echo "  configure OK"
else
  echo "::error::configure 失败，日志末 30 行："
  tail -30 "$CFG_LOG" | sed 's/^/    /'
  [ "$MODE" = "--diagnose" ] || exit 1
fi

# ---- ③b 打开宿主 ABI 桥接（CONFIG_IOS_BRIDGE）---------------------------------
# ios-wiring 补丁把显示取帧/输入注入/运行态的 hook 都用 #ifdef CONFIG_IOS_BRIDGE
# 包住，并把 engine/host/qemu_ios_{ui,glue}.c 拷进 ios_bridge/。默认不打开，
# 所以要把宏注入 config.make 的 CFLAGS（覆盖所有编译单元），并在 make 时传
# IOS_BRIDGE=1 让 emulator-libqemu 目标把 bridge 源编进去。这样才能产出
# Swift 桥接（EngineLinked/QemuEngineBridge.swift）所需的 qemu_ios_* 符号。
if [ -f "$QEMU/objs/config.make" ]; then
  if ! grep -q 'CONFIG_IOS_BRIDGE' "$QEMU/objs/config.make"; then
    CFL=$(grep '^CFLAGS' "$QEMU/objs/config.make" | sed 's/^CFLAGS *:= *//')
    BRIDGE_FLAG="-DCONFIG_IOS_BRIDGE=1 -I$QEMU/ios_bridge"
    sed -i.bak "s|^CFLAGS.*|CFLAGS      := $CFL $BRIDGE_FLAG|" "$QEMU/objs/config.make"
    rm -f "$QEMU/objs/config.make.bak"
    echo "  已注入 CONFIG_IOS_BRIDGE 到 config.make"
  else
    echo "  CONFIG_IOS_BRIDGE 已在 config.make"
  fi
else
  echo "::warning::config.make 不存在，无法注入 CONFIG_IOS_BRIDGE"
fi

# ---- ④ make 静态库 --------------------------------------------------------------
MAKE_LOG="$LOG_DIR/make.log"
echo "== make 核心静态库（含 IOS_BRIDGE，日志: ${MAKE_LOG}）=="
MAKE_TARGETS="objs/libs/emulator-target-arm.a objs/libs/emulator-libqemu.a objs/libs/emulator-common.a objs/libs/emulator-libelff.a objs/libs/emulator-main-arm.a"
MAKE_RC=0
if (cd "$QEMU" && make -j"${JOBS:-3}" IOS_BRIDGE=1 $MAKE_TARGETS) >"$MAKE_LOG" 2>&1; then
  echo "  make OK"
else
  MAKE_RC=1
  echo "::warning::make 失败（诊断模式继续收集错误）"
fi

# 无论成败都统计错误，写一份诊断摘要
python3 - "$MAKE_LOG" "$LOG_DIR/error-summary.txt" <<'PY'
import re, sys, pathlib
log = pathlib.Path(sys.argv[1]); out = pathlib.Path(sys.argv[2])
lines = log.read_text(errors='replace').splitlines() if log.exists() else []
errs = [l for l in lines if re.search(r'error:|fatal error:|undefined reference|No such file or directory', l, re.I)]
with out.open('w') as f:
    f.write(f"make 错误行数: {len(errs)}\n")
    for l in errs[:80]:
        f.write(l + "\n")
print(f"MAKE_ERROR_LINES={len(errs)}")
PY
tail -5 "$LOG_DIR/error-summary.txt" | sed 's/^/  /'

# ---- ⑤ 合并静态库 ---------------------------------------------------------------
LIBS="$QEMU/objs/libs"
TARGET="$OUT/libqemu-arm.a"
if [ "$MAKE_RC" -eq 0 ] && [ -f "$LIBS/emulator-target-arm.a" ] && [ -f "$LIBS/emulator-main-arm.a" ]; then
  echo "== 合并 libqemu-arm.a =="
  rm -f "$TARGET"
  # ar 不能把多个 .a 直接当成员（会嵌套而非展开），需各自展开再重新归档。
  # 重要：不同库存在同名 .o（例如 android/utils/debug.c 与 slirp-android/debug.c
  # 都产出 debug.o，android/console.c 与根目录 console.c 都产出 console.o）。
  # 若展开到同一目录，后展开者会覆盖前者，导致 derror / path_exists /
  # control_console_start 等符号凭空消失（IPA 链接报 undefined symbol）。
  # 因此每个库展开到独立子目录，并给成员加库名前缀保证全局唯一。
  # cctools ar 对长成员名使用 #1/<len> 扩展格式，Xcode ld 完全支持。
  MERGE="$(mktemp -d)"
  for a in emulator-main-arm emulator-libelff emulator-common emulator-libqemu emulator-target-arm; do
    SUB="$MERGE/$a"
    mkdir -p "$SUB"
    (cd "$SUB" && xcrun --sdk iphoneos ar x "$LIBS/$a.a")
    for o in "$SUB"/*.o; do
      [ -e "$o" ] || continue
      mv "$o" "$SUB/${a}_$(basename "$o")"
    done
  done
  OBJS=$(find "$MERGE" -name '*.o' | sort)
  xcrun --sdk iphoneos ar rcs "$TARGET" $OBJS
  xcrun --sdk iphoneos ranlib "$TARGET"
  rm -rf "$MERGE"
  lipo -info "$TARGET"
  echo "LIBQEMU_ARM_IOS=$TARGET ($(du -h "$TARGET" | cut -f1))"
  echo "IOS_CORE_BUILD=PASS"
else
  echo "IOS_CORE_BUILD=INCOMPLETE"
  if [ "$MODE" != "--diagnose" ]; then
    echo "::error::核心库未产出，详见 $MAKE_LOG"
    exit 1
  fi
fi

# 诊断模式总是成功退出，方便 CI 上传日志供分析
echo "DIAGNOSE_LOG_DIR=$LOG_DIR"
