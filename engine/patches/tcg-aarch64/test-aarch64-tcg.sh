#!/usr/bin/env bash
# 编译并执行 aarch64 TCG 后端的代码生成自测。
set -euo pipefail
P="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
Q="${1:-/workspace/iOiEmulator/engine/vendor/qemu-android-4.0.4_r2.1}"
CONFIG=/tmp/a64inc
mkdir -p "$CONFIG"
cat > "$CONFIG/config-host.h" <<'CFG'
#define HOST_LONG_BITS 64
#define CONFIG_BYTESWAP_H 1
#define CONFIG_FNMATCH 1
#define CONFIG_SLIRP 1
#define CONFIG_SKINS 1
#define CONFIG_TRACE 1
#define CONFIG_FDATASYNC 1
#define CONFIG_NAND_LIMITS 1
#define QEMU_VERSION "0.10.50"
#define QEMU_PKGVERSION "Android"
#define CONFIG_IOVEC 1
#define CONFIG_LINUX 1
#define CONFIG_POSIX 1
#define CONFIG_ANDROID 1
#define CONFIG_MADVISE 1
CFG
INC="-I$CONFIG -I$Q -I$Q/tcg -I$Q/tcg/aarch64 -I$Q/target-arm -I$Q/fpu -I$Q/android/config/target-arm"
DEF="-DNEED_CPU_H -DTARGET_ARM=1 -DCONFIG_SOFTFLOAT=1 -DCONFIG_SOFTMMU=1"
aarch64-linux-gnu-gcc -O1 -g -fno-stack-protector -c "$Q/tcg/tcg.c" -o /tmp/tcg_a64.o $INC $DEF
aarch64-linux-gnu-gcc -O1 -g -fno-stack-protector "$P/test_tcg.c" /tmp/tcg_a64.o -o /tmp/test_tcg_a64 $INC $DEF -static
for t in add sub and setcond shr qemu_ld8u; do
  qemu-aarch64-static /tmp/test_tcg_a64 "$t"
done
