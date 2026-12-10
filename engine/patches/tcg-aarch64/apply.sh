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
PY

echo "AARCH64_TCG_APPLIED=$QEMU_DIR"
