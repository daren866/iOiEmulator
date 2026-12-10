#!/usr/bin/env bash
# 把 aarch64 TCG 后端应用到 scripts/fetch-engine.sh 拉下来的 QEMU1 源码树。
# 幂等：重复执行只会覆盖 tcg/aarch64/，文本改动先检查再写入。
set -euo pipefail

PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU_DIR="${1:-$(cd "$PATCH_DIR/../../.." && pwd)/engine/vendor/qemu-android-4.0.4_r2.1}"

if [ ! -f "$QEMU_DIR/tcg/tcg.c" ]; then
  echo "ERROR: 不是 QEMU1 源码树: $QEMU_DIR" >&2
  exit 2
fi

mkdir -p "$QEMU_DIR/tcg/aarch64"
cp "$PATCH_DIR/tcg-target.h" "$QEMU_DIR/tcg/aarch64/tcg-target.h"
cp "$PATCH_DIR/tcg-target.c" "$QEMU_DIR/tcg/aarch64/tcg-target.c"

python3 - "$QEMU_DIR" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])

def patch(rel, old, new):
    p = root / rel
    s = p.read_text()
    if new in s:
        return
    if old not in s:
        raise SystemExit(f"patch anchor missing in {rel}: {old[:60]!r}")
    p.write_text(s.replace(old, new, 1))
    print("patched", rel)

# env 必须固定在 x19；与 tcg-target.h 的 TCG_AREG0 一致。
patch("dyngen-exec.h",
      '#elif defined(__arm__)\n#define AREG0 "r7"',
      '#elif defined(__arm__)\n#define AREG0 "r7"\n'
      '#elif defined(__aarch64__)\n#define AREG0 "x19"')

# Makefile.target 选择 tcg/<arch> 后端目录。
patch("Makefile.target",
      'ifeq ($(HOST_ARCH),x86_64)\n  TCG_TARGET := i386\nendif',
      'ifeq ($(HOST_ARCH),x86_64)\n  TCG_TARGET := i386\nendif\n'
      'ifeq ($(HOST_ARCH),aarch64)\n  TCG_TARGET := aarch64\nendif')

# 通用 Makefile 里按 host 选反汇编器；aarch64 不需要新增。

# --- configure：新增 --cross-aarch64 模式 -------------------------------------
# 这个 QEMU1 的 configure 假设「编译机 == 运行机」，探针会编译并**执行**小程序。
# aarch64 交叉编译时要把执行交给 qemu-user，否则探针全部失败。
patch("android/build/common.sh",
      '    $TMPE\n}',
      '    ${RUNNER} "$TMPE"\n}')

patch("android-configure.sh",
      'OPTION_MINGW=no\n',
      'OPTION_MINGW=no\n'
      'OPTION_CROSS_AARCH64=no\n'
      'CROSS_PREFIX=aarch64-linux-gnu-\n')

patch("android-configure.sh",
      '  --arch=*) TARGET_ARCH=$optarg\n  ;;',
      '  --arch=*) TARGET_ARCH=$optarg\n  ;;\n'
      '  --cross-aarch64)\n'
      '    OPTION_CROSS_AARCH64=yes\n'
      '  ;;\n'
      '  --cross-aarch64=*)\n'
      '    OPTION_CROSS_AARCH64=yes\n'
      '    CROSS_PREFIX=$optarg\n'
      '  ;;')

# 覆盖 uname 探测结果：CPU/OS 必须在 force_32bit_binaries 与 TARGET_OS=$OS 之前定好。
patch("android-configure.sh",
      '# we only support generating 32-bit binaris on 64-bit systems.',
      'if [ "$OPTION_CROSS_AARCH64" = "yes" ] ; then\n'
      '    CPU=aarch64\n'
      '    OS=linux-aarch64\n'
      '    HOST_OS=linux\n'
      '    HOST_ARCH=aarch64\n'
      '    compute_host_tag\n'
      '    CC=${CROSS_PREFIX}gcc\n'
      '    AR=${CROSS_PREFIX}ar\n'
      '    LD=$CC\n'
      '    OPTION_CC=$CC\n'
      '    # Ubuntu 交叉 GCC 默认开 PIE + stack-protector；QEMU1 的老代码与之冲突。\n'
      '    CFLAGS="$CFLAGS -fno-stack-protector -fno-pie"\n'
      '    LDFLAGS="$LDFLAGS -no-pie"\n'
      '    RUNNER=qemu-aarch64-static\n'
      '    if [ -d /usr/aarch64-linux-gnu ] ; then\n'
      '        RUNNER="$RUNNER -L /usr/aarch64-linux-gnu"\n'
      '    fi\n'
      '    echo "CrossAArch64: CC=$CC AR=$AR RUNNER=$RUNNER"\n'
      'fi\n\n'
      '# we only support generating 32-bit binaris on 64-bit systems.')

# CONFIG_CPU 用大写，生成 HOST_AARCH64 而不是 HOST_aarch64。
patch("android-configure.sh",
      '    x86_64) CONFIG_CPU=X86_64\n    ;;',
      '    x86_64) CONFIG_CPU=X86_64\n    ;;\n'
      '    aarch64) CONFIG_CPU=AARCH64\n    ;;')

# 2to3 不会把 open(...,"wb") 改成文本模式，写 str 会 TypeError。
patch("android/tools/gen-hw-config.py",
      '    out = open(targetFile,"wb")',
      '    out = open(targetFile,"w")')

# aarch64 本身就是 64 位，不能再加 -m32。
patch("Makefile.android",
      '  ifneq ($(HOST_ARCH),x86_64)\n    MY_CFLAGS += -m32\n    MY_LDLIBS += -m32\n  endif',
      '  ifneq ($(filter $(HOST_ARCH),x86_64 aarch64),$(HOST_ARCH))\n'
      '    MY_CFLAGS += -m32\n    MY_LDLIBS += -m32\n  endif')
PY

# QEMU1 的代码生成脚本还是 Python 2 语法，本机只有 Python 3。
# 2to3 是幂等的：已转换过的脚本再跑一次只会报 "No changes"。
for py in android/tools/gen-hw-config.py gen-charmap.py gen-skin.py; do
  f="$QEMU_DIR/$py"
  [ -f "$f" ] || continue
  2to3 -w -n --no-diffs "$f" >/dev/null 2>&1 || true
done
echo "PY2TO3_DONE"

echo "AARCH64_TCG_APPLIED=$QEMU_DIR"
