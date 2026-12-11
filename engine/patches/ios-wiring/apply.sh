#!/usr/bin/env bash
# 把宿主 ABI 层（engine/host/）接到 QEMU1 源码：显示取帧 + 输入注入 + 运行态。
#
# 这是 engine/host/README.md 里描述的「4 行接线」的可复现实现。
# 所有改动都用 `#ifdef CONFIG_IOS_BRIDGE` 包住：默认 Linux aarch64 交叉编译
# 不受影响，只有 iOS 构建定义该宏时才生效。
#
# 幂等：重复执行只会检查并跳过已应用的改动。
set -euo pipefail

PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU_DIR="${1:-$(cd "$PATCH_DIR/../../.." && pwd)/engine/vendor/qemu-android-4.0.4_r2.1}"
HOST_DIR="$(cd "$PATCH_DIR/../.." && pwd)/host"

if [ ! -f "$QEMU_DIR/hw/goldfish_fb.c" ]; then
  echo "ERROR: 不是 QEMU1 源码树: $QEMU_DIR" >&2
  exit 2
fi
if [ ! -f "$HOST_DIR/qemu_ios_ui.h" ]; then
  echo "ERROR: 找不到宿主 ABI 头文件: $HOST_DIR/qemu_ios_ui.h" >&2
  exit 3
fi

# 宿主 ABI 头与 glue 源拷进 vendor 树，让 QEMU 的 Makefile 能直接编译。
mkdir -p "$QEMU_DIR/ios_bridge"
cp "$HOST_DIR/qemu_ios_ui.h" "$QEMU_DIR/ios_bridge/qemu_ios_ui.h"
cp "$HOST_DIR/qemu_ios_ui.c" "$QEMU_DIR/ios_bridge/qemu_ios_ui.c"
cp "$HOST_DIR/qemu_ios_glue.c" "$QEMU_DIR/ios_bridge/qemu_ios_glue.c"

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

# --- 1. 显示：goldfish_fb_init 里注册 Android 专用的 DisplayUpdateListener -----
# 用 s->ds 而非全局 display_state——后者在这个分支里不是全局变量。
fb_hook = '''
#ifdef CONFIG_IOS_BRIDGE
/* iOS 宿主取帧：注册到 CONFIG_ANDROID 的 update_listeners 链。
 * surface 是 32bpp BGRX，与 ABI 约定的 BGRA 逐字节一致，无需转换。 */
#include "ios_bridge/qemu_ios_ui.h"
extern void qemu_ios_glue_on_frame(const void *data, int width, int height);
static void ios_fb_update(void *opaque, int x, int y, int w, int h)
{
    DisplayState *ds = (DisplayState *)opaque;
    (void)x; (void)y; (void)w; (void)h;
    if (ds && ds->surface && ds->surface->data)
        qemu_ios_glue_on_frame(ds->surface->data,
                               ds->surface->width, ds->surface->height);
}
static DisplayUpdateListener ios_fb_listener = {
    .opaque = NULL, .dpy_update = ios_fb_update, .next = NULL
};
#endif
'''
patch("hw/goldfish_fb.c",
      '#include "console.h"\n',
      '#include "console.h"\n' + fb_hook)

patch("hw/goldfish_fb.c",
      '''    s->ds = graphic_console_init(goldfish_fb_update_display,
                                 goldfish_fb_invalidate_display,
                                 NULL,
                                 NULL,
                                 s);
''',
      '''    s->ds = graphic_console_init(goldfish_fb_update_display,
                                 goldfish_fb_invalidate_display,
                                 NULL,
                                 NULL,
                                 s);
#ifdef CONFIG_IOS_BRIDGE
    ios_fb_listener.opaque = s->ds;
    register_displayupdatelistener(s->ds, &ios_fb_listener);
#endif
''')

# --- 2. 输入：主循环每轮抽事件队列 -------------------------------------------
# main_loop_wait 每次 select 前调用，把 Swift 侧队列里的按键/触摸翻译成
# user_event_key/mouse/generic，最终进 goldfish_events 设备。
patch("vl-android.c",
      'void main_loop_wait(int timeout)\n{\n    fd_set rfds, wfds, xfds;',
      '''#ifdef CONFIG_IOS_BRIDGE
extern void qemu_ios_glue_pump_events(void);
#endif

void main_loop_wait(int timeout)
{
    fd_set rfds, wfds, xfds;
#ifdef CONFIG_IOS_BRIDGE
    qemu_ios_glue_pump_events();
#endif''')

# --- 3. 运行态：qemu_main 进入/退出主循环时通知宿主 ---------------------------
patch("vl-android.c",
      '    main_loop();\n',
      '''#ifdef CONFIG_IOS_BRIDGE
{
    extern void qemu_ios_vm_started(void);
    extern void qemu_ios_vm_stopped(void);
    qemu_ios_vm_started();
    main_loop();
    qemu_ios_vm_stopped();
}
#else
    main_loop();
#endif
''')

# --- 4. 链接：把 bridge 的 .c 纳入核心可执行的源码列表 ------------------------
# 用 Make 变量 IOS_BRIDGE=1 控制（与 C 宏 CONFIG_IOS_BRIDGE 配套使用）。
# bridge 源引用 user_event_*（在 emulator-libqemu 里），放在最终可执行里解析。
# 注意：不能把 ifdef 塞进反斜杠续行里，必须在赋值结束后用 += 追加。
patch("Makefile.target",
      '''$(call gen-hx-header,qemu-monitor.hx,qemu-monitor.h,monitor.c)
''',
      '''ifdef IOS_BRIDGE
LOCAL_SRC_FILES += ios_bridge/qemu_ios_ui.c ios_bridge/qemu_ios_glue.c
LOCAL_CFLAGS += -DCONFIG_IOS_BRIDGE=1 -I$(LOCAL_PATH)/ios_bridge
endif

$(call gen-hx-header,qemu-monitor.hx,qemu-monitor.h,monitor.c)
''')

# --- 5. 静态库场景：把 bridge 源 + user_event 实现编进 emulator-libqemu.a -----
# 上面第 4 步只把这些源加进「可执行文件」目标（Makefile.target）；
# iOS 只 make 4 个静态库再合并，可执行文件段不会编。因此 bridge 的 .c
# 必须进入 emulator-libqemu.a（合并进 libqemu-arm.a 后才有 qemu_ios_* 符号）。
# qemu_ios_glue.c 引用 user_event_key/mouse/generic，实现在 user-events-qemu.c
# （原本只在可执行文件段），这里一并编进库；它依赖的 kbd_put_keycode/
# kbd_mouse_event 在 console.c/input.c（同库），VERBOSE_CHECK 在 debug.c（common 库）。
patch("Makefile.common",
      'LOCAL_SRC_FILES += $(CORE_MISC_SOURCES)',
      'LOCAL_SRC_FILES += $(CORE_MISC_SOURCES)\n'
      '\n'
      'ifdef IOS_BRIDGE\n'
      'LOCAL_SRC_FILES += ios_bridge/qemu_ios_ui.c ios_bridge/qemu_ios_glue.c user-events-qemu.c\n'
      'LOCAL_CFLAGS += -DCONFIG_IOS_BRIDGE=1 -I$(LOCAL_PATH)/ios_bridge\n'
      'endif')

# --- 6. 入口：把 QEMU 的 main() 改名成 qemu_ios_main() ------------------------
# Swift 侧用 @_silgen_name("qemu_ios_main") 声明，签名只有 (argc, argv)：
#
#     @_silgen_name("qemu_ios_main")
#     private func c_qemu_ios_main(_ argc: Int32, _ argv: ...) -> Int32
#
# 而 QEMU 的 main 是 (argc, argv, envp)，且 envp 在 qemu_cache_utils_init()
# 里被用到，不能靠「多传参数被忽略」蒙过去。所以 iOS 下直接改名并把 envp
# 绑定到 Darwin 的 environ。
patch("vl-android.c",
      'int main(int argc, char **argv, char **envp)\n{\n',
      '#if defined(CONFIG_IOS_BRIDGE)\n'
      '/* iOS: App 已有自己的 main（UIKit），QEMU 入口改名供 Swift 调用。 */\n'
      'extern char **environ;\n'
      'int qemu_ios_main(int argc, char **argv)\n'
      '{\n'
      '    char **envp = environ;\n'
      '#else\n'
      'int main(int argc, char **argv, char **envp)\n'
      '{\n'
      '#endif\n')

# --- 7. 静态库场景：可执行目标专属源单独打成 emulator-main-<arch>.a -----------
# QEMU 的 main()、机器初始化、monitor、协议代理等都只在「可执行文件」目标里
# （Makefile.target 的 qemu-android-<arch> 段），不属于任何静态库。iOS 不能产出
# 可执行文件，只能出静态库，所以把这段源复制成一个静态库模块，和其余 4 个库
# 一起合并进 libqemu-arm.a。
#
# 注意：
#   * user-events-qemu.c 已在第 5 步进了 emulator-libqemu，这里不能再编一次；
#   * ios_bridge/*.c 同理（第 5 步已进库）；
#   * 模块名带 $(EMULATOR_TARGET_ARCH)，因为 Makefile.target 会被 arm/x86 各包含一次。
patch("Makefile.target",
      '$(call start-emulator-program, qemu-android-$(EMULATOR_TARGET_ARCH))\n',
      '''ifeq ($(CONFIG_IOS_CROSS),true)
##############################################################################
###  emulator-main-$(EMULATOR_TARGET_ARCH): iOS 静态库版的可执行目标源
##############################################################################

$(call start-emulator-library, emulator-main-$(EMULATOR_TARGET_ARCH))

LOCAL_CFLAGS += \\
    $(EMULATOR_COMMON_CFLAGS) \\
    $(ELFF_CFLAGS) \\
    $(EMULATOR_LIBQEMU_CFLAGS) \\
    $(EMULATOR_TARGET_CFLAGS) \\
    -DCONFIG_STANDALONE_CORE \\
    -Wno-missing-field-initializers \\
    -DCONFIG_IOS_BRIDGE=1 -I$(LOCAL_PATH)/ios_bridge

LOCAL_SRC_FILES := \\
    audio/audio.c \\
    disas.c \\
    dma-helpers.c \\
    gdbstub.c \\
    keymaps.c \\
    loader.c \\
    monitor.c \\
    qemu-timer.c \\
    qemu-timer-common.c \\
    vl-android.c \\
    android/console.c \\
    android/opengles.c \\
    android/display-core.c \\
    android/protocol/attach-ui-proxy.c \\
    android/protocol/fb-updates-proxy.c \\
    android/protocol/user-events-impl.c \\
    android/protocol/ui-commands-proxy.c \\
    android/protocol/core-commands-impl.c \\
    android/protocol/core-commands-qemu.c

LOCAL_SRC_FILES += $(HW_OBJ_SOURCES)
LOCAL_CFLAGS    += $(HW_OBJ_CFLAGS)

LOCAL_SRC_FILES += $(BLOCK_SOURCES)
LOCAL_CFLAGS    += $(BLOCK_CFLAGS)

$(call gen-hx-header,qemu-monitor.hx,qemu-monitor.h,monitor.c)
$(call gen-hx-header,qemu-options.hx,qemu-options.def,vl-android.c qemu-options.h)
$(call gen-hw-config-defs)

$(call end-emulator-library)

endif

$(call start-emulator-program, qemu-android-$(EMULATOR_TARGET_ARCH))
''')
PY

echo "IOS_WIRING_APPLIED=$QEMU_DIR"
