# 宿主 ABI 层（已实装，可独立编译与自测）

这一层是 **Swift ↔ QEMU 之间真正写好的 C 代码**，不是占位声明。

| 文件 | 作用 |
| --- | --- |
| `qemu_ios_ui.h` | 导出的 C ABI：取帧、触摸、按键、鼠标、快照、运行态 |
| `qemu_ios_ui.c` | 双缓冲帧队列 + 事件环形队列，全部带 pthread 锁，UI 线程绝不阻塞 |
| `qemu_ios_glue.c` | QEMU 侧适配：把事件翻译成 AOSP 的 `user_event_key/mouse/generic`，把 surface 转成帧 |
| `test_*.c` | 不依赖 QEMU 的自测，Linux 上可直接跑 |

验证：

```bash
bash scripts/build-engine.sh --self-test
# qemu_ios_ui ABI self-test: OK
# HOST_ABI_SELF_TEST=PASS
```

`bash scripts/build-engine.sh --ios` 会用 Xcode 的 clang 编出
`engine/prebuilt/libqemu_ios_host.a`（arm64 / iOS 15）。它**不是** `libqemu-arm.a`，
不会被 `Project.swift` 当成「引擎已链接」。

---

## QEMU 侧的接线（已实装并编译验证）

宿主 ABI 不认识 QEMU 的内部结构，所以要在 QEMU1 源码里挂两个点。
下面的接线已由 [`../patches/ios-wiring/apply.sh`](../patches/ios-wiring/apply.sh)
幂等实现，全部用 `CONFIG_IOS_BRIDGE` 宏包住；`bash scripts/build-qemu-aarch64.sh --bridge`
从干净源码一条命令完成接线 + 编译 + 链接，符号齐备且可运行。
下面仍保留逐行写法，作为依据对照。

### 1. 显示：`vl-android.c` 里注册 `DisplayUpdateListener`

`console.h` 在 `CONFIG_ANDROID` 下提供带 `opaque` 的监听器
（`register_displayupdatelistener`），不会和 goldfish_fb 自己的监听器冲突：

```c
/* 文件顶部 */
#include "qemu_ios_ui.h"
void qemu_ios_glue_on_frame(const void *data, int width, int height);

/* 全局 */
static void ios_dpy_update(void *opaque, int x, int y, int w, int h) {
    DisplayState *ds = (DisplayState *)opaque;
    qemu_ios_glue_on_frame(ds->surface->data,
                           ds->surface->width, ds->surface->height);
}
static DisplayUpdateListener ios_dpy_listener = {
    .opaque = NULL, .dpy_update = ios_dpy_update, .next = NULL
};

/* 在 display_state 创建之后（goldfish_fb_init 之前） */
ios_dpy_listener.opaque = display_state;
register_displayupdatelistener(display_state, &ios_dpy_listener);
```

QEMU1 的默认 surface 是 32bpp BGRX，与 ABI 约定的 BGRA 逐字节一致
（第 4 字节不参与显示），所以不需要像素格式转换。

### 2. 输入：主循环里抽事件

在 `vl-android.c` 的主循环（或挂到 `qemu_add_timer` 的 60 Hz timer）里调用：

```c
void qemu_ios_glue_pump_events(void);
...
qemu_ios_glue_pump_events();
```

`qemu_ios_glue.c` 会把队列里的 `EV_KEY` 交给 `user_event_key()` —— 它最终经
`kbd_put_keycode()` 到达 `hw/goldfish_events_device.c` 的 `events_put_keycode()`，
因此 goldfish 按键（返回/主页/最近任务/电源/音量）是真的注入到 guest，不是假动作。

### 3. 主循环启动/停止

`qemu_ios_main()` 进入时调 `qemu_ios_vm_started()`，退出时调 `qemu_ios_vm_stopped()`；
`goldfish_fb` 第一次产出画面时 `qemu_ios_glue_on_frame()` 会自动置 ready。

### 4. 链接

把 `qemu_ios_ui.o` + `qemu_ios_glue.o` 一起放进 `libqemu-arm.a`，
再按 `Project.swift` 已有的 `-force_load` 路径链进 App。

---

## 命令行参数已被实机源码校正

`EngineLinked/QemuEngineBridge.swift` 的参数不是猜的，已和 AOSP 源码交叉核对：

| 参数 | 之前（错） | 现在（对） | 依据 |
| --- | --- | --- | --- |
| `-M` | `goldfish` | `android_arm` | `hw/android_arm.c` 的 `android_arm_machine.name`；没有名为 goldfish 的 machine |
| 分区 | `-drive if=none,...` | `-nand system,... -nand userdata,...` | `hw/goldfish_nand.c:nand_add_dev()` + `qemu-options.hx:DEF("nand", ...)`；SDK r21.1 emulator64-arm 打印的 QEMU options 也是 `-nand` |
| 内核参数 | 含 `androidboot.force_normal_boot=1` | 删掉 | 那是 Android 9+ 动态分区参数，ICS 不认识；`android.qemud=ttyS1` 由 `vl-android.c:3869` 自己追加 |
| `-smp` | 设置页的值 | 固定 1 | `android_arm_init_` 里 `info.nb_cpus = 1` |

---

## 尚未完成（不要误读成已完成）

`libqemu_ios_host.a` + QEMU 侧接线一起解决「画面怎么给 Swift、按键怎么进 guest」，
且已在 Linux aarch64 上完整链接验证。**但这不是 iOS 运行验证**，剩余阻塞见
`docs/PORTING.md`：

1. ~~没有 `tcg/aarch64`~~ —— 已实装（`engine/patches/tcg-aarch64/`）并完整交叉编译通过。
2. QEMU 核心仍是 Linux aarch64 ELF，不是 arm64-apple-ios 库；要进 App 还需 Xcode/iOS SDK、
   iOS 静态库依赖与少量 POSIX 适配（主循环本身不需要重写）。
3. iOS 未签名/普通侧载没有 JIT 权限，TCG 的代码生成需要 `PROT_EXEC`；
   要么走 TCG interpreter（慢到不可用），要么用带 JIT entitlement 的侧载。

因此当前 IPA 仍是 `SHELL_ONLY`，启动页会如实显示「引擎未链接」。
