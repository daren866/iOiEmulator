# 移植状态与剩余工作

目标：在 iOS 15+ arm64 上跑 Android 4.0.4（API 15）。

分三层看：**界面层**（完成）、**镜像层**（完成）、**引擎层**（未完成）。
前两层是真的、可复现的；第三层没做完，所以现在点「开始」进不了安卓系统。

---

## 一、已完成

### 1.1 界面层

| 文件 | 职责 |
| --- | --- |
| `Views/SettingsView.swift` | 设置页：五项参数 + 绿色「开始」 |
| `Views/BootView.swift` | 启动页：准备中 / 计时 / 四行信息卡 |
| `Views/EmulatorView.swift` | 三层叠放：安卓画面 + 半透明黑 + 悬浮窗 |
| `Views/FloatingControlsView.swift` | 「G」圆球，展开前/后两态，两列控制面板 |
| `Model/VMConfiguration.swift` | RAM / 核心 / Disk / 渲染方式 |
| `Model/AndroidImage.swift` | 内嵌镜像清单与定位 |
| `Model/ImageStaging.swift` | bundle 只读件 + userdata 首启解压 |

设计要点（容易做错的几处）：

- 悬浮面板底色必须是 `Color.white.opacity(0.5)`，不是写死的灰色。叠在纯黑上呈灰，叠在亮色画面上会自动变浅 —— 设计稿里看到的「灰色」是叠加结果，不是色值
- 第二层遮罩用 `Color.black.opacity(0.5)` 且 `allowsHitTesting(false)`，否则会吞掉悬浮窗的点击
- 圆球展开时用同一个 `HStack` 让面板「挤」进来，圆球自然左移，不需要手算偏移

### 1.2 镜像层

`scripts/fetch-android-image.sh` 实测产出：

```
2.3M  android404_kernel
162K  android404_ramdisk
550M  android404_system
4.3M  android404_userdata.gz
557M  合计
```

- 源：`system-images;android-15;default;armeabi-v7a`
  （`armeabi-v7a-15_r05.zip`，98 MB，SHA1 `03d7ed95a9d3b107e3f2e5b166d017ea12529e70`）
- `Project.swift` 条件化把 `iOiEmulator/AndroidImage/*` 作为资源打进 bundle：目录里没有 `android404_*` 就退化成纯界面外壳，不会让 Tuist 报错
- CI 在 `tuist generate` **之前**跑这个脚本，并额外校验四个文件确实出现在 `.app` 里

### 1.3 引擎源码锁定

`engine/SOURCES.json` → `platform/external/qemu` @ `android-4.0.4_r2.1`
（commit `7c36dab6d61ab61b2a2f8034938fc686c68d4960`）

`scripts/fetch-engine.sh` 用 `git clone --depth 1 --branch <tag>` 取，核对 HEAD 等于预期 commit，然后删 `.git`、写 `.commit` 戳文件（保证幂等）。

**不要**改成下载 `+archive/*.tar.gz` 再校验 SHA256 —— 那是服务端动态打包，同一 ref 两次字节数不同（实测 4033978 / 4033332），校验必然误报。

---

## 二、未完成：引擎层

### 2.1 为什么换引擎

上一版用的是 `qemu-ios`（blake-lucas 的 fork），模拟 2007–2011 的老 Apple 设备。它有完整的 iOS 宿主嵌入层（`contrib/ios-app/qemu-ios-ui.h`、EAGL + IOSurface 显示、帧轮询 ABI），但那套设备模型（`hw/arm/ipod_touch_1g.c` 等）跟 Android 毫无关系。

Android SDK 的 4.0.4 镜像是给 **goldfish** 板子编译的，必须用带 goldfish 设备模型的 QEMU —— 即 AOSP 的 `platform/external/qemu`。这个分支**没有 iOS 宿主层**，所以原来"直接复用"的便利没有了。

### 2.2 宿主 ABI 层：已完成

`engine/host/` 里有真正可编译、可自测的 C 实现，不再是占位：

- `qemu_ios_ui.c`：双缓冲帧队列 + 事件环形队列，pthread 加锁，UI 线程不阻塞
- `qemu_ios_glue.c`：事件 → AOSP `user_event_key/mouse/generic`（最终到 goldfish_events）
- `qemu_ios_ui.h`：Swift 通过 `@_silgen_name` 调用的完整 ABI，含新增的
  `qemu_ios_ui_key(linux_key_code, down)`
- `bash scripts/build-engine.sh --self-test` 已通过；`--ios` 可产出
  `libqemu_ios_host.a`（但它不是 QEMU 核心，不会被当成「引擎已链接」）

QEMU 侧的接线（DisplayUpdateListener + 主循环 pump）已由
[`engine/patches/ios-wiring/apply.sh`](../engine/patches/ios-wiring/apply.sh) 实装，
`build-qemu-aarch64.sh --bridge` 编译链接验证通过，见 2.5。
逐行写法与依据见 [`engine/host/README.md`](../engine/host/README.md)。

悬浮窗六键现在传的是 **Linux evdev keycode**（`KEY_BACK=158`、`KEY_HOME=102`、
`KEY_APPSELECT=183`、`KEY_POWER=116`、`KEY_VOLUMEUP=115`、`KEY_VOLUMEDOWN=114`），
不是 Android KeyEvent 值 —— goldfish_events 挂的是 Linux input 设备。
Swift 侧同时保留 `androidKeyCode` 供 UI/日志使用。

### 2.3 硬阻塞：只剩 iOS 的 JIT 权限

早期列了两条硬阻塞。**(a) TCG aarch64 后端已实装并跑通**（下文保留过程记录）；
编译与链接层面的 iOS 适配也已在 macOS CI 上全部打通，见 2.8。
现在**唯一剩下的硬阻塞是运行时的 JIT 权限**，它不是「再写点代码」能绕过的，必须先做取舍：

**(a) TCG 没有 aarch64 后端 —— 路线 A 已实装。** AOSP `android-4.0.4_r2.1`
的 QEMU 是 0.13 时代，`tcg/` 下原本只有 32 位 ARM / i386 / x86_64 / PPC / SPARC / hppa。
iOS 15 不允许 32 位 App。现已把 QEMU 2.x 的 aarch64 指令编码移植成 0.13 兼容的后端，
见 [`engine/patches/tcg-aarch64/`](../engine/patches/tcg-aarch64/)：

- 0.13 的 `TCGv` 是整数索引，2.4 是指针，因此只复用编码定义，重写全部核心接口
- 验证：`test-aarch64-tcg.sh` 用 aarch64 交叉工具链编译 TCG 核心，在
  `qemu-aarch64-static` 下实际生成并执行 6 组 TB（add/sub/and/setcond/shr/qemu_ld8u），全部通过
- **完整 QEMU1 交叉编译已跑通**：`android-configure.sh` 增加 `--cross-aarch64` 模式
  （探针交给 qemu-user、固定 64 位/HOST_AARCH64），`scripts/build-qemu-aarch64.sh`
  一条命令产出 `emulator-target-arm.a`（8.7 MB / 64 个 aarch64 对象）与可运行的
  `qemu-android-arm`。`aarch64_op_defs` / `tcg_target_reg_alloc_order` 等后端符号齐备。
  过程中修了三个真实问题：env 寄存器 X19 误入 `reserved_regs` 导致 guest 翻译期
  `tcg fatal error`；Ubuntu 交叉 GCC 默认 PIE + stack-protector 与 QEMU1 链接冲突；
  configure 把 `LD` 设成裸 `ld` 导致探针链不到 libc。
- 仍属**最小化可用后端**：softmmu 每次访存都调 helper，无 TLB 快路径；可选 opcode 全关；
  `goto_tb` 走间接表。这些是正确性问题之外的性能债，后续可逐项补回

其他路线（未选）：B = 用 `emu-2.4-release`（自带 `tcg/aarch64` + QOM goldfish），
但要补 32 位 goldfish machine 与 `goldfish_nand`；C = 接受 JIT entitlement 侧载。

实测辅助结论：`emu-2.4-release` 的 `hw/arm/` 只有 64 位 `ranchu.c`，没有 32 位 goldfish machine。


**iOS 的 JIT 策略。** TCG 要 `mmap(PROT_READ|PROT_WRITE)` 写代码再
`mprotect(PROT_READ|PROT_EXEC)`。普通侧载的第三方 App 拿不到这个权限。
UTM 在非 JIT 模式下用 TCG interpreter（`CONFIG_TCG_INTERPRETER`）绕开，
代价是十倍到百倍 slowdown。**本工程用的 AOSP `android-4.0.4_r2.1` 源码树里
没有 TCI 解释器**（QEMU 0.13 时代，TCI 尚未合入），所以这份源码只有 TCG 原生
代码生成一条路，无法照搬 UTM 的非 JIT 方案。要么接受带 JIT entitlement 的侧载，
要么把整条引擎换成支持解释执行的新版 QEMU —— 这属于路线选择，见 2.7。

### 2.4 构建入口

AOSP QEMU 的构建入口是 `android-configure.sh`（不是上游 `configure`），产物用 `make`，不是 meson/ninja。原来那套 `configure-engine-ios.sh` / `build-engine-lib.sh` 全部作废。

**Linux aarch64 侧（已完成）**：`bash scripts/build-qemu-aarch64.sh --verify` 从干净状态
应用补丁 → `--cross-aarch64` configure → make 核心库，一条命令可复现。前置只依赖
`gcc-aarch64-linux-gnu` / `g++-aarch64-linux-gnu` / `qemu-user-static` / Python3。
加 `--bridge` 会把宿主 ABI 接线一起编进核心（见 2.6）。

**iOS 侧（已完成，见 2.8）**：Linux aarch64 ELF 不能直接塞进 App。
要得到 `engine/prebuilt/libqemu-arm.a`（arm64-apple-ios），需要把 `CC/LD/AR` 换成 Xcode 的
`arm64-apple-ios` 工具链并加 `-isysroot`，并处理下面这些 POSIX/Linux 假设。
依赖层这一步已不再是「推断」—— `.github/workflows/engine-ios-verify.yml` 在真实
`macos-15` runner 上的实测结果（run `48569554907`，全绿）：

| 验证项 | 实测结论 |
| --- | --- |
| 宿主 ABI 层 | `build-engine.sh --ios` 用 Xcode 编出 arm64 iphoneos 静态库，`lipo`/`nm` 核验架构与 ABI 符号通过 |
| iOS 依赖库 | `build-ios-deps.sh` 交叉编译 **7/7 全成功**（glib/libffi/pixman/pcre2/proxy-libintl/libgpg-error/libgcrypt），产出 13 个 `.a` + 15 个 `.pc`，见 artifact `ios-sysroot-prefix` |
| SDK 兼容性探测 | iphoneos 18.5：`MAP_JIT` / `MAP_ANONYMOUS` / `pthread_kill` / `pthread_sigmask` / `sysconf(_SC_NPROCESSORS_ONLN)` **可用**；`epoll` / `eventfd` / `signalfd` / `prctl` / `O_DIRECT` / `gettid` **缺失头文件与符号** |

这把「iOS 那一跳还差什么」从猜测变成精确清单：事件循环后端（epoll/eventfd/signalfd）、
`prctl`、`O_DIRECT` 是要在 QEMU1 里补的适配面；而 JIT 可用的底层原语（`MAP_JIT`）
与线程信号（`pthread_kill`）在 SDK 层是齐的。这些适配现已全部落到
[`engine/patches/ios-cross/apply.sh`](../engine/patches/ios-cross/apply.sh)，
iOS 核心库与 IPA 链接均已跑通，过程见 2.8。

### 2.5 宿主 ABI 接线（已完成，可编译验证）

早先判断「`vl-android.c` 主循环依赖 `signalfd` / `pthread_kill`，iOS 要重写主循环」
是**不准确的**，审计源码后更正：

- `qemu_signalfd()` 只在 `compatfd.c` 里定义，**全树无调用者**；
- `pthread_kill()`（`qemu_thread_signal`）是 POSIX API，Darwin/iOS 同样提供，而且
  唯一调用点在 `qemu_cpu_kick()` 的 `if (kvm_enabled())` 分支里 —— TCG-only 构建
  不走这条路；
- 主循环 `main_loop_wait()` 用的是 `select()`，跨平台没问题。

真正缺的是**宿主 ABI 到 QEMU 的接线**（`engine/host/README.md` 里说的「4 行」）。
`engine/patches/ios-wiring/apply.sh` 幂等地实现了它，全部用 `CONFIG_IOS_BRIDGE` 宏包住：

| 挂载点 | 作用 |
| --- | --- |
| `hw/goldfish_fb.c:goldfish_fb_init()` | 注册 `DisplayUpdateListener`，把 32bpp BGRX surface 交给 `qemu_ios_glue_on_frame()` |
| `vl-android.c:main_loop_wait()` | 每轮抽事件队列，`qemu_ios_glue_pump_events()` 翻译成 `user_event_key/mouse/generic` 进 goldfish_events |
| `vl-android.c:main()` | 进/出主循环时通知 `qemu_ios_vm_started/stopped()` |
| `Makefile.target` | `IOS_BRIDGE=1` 时把 bridge 的 .c 纳入核心可执行 |

验证：`bash scripts/build-qemu-aarch64.sh --bridge` 从 pristine 源码一条命令完成
两个补丁 + configure + 带接线的完整链接，产出可运行 `qemu-android-arm`，
`qemu_ios_glue_on_frame` / `pump_events` / `qemu_ios_vm_started/stopped` 符号齐备。
重复执行幂等，不打重复代码。**这是 Linux aarch64 上的链接验证，不是 iOS 运行验证** ——
它证明接线本身正确、符号能解析，不证明 Android 画面真的送到 Swift。

### 2.6 命令行参数已按实机源码校正（不是猜的）

| 参数 | 之前（错） | 现在（对） | 依据 |
| --- | --- | --- | --- |
| `-M` | `goldfish` | `android_arm` | `hw/android_arm.c` 的 `android_arm_machine`；整棵源码里没有名为 goldfish 的 machine |
| 分区 | `-drive if=none,...` | `-nand system,size=...,file=...,readonly` | `hw/goldfish_nand.c:nand_add_dev()`；SDK r21.1 `emulator64-arm -sysdir …` 的 verbose 日志实测也是 `-nand` |
| 内核参数 | `androidboot.force_normal_boot=1` | 删掉 | Android 9+ 动态分区参数，ICS 不认识；`android.qemud=ttyS1` 由 `vl-android.c:3869` 自己追加 |
| `-smp` | 设置页的值 | 固定 1 | `android_arm_init_` 内 `info.nb_cpus = 1` |

顺带用 SDK r21.1 的 `emulator64-arm` + 4.0.4 镜像做过一次真实引导尝试：
QEMU 侧参数被正确接受（nand 映射、boot properties、kernel cmdline 都打印出来了），
但内核解压阶段反复重启（`Uncompressing Linux...` 循环），未到 Android init。
因此**镜像与命令行组合尚未拿到「成功进入桌面」的证据**，不能写成已验证。

### 2.7 性能预期

即使 TCG 问题解决，纯软件翻译 ARM32 guest 也很慢。参考同类项目，Android 4.0.4
启动大约数分钟，桌面滑动个位数帧率。如果再叠加 iOS 非 JIT 的 TCG interpreter，
基本不可交互 —— 这是路线选择问题，不是实现缺陷。

### 2.8 iOS 核心库与 IPA 链接（已打通）

`.github/workflows/engine-ios-core.yml` 现在是完整流水线：
① iOS 静态依赖库 → ② QEMU1 交叉编译 `libqemu-arm.a` → 组装引擎产物包 →
③ `workflow_call` 调 `build-unsigned-ipa.yml` 打包并发布 Release。
run `48757604587`（commit `f0de57c`）全绿，产物：
`libqemu-arm-ios`（arm64 Mach-O，10.7 MB / 250 个对象）、`ios-engine-bundle`、
`unsigned-ipa-25`，以及 Release `build-25`。

从「依赖层就绪」到「Xcode 链接通过」共经历 20 余轮诊断式编译
（`diagnose=true` 每次上传 `make.log` + `error-summary.txt`），逐层修掉的是
Apple clang 严格性与 iOS SDK 差异，不是设计缺陷：

| 类别 | 处理 |
| --- | --- |
| Apple clang 严格性 | 全局寄存器变量 `AREG0` 降级、C99 隐式函数声明降级为 warning 并给 `cpus.c` 补 `tb_flush` 声明、struct 内 VLA（`CMSG_SPACE`）改固定长度 |
| iOS SDK 缺失 API | `system()` semihosting 返回 `ENOSYS`、关闭 coreaudio 后端、相机后端换 stub、`_DARWIN_C_SOURCE` 让相机头用内置 V4L2 宏 |
| iOS SDK 缺失类型/头 | slirp 补 `u_int/u_short/u_char/u_long` 无条件 typedef、`qemu-char.c` 补 termios 常量、`block.c` 跳过 `sys/disk.h`、Carbon 分支用 `IOS_CROSS_BUILD` 跳过 |
| BSD/Linux 专有调用 | `tap_open` 的 `devname` 用固定名、`bufprint_app_dir` 走通用分支 |
| 宿主 ABI 接线 | `vl-android.c` 的 `main` 在 iOS 下改名 `qemu_ios_main`；新建 `emulator-main-arm.a` 装载可执行目标专属源；bridge 源与 `user-events-qemu.c` 编进静态库；补 `qemu_ios_ui_vm_started/stopped` 别名对齐 Swift |

最后一轮修掉的两个关键问题值得单独记：

1. **同名 `.o` 互相覆盖**。5 个静态库展开到同一目录再重新归档时，
   `android/utils/debug.c` 与 `slirp-android/debug.c` 都产出 `debug.o`，
   `android/console.c` 与根目录 `console.c` 都产出 `console.o`，后展开者覆盖前者，
   导致 `derror`/`path_exists`/`control_console_start` 等 13 个符号凭空消失，
   Xcode 链接报 undefined symbol。现在每个库展开到独立子目录并给成员加库名前缀
   （cctools ar 的 `#1/<len>` 长名格式，ld 支持）。
2. **`___clear_cache`**。Apple clang 把 `__builtin___clear_cache` 降级成外部符号，
   而 iOS libSystem 不导出它；改用 `<libkern/OSCacheControl.h>` 的
   `sys_icache_invalidate`。

**验证到什么程度**：`build-info.txt` 记 `engine_linked: true`；链接命令含
`-Wl,-force_load,.../libqemu-arm.a` 且 `-dead_strip` 后链接成功（Mach-O flag `NOUNDEFS`）；
最终二进制里可检出只来自 QEMU 的 `emulator: ERROR:` / `emulator: WARNING:` 字符串、
`goldfish` 51 处、`qemu` 216 处，`__DATA` 有 4.4 MB zerofill（QEMU 全局状态）。
即**引擎代码确实进了 IPA**，不再是 SHELL_ONLY 外壳。
但**真机能否启动 guest 仍未验证** —— 受 2.3 的 JIT 权限约束，非越狱/无 entitlement
的设备上 TCG 无法申请可执行内存，这是运行时的硬限制，不是构建问题。

### 2.9 engine-latest 资产迁移：push 打包也走新引擎

`build-unsigned-ipa.yml` 有两条取引擎的路径：手动 dispatch 的完整流水线用同 run 的
`ios-engine-bundle` artifact；**push 自动打包**则由 `prepare-engine-link.sh` 回退到
`engine-latest` Release 的 `qemu-engine.tar.gz`。此前该 Release 仍是另一套
qemu-ios / TCI 解释器的旧产物（54 MB `libqemu-arm.a` + `libqemuutil.a` + `libfdt.a`），
所以只有手动 dispatch 能产出 `ENGINE_LINKED` 的 IPA。

本次把 `engine-latest` 整体迁移到 2.8 的新引擎（commit `f0de57c`）：删除旧 12 个资产，
上传 17 个新资产 —— `qemu-engine.tar.gz`（12.3 MB，平铺 14 个 `.a` + `include/` 下
315 个头 + `ENGINE_MANIFEST.json`）、`SHA256SUMS`、`ENGINE_MANIFEST.json`，以及 14 个
散装 `.a` 便于单独核对。Release 标题、`target_commitish` 与说明同步更新，并如实标注
TCG 后端为 aarch64 JIT、真机运行仍需 entitlement。

迁移过程中修掉两个让 push 路径失效的问题：

1. **`fetch_release_assets` 返回值反转**。`got` 是「至少下载成功一个」的布尔标志，
   却被直接 `return $got`，shell 里 `1` 表示失败，导致 tar 明明已落盘、release 分支
   仍被 `&&` 整条跳过，push 打包永远退化成 SHELL_ONLY 外壳。现改为显式反转。
   `link_firmware_kit` 的固件制备库回退也同时恢复正常。
2. **tar 打包漏掉头文件**。首次组装用了 `--no-recursion`，`include/` 只留下空目录条目；
   改为递归打包，与 `ios-engine-bundle` artifact 的结构一致。

验证：push 触发的 run `48763573221`（commit `850b7a1`）全绿，日志显示
`来源：release → .../extracted/libqemu-arm.a`、`tar 校验和通过`、`ENGINE_LINKED: true`、
Swift 编译带 `-DENGINE_LINKED`、ld64 链接命令带
`-Wl,-force_load,.../libqemu-arm.a` 且 `-dead_strip` 后成功。产出
Release `build-74` / `iOiEmulator_android404_arm64_850b7a1_b74.ipa`（98.5 MB），
`build-info.txt` 记 `engine_linked: true`；从 IPA 中精确抽取的 App 二进制
（2.0 MB）可检出 `emulator: ERROR:` / `emulator: WARNING:`、`goldfish` 50 处、
`qemu` 175 处、`qemu_ios_main` 与 `sys_icache_invalidate`。

至此 **dispatch 与 push 两条打包路径都接入了同一套新引擎**，不再需要手动迁移产物。

### 2.10 真机攻坚：从「点开始就闪退」到 MAP_JIT 运行时

`build-75` 在真机上点击「开始」即闪退，这是**构建打通后暴露的第一个运行时缺陷**，
与 2.3 的权限约束同源，但不是同一件事：

| 问题 | 旧代码行为 | 后果 |
| --- | --- | --- |
| `code_gen_prologue` 是 `exec.c` 里的 `static uint8_t[1024]`，位于数据段 | `tcg_qemu_tb_exec()` 直接把它当函数指针调用 | 执行第一条翻译块时 `EXC_BAD_ACCESS` |
| `map_exec()` 用 `mprotect(PROT_READ\|PROT_WRITE\|PROT_EXEC)` | iOS 一律拒绝，且原代码忽略返回值 | 「分配成功」的假象，崩溃点被推迟到 TB 执行 |
| 代码生成缓冲区来自 `qemu_malloc()` | 普通堆内存，永远不可执行 | 同上 |

[`engine/patches/ios-jit/`](../engine/patches/ios-jit/) 实现了 iOS 版运行时：

1. `mmap(MAP_JIT)` 分配一块 `PROT_READ|PROT_WRITE|PROT_EXEC` 映射，**prologue 与 TB 缓冲区都放在区内**，`code_gen_prologue` 由数组改成指针（`tcg/tcg.h` 同步改声明），上限收敛到 64 MB 以避开 jetsam；
2. A12+/arm64e 上 `mprotect(...PROT_EXEC)` 对 MAP_JIT 区域**永远失败**，因此用 `dlsym` 动态解析 `pthread_jit_write_protect_np` / `pthread_jit_write_protect_supported_np`，在 prologue 生成、每次 TB 生成前后做线程级 W↔X 切换；`map_exec()` 在 iOS 分支退化为空操作。用 `dlsym` 而非硬引用是为了避免 SDK 可用性标注差异造成 IPA 链接期 undefined symbol；
3. 能力探测 `ios_jit_probe()` 以「`mmap(MAP_JIT)` 是否成功」作为 entitlement 判据：有硬件 W^X 时**不能**用 `mprotect(PROT_EXEC)` 当判据（那是假阴性），只在 pre-A12 的 RWX 分支用它复核内核没剥掉 `PROT_EXEC`；
4. 导出 `qemu_ios_jit_status()`（0 无权限 / 1 RWX / 2 W^X 切换）。Swift 在启动前预检，无权限时抛 `EngineError.jitUnavailable`；`qemu_ios_main` 也做一次检查并返回 `rc=77`，**不再让 `exit(1)` 杀掉整个 App**；
5. `iOiEmulator/iOiEmulator.entitlements` 写入 iOS 版 JIT entitlement，`package-ipa.sh` 改用 `ldid -S<entitlements>` 把它写进 ad-hoc 签名；
6. `IOiEmulatorApp.swift` 把 stderr 重定向到 `Documents/qemu-runtime.log`（Info.plist 已开文件共享），并挂 SIGSEGV/SIGBUS/SIGILL/SIGABRT 处理器写 `backtrace_symbols_fd` 崩溃栈，便于真机取证。

**安装方式变成硬要求**：必须用 TrollStore 安装。AltStore / SideStore / Sideloadly 用自己的证书重签会丢掉 entitlement，此时 App 应明确报「JIT 权限不可用」而不是闪退。
核心库校验新增 `_qemu_ios_jit_status`，确保新补丁确实编进了 `libqemu-arm.a`。

### 2.11 巨魔里没有「Open with JIT」：entitlement 键名用错了

`build-27` 用 TrollStore 能装，但巨魔的 App 菜单里**没有「Open with JIT」**。查
[TrollStore 源码](https://github.com/opa334/TrollStore) 确认了两条硬事实：

- `TSAppTableViewController.m` 只在 `[appInfo isDebuggable]` 为真时添加该菜单项，而
  `TSAppInfo.isDebuggable` 的唯一判据是 **`get-task-allow`** entitlement；菜单背后的
  `RootHelper/jit.m` 用 `ptrace(PT_ATTACHEXC)` + `PT_DETACH` 给进程加 `CS_DEBUGGED`。
- iOS 上真正授权 `MAP_JIT` 的是 **`dynamic-codesigning`**；UTM 的 TrollStore IPA
  (`scripts/package.sh` 的 `create_fake_ipa`) 和 `jb_has_jit_entitlement()` 检测的都是它。

旧 entitlements 里的 `com.apple.security.cs.allow-jit` 来自 UTM 的
`QEMUHelper-unsigned.entitlements`，那是 **macOS hardened runtime** 的键，iOS 内核不认；
它既不能授权 MAP_JIT，也不是 `isDebuggable` 的判据 —— 两个问题同时被它掩盖了。

现在 `iOiEmulator.entitlements` 同时写入 `dynamic-codesigning` 与 `get-task-allow`：
前者让 `mmap(MAP_JIT)` 直接可用，后者让巨魔显示「Open with JIT」并额外提供
ptrace 加 `CS_DEBUGGED` 的独立路径。两者只对 CoreTrust 签名（TrollStore）有效；用普通
开发者证书重签带私有 entitlement 会被 AMFI 拒绝，这正是「必须巨魔」的原因。
`build-info.txt` 的 `jit_entitlement` 行与 `package-ipa.sh` 的签名前校验同步更新，
可在出包日志里直接核对。

---

## 三、验证状态

| 项 | 状态 |
| --- | --- |
| Swift 语法/类型检查 | **已验证** —— Swift 5.9.2 `swiftc -parse` 全部 12 个文件通过，Model + Engine 层 `-typecheck` exit 0；iOS 工程本体仍需 macOS |
| 镜像拉取与内嵌 | **已验证** —— 脚本本地跑通，四个文件产出且 gzip 完整性通过；CI 的 `ANDROID_IMAGE_EMBEDDED=true` |
| 引擎源码锁定 | **已验证** —— 浅克隆成功，commit 与 tag 一致，19 个 goldfish 文件齐备 |
| 宿主 ABI 层 | **已验证** —— Linux 上 `-Wall -Wextra -Werror` 编译 + 自测通过 |
| aarch64 TCG 后端 | **已验证** —— 交叉编译 TCG 核心并在 qemu-aarch64-static 下实际执行 6 组生成的 TB |
| QEMU 完整交叉编译（Linux aarch64） | **已验证** —— `build-qemu-aarch64.sh` 从干净状态产出 `emulator-target-arm.a` + 可运行 `qemu-android-arm`，aarch64 后端符号齐备 |
| 引擎命令行参数 | **已按源码校正**；自建 aarch64 QEMU 能在 qemu-user 下跑到 Android launcher 的 AVD setup 才停（非 TCG 问题），未进 guest 执行 |
| 宿主 ABI 接线 | **已验证** —— `ios-wiring/apply.sh` 把取帧/输入/运行态挂进 QEMU，`--bridge` 完整链接通过、符号齐备、幂等 |
| 宿主 ABI 编 arm64 iphoneos 库 | **已验证（macOS CI）** —— `build-engine.sh --ios` 在 `macos-15` runner 上编出 arm64 静态库，`lipo`/`nm` 核验通过（run `48569554907`） |
| iOS 依赖库交叉编译 | **已验证（macOS CI）** —— `build-ios-deps.sh` 在 `macos-15` runner 上 7/7 全成功，产出 13 个 `.a` + 15 个 `.pc`；此前从未在真实 macOS 上跑过 |
| iOS SDK 兼容性 | **已实测（iphoneos 18.5）** —— `MAP_JIT`/`pthread_kill` 可用；`epoll`/`eventfd`/`signalfd`/`prctl`/`O_DIRECT`/`gettid` 缺失，精确清单见 2.4 与 artifact `ios-sdk-probe` |
| QEMU iOS arm64 核心库 | **已验证（macOS CI）** —— `--cross-ios` 编出 arm64 Mach-O `libqemu-arm.a`（10.7 MB / 250 对象），`qemu_ios_main` 与全部宿主 ABI 符号齐备；SDK 适配清单见 2.8 |
| 引擎产物包 → IPA 链接 | **已验证** —— run `48757604587` 全绿，`-force_load` 链接通过、`ENGINE_LINKED: true`、Release `build-25` 已发布；二进制内含 QEMU 代码而非外壳 |
| `engine-latest` 资产迁移 / push 打包 | **已验证** —— Release 已替换为新引擎 17 个资产；修 `fetch_release_assets` 返回值反转后，push 触发的 run `48763573221` 产出 `build-74`，`engine_linked: true`、二进制含 QEMU 符号（2.9） |
| 真机启动 Android | **未验证** —— `build-75` 实测点「开始」闪退（数据段 prologue + `mprotect` 被拒），已按 2.10 改为 MAP_JIT + W^X 切换并加预检/崩溃日志；能否起 guest 取决于安装环境是否授予 JIT entitlement |
| 界面视觉 | **未在真机核对**，按设计稿的尺寸与色值实现 |

iOS 工程本体已由 macOS CI 的 `tuist generate` + `xcodebuild` 实际编译并归档通过（见 2.8）；
真机反馈已给出两轮第一手数据（点「开始」闪退 → 巨魔没有「Open with JIT」），修复分别见
2.10 与 2.11。下一步是在带正确 entitlement 的 TrollStore 安装环境下复测，并用
`Documents/qemu-runtime.log` 定位剩余的运行时问题。
