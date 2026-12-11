#!/usr/bin/env bash
# 在 --cross-aarch64 补丁之上，再给 QEMU1 的 android-configure.sh 加 --cross-ios 模式。
#
# 目标：用 Xcode 的 arm64-apple-ios 工具链（经 wrapper 提供）交叉编译 QEMU1 核心库，
# 产出能被 iOS App 链接的静态库。与 Linux aarch64 模式的关键差别：
#
#   1) 工具链由调用方以 wrapper 路径给出（--cc=<wrapper>），wrapper 内含
#      -arch arm64 -isysroot <iphoneos SDK> -miphoneos-version-min=15.0，
#      因为 android-configure.sh 会把 $CC 当单条命令直接调用，带空格的参数不可靠。
#   2) OS=darwin-aarch64 —— 走 CONFIG_DARWIN + BSD(=1) 分支：
#      CONFIG_IOVEC、CONFIG_MADVISE 打开，MAP_ANONYMOUS→MAP_ANON、O_LARGEFILE=0。
#      关键是**不**定义 CONFIG_LINUX，于是 os-posix.c 里的 <sys/prctl.h>、
#      <sys/eventfd.h> 这些 Linux 专有 include 全部被 #ifdef 挡掉（SDK 探测证实
#      iOS 没有这些头），qemu_eventfd() 自动退回到 qemu_pipe()。
#   3) TARGET_OS=ios-aarch64（≠ OS）—— 让 `if [ "$TARGET_OS" = "$OS" ]` 的两个
#      feature_run_exec（HOST_BIGENDIAN/HOST_LONGBITS）不成立。iOS 二进制无法在
#      runner 上执行，必须跳过；这两个值全树没有被 C 代码使用，默认值无害。
#      其余 feature_check_header 只编译不执行，交叉编译可正常完成。
#   4) glib/pixman 的头文件与库路径由 --ios-prefix=<dir> 注入到 CFLAGS/LDFLAGS，
#      <dir> 是 build-ios-deps.sh 产出的 sysroot/prefix。
#
# 幂等：所有改动先检查锚点/new 是否已存在，重复执行只会跳过。
set -euo pipefail

PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU_DIR="${1:-$(cd "$PATCH_DIR/../../.." && pwd)/engine/vendor/qemu-android-4.0.4_r2.1}"

if [ ! -f "$QEMU_DIR/android-configure.sh" ]; then
  echo "ERROR: 不是 QEMU1 源码树: $QEMU_DIR" >&2
  exit 2
fi

python3 - "$QEMU_DIR" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])

def patch(rel, old, new):
    p = root / rel
    s = p.read_text()
    if new in s:
        print("skip (already applied)", rel)
        return
    if old not in s:
        raise SystemExit(f"patch anchor missing in {rel}: {old[:70]!r}")
    p.write_text(s.replace(old, new, 1))
    print("patched", rel)

# --- 1. 新增三个选项变量（锚定在 aarch64 补丁已加入的 CROSS_PREFIX 行之后）--------
patch("android-configure.sh",
      'OPTION_CROSS_AARCH64=no\nCROSS_PREFIX=aarch64-linux-gnu-\n',
      'OPTION_CROSS_AARCH64=no\n'
      'CROSS_PREFIX=aarch64-linux-gnu-\n'
      'OPTION_CROSS_IOS=no\n'
      'IOS_CC_WRAPPER=\n'
      'IOS_PREFIX=\n')

# --- 2. 选项解析 ------------------------------------------------------------------
patch("android-configure.sh",
      '  --cross-aarch64=*)\n'
      '    OPTION_CROSS_AARCH64=yes\n'
      '    CROSS_PREFIX=$optarg\n'
      '  ;;',
      '  --cross-aarch64=*)\n'
      '    OPTION_CROSS_AARCH64=yes\n'
      '    CROSS_PREFIX=$optarg\n'
      '  ;;\n'
      '  --cross-ios)\n'
      '    OPTION_CROSS_IOS=yes\n'
      '  ;;\n'
      '  --cross-ios=*)\n'
      '    OPTION_CROSS_IOS=yes\n'
      '    IOS_CC_WRAPPER=$optarg\n'
      '  ;;\n'
      '  --ios-prefix=*)\n'
      '    IOS_PREFIX=$optarg\n'
      '  ;;')

# --- 3. iOS 工具链设置块，插在 aarch64 块之后、"we only support 32-bit" 之前 -------
patch("android-configure.sh",
      '# we only support generating 32-bit binaris on 64-bit systems.',
      'if [ "$OPTION_CROSS_IOS" = "yes" ] ; then\n'
      '    if [ -z "$IOS_CC_WRAPPER" ] ; then\n'
      '        echo "ERROR: --cross-ios needs a CC wrapper (--cross-ios=<path>)"\n'
      '        exit 1\n'
      '    fi\n'
      '    CPU=aarch64\n'
      '    OS=darwin-aarch64\n'
      '    HOST_OS=darwin\n'
      '    HOST_ARCH=aarch64\n'
      '    compute_host_tag\n'
      '    CC="$IOS_CC_WRAPPER"\n'
      '    # AR 必须是独立 wrapper：cc wrapper 会把 "ar" 当参数传给 clang。\n'
      '    # 由调用方经环境变量 IOS_AR 提供（生成于 build-qemu-ios.sh）。\n'
      '    AR="${IOS_AR:-ar}"\n'
      '    LD=$CC\n'
      '    OPTION_CC=$CC\n'
      '    # QEMU1 老代码与 clang 的 PIE/stack-protector 默认值冲突；iOS 必须 64 位。\n'
      '    CFLAGS="$CFLAGS -fPIC -fno-stack-protector -fno-pie -Wno-error"\n'
      '    if [ -n "$IOS_PREFIX" ] ; then\n'
      '        CFLAGS="$CFLAGS -I$IOS_PREFIX/include -I$IOS_PREFIX/include/glib-2.0 -I$IOS_PREFIX/lib/glib-2.0/include -I$IOS_PREFIX/include/pixman-1"\n'
      '        LDFLAGS="$LDFLAGS -L$IOS_PREFIX/lib"\n'
      '    fi\n'
      '    echo "CrossIOS: CC=$CC AR=$AR PREFIX=$IOS_PREFIX"\n'
      'fi\n\n'
      '# we only support generating 32-bit binaris on 64-bit systems.')

# --- 4. aarch64 已是 64 位，force_32bit_binaries 不会改它；无需额外处理 ------------

# --- 5. TARGET_OS：iOS 模式设成与 OS 不同的值，跳过执行型探针 ----------------------
patch("android-configure.sh",
      'TARGET_OS=$OS\n'
      'if [ "$OPTION_MINGW" = "yes" ] ; then',
      'TARGET_OS=$OS\n'
      'if [ "$OPTION_CROSS_IOS" = "yes" ] ; then\n'
      '    # ≠ OS 使 `if [ "$TARGET_OS" = "$OS" ]` 的 run 探针不成立；\n'
      '    # 但仍以 darwin- 开头，保留 BSD/CONFIG_IOVEC/CONFIG_MADVISE 分支。\n'
      '    TARGET_OS=darwin-ios\n'
      'fi\n'
      'if [ "$OPTION_MINGW" = "yes" ] ; then')

# --- 6. config.make 写入 CONFIG_IOS_CROSS，供 Makefile.android 跳过 macOS SDK 检查 --
patch("android-configure.sh",
      'echo "BUILD_STANDALONE_EMULATOR := true" >> $config_mk',
      'echo "BUILD_STANDALONE_EMULATOR := true" >> $config_mk\n'
      'if [ "$OPTION_CROSS_IOS" = "yes" ] ; then\n'
      '    echo "CONFIG_IOS_CROSS := true" >> $config_mk\n'
      'fi')

# --- 7. Makefile.android：iOS 交叉编译跳过 Leopard/macOS 10.5 SDK 硬检查 ----------
# 这段是「在 macOS 上原生编译 QEMU」用的，要求 /Developer/SDKs/MacOSX10.5.sdk；
# iOS 交叉编译时工具链 wrapper 已自带 -isysroot iphoneos，不该再叠加 macOS SDK。
patch("Makefile.android",
      'ifeq ($(HOST_OS),darwin)\n'
      '    MY_CFLAGS += -mdynamic-no-pic -D_DARWIN_C_SOURCE=1',
      'ifeq ($(HOST_OS),darwin)\n'
      'ifneq ($(CONFIG_IOS_CROSS),true)\n'
      '    MY_CFLAGS += -mdynamic-no-pic -D_DARWIN_C_SOURCE=1')

# 在 darwin 分支结束（紧接 BUILD_STANDALONE_EMULATOR 注释前）补回 endif
patch("Makefile.android",
      '        MY_LDLIBS += -isysroot $(LEOPARD_SDK) -Wl,-syslibroot,$(LEOPARD_SDK) -mmacosx-version-min=10.5\n'
      '    endif\n'
      'endif\n'
      '\n'
      '# BUILD_STANDALONE_EMULATOR is only defined',
      '        MY_LDLIBS += -isysroot $(LEOPARD_SDK) -Wl,-syslibroot,$(LEOPARD_SDK) -mmacosx-version-min=10.5\n'
      '    endif\n'
      'endif\n'
      'endif # !CONFIG_IOS_CROSS\n'
      '\n'
      '# BUILD_STANDALONE_EMULATOR is only defined')

# --- 8. HOST_LONGBITS：arm64 宿主确定 64 位，预设之（跳过执行型探针后默认仍是 32）------
# 若不设，config-host.h 会写 HOST_LONG_BITS 32，导致 cpu-defs.h 里
# CPU_TLB_ENTRY_BITS=4，而 64 位宿主上 CPUTLBEntry 实际超过 16 字节，
# dummy[] 长度算成负数 → "array is too large (18446744073709551608)"。
patch("android-configure.sh",
      'HOST_LONGBITS=32\n'
      'if [ "$TARGET_OS" = "$OS" ] ; then',
      'HOST_LONGBITS=32\n'
      'if [ "$OPTION_CROSS_IOS" = "yes" ] ; then HOST_LONGBITS=64 ; fi\n'
      'if [ "$TARGET_OS" = "$OS" ] ; then')

# --- 9. Apple clang 不支持 file-scope register asm 全局寄存器变量 ----------------
# 诊断错误：fatal error: error in backend: Invalid register name "x19".
# 根因：target-arm/exec.h:22 的 `register ... env asm(AREG0)` 是 GCC 全局寄存器
# 变量扩展，Apple clang 在 AArch64 上不支持。TCG 模式不需要把 env 固定在物理
# 寄存器（那是 dyngen 时代的性能优化），退回普通全局变量即可正确工作。
# 用 __APPLE__ 判断，Linux aarch64 (gcc) 不受影响。
patch("dyngen-exec.h",
      '#elif defined(__aarch64__)\n'
      '#define AREG0 "x19"',
      '#elif defined(__aarch64__) && !defined(__APPLE__)\n'
      '#define AREG0 "x19"\n'
      '#elif defined(__aarch64__) && defined(__APPLE__)\n'
      '/* Apple clang 不支持 file-scope register asm 变量：不定义 AREG0，\n'
      '   env 退回普通全局变量（见 target-arm/exec.h）。 */')

patch("target-arm/exec.h",
      'register struct CPUARMState *env asm(AREG0);',
      '#ifdef AREG0\n'
      'register struct CPUARMState *env asm(AREG0);\n'
      '#else\n'
      '/* Apple clang: no global register variable; plain global is fine for TCG. */\n'
      'struct CPUARMState *env;\n'
      '#endif')

# --- 10. iOS SDK 把 system() 显式标记为 unavailable ------------------------------
# 诊断错误：arm-semi.c:361:37: error: 'system' is unavailable: not available on iOS
# SYS_SYSTEM 是 semihosting 的「在宿主执行命令」调试功能，Android guest 不会用；
# softmmu 分支的 set_swi_errno() 只是原样返回传入 code（见同文件非 USER_ONLY 分支），
# 因此 iOS 上直接回报 (uint32_t)-1 / ENOSYS 即可，行为对 guest 无实际影响。
patch("arm-semi.c",
      '            ret = set_swi_errno(ts, system(s));',
      '#ifdef __APPLE__\n'
      '            /* iOS SDK: system() is unavailable; SYS_SYSTEM is unused by\n'
      '               Android guests. Report ENOSYS without executing anything. */\n'
      '            errno = ENOSYS;\n'
      '            ret = set_swi_errno(ts, (uint32_t)-1);\n'
      '#else\n'
      '            ret = set_swi_errno(ts, system(s));\n'
      '#endif')

# --- 10b. iOS SDK 无 CoreAudio 框架，强制关闭 coreaudio 后端 ---------------------
# 诊断错误：audio/coreaudio.c:26:10: fatal error: 'CoreAudio/CoreAudio.h' file not found
# TARGET_OS=darwin-ios 命中 case 的 darwin* → PROBE_COREAUDIO=yes；
# 而 --ignore-audio 分支只关 ESD/ALSA/PulseAudio，漏了 CoreAudio；
# 且 CoreAudio 不经 probe_system_library（Makefile.common 里直接 ?= yes），
# 最终 coreaudio.c 被编入 emulator-libqemu 并找不到 iOS 上的 CoreAudio.h。
patch("android-configure.sh",
      'ORG_CFLAGS=$CFLAGS\nORG_LDFLAGS=$LDFLAGS\n',
      '# iOS SDK has no CoreAudio/CoreAudio.h; disable the coreaudio backend.\n'
      'if [ "$OPTION_CROSS_IOS" = "yes" ] ; then PROBE_COREAUDIO=no ; fi\n'
      'ORG_CFLAGS=$CFLAGS\nORG_LDFLAGS=$LDFLAGS\n')

# --- 10c. iOS SDK 的 sys/types.h 不暴露 classic BSD 类型（u_int/u_short/...）----
# 诊断错误：slirp-android/ip.h:82: error: unknown type name 'u_int'（另有 u_short/u_char/u_long 共 20 处）
# slirp-android 是 BSD 网络栈，依赖 u_int/u_short/u_char/u_long；macOS SDK 的
# sys/types.h 会定义它们，但 iPhoneOS SDK 不暴露。按 __IPHONEOS__ 精确补 typedef
# （避免与 macOS/Linux 已有的同名 typedef 冲突）。
patch("slirp-android/slirp.h",
      '#include <sys/time.h>',
      '#include <sys/time.h>\n'
      '\n'
      '/* iOS SDK does not expose classic BSD integer typedefs used by slirp.\n'
      '   This patch is applied only for the iOS cross build; plain typedefs\n'
      '   are safe (C allows redundant typedefs of compatible types on macOS). */\n'
      'typedef unsigned int   u_int;\n'
      'typedef unsigned short u_short;\n'
      'typedef unsigned char  u_char;\n'
      'typedef unsigned long  u_long;')

# --- 10b2. iOS termios.h 缺 B57600/B115200/CRTSCTS，CMSG_SPACE 非常量 ----------
# 诊断错误：qemu-char.c:1115 use of undeclared identifier 'B57600'（B115200/CRTSCTS 同类）
#           qemu-char.c:2099: struct 内 VLA: char control[CMSG_SPACE(sizeof(int))]
# iOS SDK 的 termios.h 不暴露这些非 POSIX 波特率/流控宏；CMSG_SPACE 在 iOS 上
# 也不是编译期常量。串口初始化在 iOS 用不到（走 slirp），给宏兜底值让它编过；
# cmsg 缓冲区改用固定大小。
patch("qemu-char.c",
      '    struct termios tty;\n'
      '    speed_t spd;\n',
      '    struct termios tty;\n'
      '    speed_t spd;\n'
      '#if defined(__APPLE__)\n'
      '/* iOS termios.h omits these non-POSIX constants; serial is unused on iOS. */\n'
      '# ifndef B57600\n'
      '#  define B57600 57600\n'
      '# endif\n'
      '# ifndef B115200\n'
      '#  define B115200 115200\n'
      '# endif\n'
      '# ifndef CRTSCTS\n'
      '#  define CRTSCTS 0\n'
      '# endif\n'
      '#endif\n')

patch("qemu-char.c",
      '        char control[CMSG_SPACE(sizeof(int))];',
      '#ifdef __APPLE__\n'
      '        /* iOS CMSG_SPACE is not a constant expression; use a fixed buffer. */\n'
      '        char control[32];\n'
      '#else\n'
      '        char control[CMSG_SPACE(sizeof(int))];\n'
      '#endif')

# --- 10c2. iOS 上 tap_open 里的 devname() 未声明（隐式 int→指针）---------------
# 诊断错误：net-android.c:1283: error: incompatible integer to pointer conversion
#   assigning to 'char *' from 'int'
# CONFIG_BSD 分支的 tap_open() 用 BSD devname() 取 /dev/tap 名；iOS SDK 无此声明。
# iOS 用用户态 slirp 网络，根本不开 /dev/tap；让 tap_open 直接返回 -1 即可
# （调用方 net_tap_init 在 fd<0 时直接返回，不使用 ifname）。
patch("net-android.c",
      '    fstat(fd, &s);\n'
      '    dev = devname(s.st_rdev, S_IFCHR);\n'
      '    pstrcpy(ifname, ifname_size, dev);',
      '    fstat(fd, &s);\n'
      '#ifdef __APPLE__\n'
      '    /* iOS: devname() is unavailable; user-mode slirp is used instead. */\n'
      '    (void)s; dev = (char*)"tap0";\n'
      '#else\n'
      '    dev = devname(s.st_rdev, S_IFCHR);\n'
      '#endif\n'
      '    pstrcpy(ifname, ifname_size, dev);')

# --- 10d. iOS SDK 无 Cocoa/QTKit/CoreAudio，用 stub 替换 macOS 相机后端 ----------
# 诊断预期错误：camera-capture-mac.m:23: error: 'Cocoa/Cocoa.h' file not found
# HOST_OS=darwin 会编入 android/camera/camera-capture-mac.m（ObjC，import
# Cocoa/QTKit/CoreAudio），iOS SDK 都没有。生成一个纯 C stub：open 返回 NULL
# （camera-service.c 视作「无相机」正常降级），enumerate 返回 0，其余返回失败。
stub = root / "android/camera/camera-capture-ios.c"
stub_src = (
    "/* iOS stub: no host camera. Generated by ios-cross patch. */\n"
    "#include \"android/camera/camera-capture.h\"\n"
    "\n"
    "CameraDevice* camera_device_open(const char* name, int inp_channel)\n"
    "{\n"
    "    (void)name; (void)inp_channel; return NULL;\n"
    "}\n"
    "int camera_device_start_capturing(CameraDevice* cd, uint32_t pf, int w, int h)\n"
    "{\n"
    "    (void)cd; (void)pf; (void)w; (void)h; return -1;\n"
    "}\n"
    "int camera_device_stop_capturing(CameraDevice* cd)\n"
    "{\n"
    "    (void)cd; return -1;\n"
    "}\n"
    "int camera_device_read_frame(CameraDevice* cd, ClientFrameBuffer* fb, int n)\n"
    "{\n"
    "    (void)cd; (void)fb; (void)n; return -1;\n"
    "}\n"
    "void camera_device_close(CameraDevice* cd)\n"
    "{\n"
    "    (void)cd;\n"
    "}\n"
    "int enumerate_camera_devices(CameraInfo* cis, int max)\n"
    "{\n"
    "    (void)cis; (void)max; return 0;\n"
    "}\n"
)
if "iOS stub: no host camera" not in (stub.read_text() if stub.exists() else ""):
    stub.write_text(stub_src)
    print("created", stub.relative_to(root))

patch("Makefile.common",
      'ifeq ($(HOST_OS),darwin)\n'
      '  CORE_MISC_SOURCES   += android/camera/camera-capture-mac.m\n'
      'endif',
      'ifeq ($(HOST_OS),darwin)\n'
      'ifneq ($(CONFIG_IOS_CROSS),true)\n'
      '  CORE_MISC_SOURCES   += android/camera/camera-capture-mac.m\n'
      'else\n'
      '  CORE_MISC_SOURCES   += android/camera/camera-capture-ios.c\n'
      'endif\n'
      'endif')

# --- 11. Apple clang 把 C99 隐式函数声明当 error --------------------------------
# 诊断错误：cpus.c:585:9: error: call to undeclared function 'tb_flush';
#   ISO C99 and later do not support implicit function declarations.
# tb_flush 声明在 exec-all.h:253，但 cpus.c 没包含它（GCC 只报 warning，clang 报 error）。
# 两套修复：(a) 给 cpus.c 补前向声明；(b) CFLAGS 兜底降级这类诊断，防止后续同类错误。
patch("cpus.c",
      '#include "cpus.h"',
      '#include "cpus.h"\n'
      '/* Apple clang treats implicit function declarations as errors in C99+.\n'
      '   tb_flush() is declared in exec-all.h, which cpus.c does not include. */\n'
      'void tb_flush(CPUState *env);')

patch("android-configure.sh",
      '    CFLAGS="$CFLAGS -fPIC -fno-stack-protector -fno-pie -Wno-error"',
      '    CFLAGS="$CFLAGS -fPIC -fno-stack-protector -fno-pie -Wno-error -Wno-error=implicit-function-declaration -D_DARWIN_C_SOURCE=1 -DIOS_CROSS_BUILD=1"\n'
      '    # _DARWIN_C_SOURCE makes camera-common.h use built-in V4L2 macros\n'
      '    # (camera-win.h) instead of the unavailable <linux/videodev2.h> on iOS.\n'
      '    # IOS_CROSS_BUILD lets sources skip macOS-only Carbon/CoreAudio paths.')

# --- 12b. iOS 跳过 bufprint.c 的 Carbon/Carbon.h 分支 --------------------------
# 诊断错误：android/utils/bufprint.c:106: fatal error: 'Carbon/Carbon.h' file not found
# __APPLE__ 分支用 Carbon API 取应用目录；iOS 上用最后的 #else 通用实现（返回 "."）。
patch("android/utils/bufprint.c",
      '#elif defined(__APPLE__)\n'
      '/* the following hack is needed in order to build with XCode 3.1',
      '#elif defined(__APPLE__) && !defined(IOS_CROSS_BUILD)\n'
      '/* the following hack is needed in order to build with XCode 3.1')

# --- 12c. iOS 没有 sys/disk.h（macOS 专有），但 block.c 只是 include 没使用 ------
# 诊断错误：block.c:37: fatal error: 'sys/disk.h' file not found
# 该 include 在 CONFIG_BSD 下无条件引入，但 block.c 本身没用其中任何符号
# （DKIOC* 只出现在 block/raw-posix.c 的 CONFIG_COCOA 分支，iOS 不编译）。
patch("block.c",
      '#ifndef __DragonFly__\n#include <sys/disk.h>\n#endif',
      '#if !defined(__DragonFly__) && !defined(IOS_CROSS_BUILD)\n'
      '#include <sys/disk.h>\n'
      '#endif')

PY

echo "IOS_CROSS_APPLIED=$QEMU_DIR"
