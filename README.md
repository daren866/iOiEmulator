# iOi模拟机 (iOiEmulator)

在 **iOS 15+ arm64** 上跑 **Android 4.0.4（Ice Cream Sandwich, API 15）** 的自用侧载项目。

- **界面已完成**：设置页 → 启动页 → 安卓画面 + 悬浮控制窗，按设计稿实现
- **镜像已内嵌**：Android 4.0.4 的 kernel / ramdisk / system / userdata 打进 IPA（约 557 MB）
- **引擎已链接进 IPA**：QEMU1 已交叉编译成 iOS arm64 静态库并 `-force_load` 链入（10.7 MB / 250 对象），二进制内含 QEMU 代码而非外壳
- **运行时尚未验证完成**：TCG 需要 JIT entitlement，必须有 TrollStore 之类的侧载环境；见 [「还剩什么」](#还剩什么)
- **自动打包**：任意分支有新提交 → GitHub Actions 在 `macos-15` 产出未签名 arm64 IPA → 发布到 Releases

> ⚠️ 现状要说清楚：**编译、链接、打包三步都真实可复现；真机启动 Android guest 仍未验证。**
> 旧构建点「开始」会闪退（prologue 在数据段 + `mprotect(PROT_EXEC)` 被拒），当前版本已改为 `MAP_JIT` 并在无权限时明确报错。
> 我没有拿一个黑屏 App 冒充能跑的模拟器。

---

## 界面

三段式单向流程，不是 TabView。

| 页面 | 内容 |
| --- | --- |
| **设置页** | 白底，大标题「iOi模拟机」；浅灰圆角卡片里五项参数：Android版本 4.0 / RAM（胶囊输入，默认 512 MB）/ 核心（默认 2）/ Disk大小（默认 4 GB）/ 渲染方式（CPU渲染 ▾）；底部绿色「开始」 |
| **启动页** | 灰底，左上「准备中」、右上计时；半透明白卡片列出 系统镜像 / Linux内核 / 存储 / 开始 四行；下方「开机时将自动进入」 |
| **安卓画面** | 三层叠放：① 安卓实时画面 ② 半透明黑遮罩 ③ 悬浮控制窗 |

悬浮控制窗（对应设计稿第三、四张）：

- **展开前**：右缘一颗半透明白色圆球「G」，左侧一个小三角提示可点
- **展开后**：圆球左移，右侧展开两列圆角面板 —— 左列「返回 ◀ / 桌面 ● / 多任务 ■」，右列「电源 / 音量+ / 音量−」
- 面板底色是 **白色 50% 透明**，叠在纯黑画面上呈灰色；直接写死灰色的话，叠在亮色画面上会偏白

---

## 为什么不是 Kernarium 那套

[Kernarium](https://github.com/imxieyi/Kernarium) 的思路是 **User-mode Linux**：内核编成原生 arm64 直接跑，只模拟用户态指令（iSH 风格解释器）。确实比全系统模拟快得多。

但它和本项目的两个硬约束冲突：

| 约束 | Kernarium 实际要求 | 冲突点 |
| --- | --- | --- |
| **iOS 版本** | `IPHONEOS_DEPLOYMENT_TARGET = 26.0` | 要求 iOS 15，差 11 个大版本 |
| **Android 版本** | 自建 Android **17 (LineageOS 24)** + 4 KiB mainline 6.18 内核 | 要的是 Android **4.0.4** |

更根本的是：**Android 4.0.4 跑不上现代 UML 内核。** ICS 的 bionic、init、Dalvik 和 SurfaceFlinger 都依赖 2.6.x 时代的内核 ABI（ashmem/binder 的老接口、goldfish 图形 HAL、老 linker 行为），Kernarium 那条 6.18 主线内核配 Android 配置是给现代 Android 准备的，ICS 的用户态起不来。

所以「Kernarium 思路」在 iOS 15 + Android 4.0.4 这个组合下走不通。**能同时满足这两个约束的只有全系统 QEMU**：

- QEMU 的 TCG 动态翻译不依赖任何 iOS 26 API，iOS 15 上能跑
- Android SDK 官方就有 4.0.4 的 ARM 镜像，不用自己造
- 代价是纯软件模拟，比 UML 慢一到两个数量级

这是取舍，不是偏好。如果哪天把目标放宽到 iOS 26 + 现代 Android，UML 才是更优解。

---

## 引擎源码

`engine/SOURCES.json` 锁定的是 **AOSP 的 QEMU 分支**：

| 项 | 值 |
| --- | --- |
| 仓库 | `platform/external/qemu`（android.googlesource.com） |
| 标签 | `android-4.0.4_r2.1` |
| commit | `7c36dab6d61ab61b2a2f8034938fc686c68d4960` |
| 许可 | GPL-2.0 |
| 基线 | QEMU 0.13/1.0 时代，构建入口 `android-configure.sh` |

选它的唯一理由：**只有这个分支带 goldfish 设备模型**（`hw/goldfish_*.c` 共 19 个：pipe / events / audio / battery / nand / fb / camera…），而 SDK 的 4.0.4 镜像就是给 goldfish 板子编译的。上游 `qemu/qemu` 没有 goldfish 机器，跑不了。

> 锁定锚点是 **git commit 而不是 tarball 哈希**。`android.googlesource.com` 的 `+archive/<ref>.tar.gz` 是服务端动态打包，同一 ref 两次下载字节数都不同（实测 4033978 / 4033332），文件哈希根本不可复现。

---

## 内嵌镜像

`scripts/fetch-android-image.sh` 从 `system-images;android-15;default;armeabi-v7a` 取出四个启动件：

| 文件 | 大小 | 说明 |
| --- | --- | --- |
| `android404_kernel` | 2.3 MB | goldfish zImage（Linux 2.6.39） |
| `android404_ramdisk` | 162 KB | ramdisk.img |
| `android404_system` | 550 MB | ext4 只读根分区 |
| `android404_userdata.gz` | 4.3 MB | userdata.img 的 gzip（2 GiB 空 ext4，首启解压到沙盒） |
| **合计** | **约 557 MB** | 全部打进 `.app` |

`userdata` 必须压：SDK 里那个是 2 GiB 的空 ext4，原样塞进 IPA 会让 `.app` 变成 2.5 GB；压完只有 4.3 MB，首启用 zlib 的 `gzFile` 流式解压一次。

镜像**不入 git**（单文件远超 GitHub 100 MB 限制，且属 Google 分发的 SDK 镜像），CI 在打包前现拉现用。想省流量可以指向本机已装的 SDK：

```bash
just fetch-image-local ~/Library/Android/sdk/system-images/android-15/default/armeabi-v7a
```

---

## Actions

| 文件 | 触发 | 职责 |
| --- | --- | --- |
| `build-unsigned-ipa.yml` | `push` / 手动 / 被调用 | **主链路**：拉镜像 → Tuist → archive → IPA → 发 Release |
| `engine-source.yml` | 手动 / 被调用 | 浅克隆引擎源码，校验 commit，列出 goldfish 设备 |
| `engine-pipeline.yml` | 手动 | 源码校验 → 打包，一键串跑 |

全部显式 `runs-on: macos-15`。`push` 只跑打包（含镜像拉取，约 15–25 分钟），不触发引擎编译。

**没有「编译 QEMU」的 job**：目标引擎从 qemu-ios（meson/ninja + 自带 `contrib/ios-app` 宿主层）换成了 AOSP QEMU 0.13 分支（`android-configure.sh` + make，**没有** iOS 宿主层）。原来那套流水线对这个源码树不适用，需要按新构建系统重写，还要先补一个 iOS 宿主嵌入层。与其放一个必然失败的 job，不如显式留空 —— 见 [docs/PORTING.md](docs/PORTING.md)。

---

## 侧载

Releases 里的 `iOiEmulator_android404_arm64_*.ipa`：

- **TrollStore**：iOS 14.0–16.6.1 / 17.0 可直接导入（`ldid -S` 已伪签名）
- **JIT**：IPA 已带 `dynamic-codesigning`；`get-task-allow` 让巨魔显示
  「Open with JIT」（App 列表中点 App → Open with JIT，会通过 ptrace 追加
  `CS_DEBUGGED`）。没有 JIT 权限时点「开始」会明确报错，不会闪退
- **AltStore / SideStore / Sideloadly**：可装界面，但重签会丢掉 JIT entitlement，
  引擎无法启动；这份源码树没有 TCI 解释器，没有替代路线

---

## 本地构建（需 macOS + Xcode）

```bash
brew install tuist ldid
just fetch-image        # 拉 Android 4.0.4 镜像（约 557 MB）
just ipa                # Tuist 生成工程 → archive → IPA
```

`just` 里还有 `fetch-image-force`（强制重拉）、`fetch-engine`（校验引擎源码）。

---

## 还剩什么

界面、镜像、打包链、**宿主 ABI 层**都已完成并验证；缺的是 QEMU 核心。按依赖顺序：

1. **已完成：宿主 ABI** —— `engine/host/` 提供了带锁的帧队列与事件队列，六键以 Linux evdev keycode 注入 goldfish_events，`QemuEngineBridge` 的命令行参数也已按 AOSP 源码校正（`-M android_arm`、`-nand` 分区）。`bash scripts/build-engine.sh --self-test` 通过
2. **TCG 后端已实装（路线 A）** —— `engine/patches/tcg-aarch64/` 把 QEMU 2.x 的 AArch64 指令编码移植成 0.13 API 的后端；交叉编译 + 在 `qemu-aarch64-static` 下实际执行 6 组生成代码全部通过。它是最小化可用版本：softmmu 走 helper、可选 opcode 未启用
3. **QEMU 核心 Linux aarch64 交叉编译已跑通** —— `bash scripts/build-qemu-aarch64.sh --verify` 从干净状态产出 `emulator-target-arm.a`（8.7 MB / 64 对象）与可运行 `qemu-android-arm`，aarch64 后端符号齐备。`scripts/build-engine.sh --check` 的 `BLOCKERS` 从 2 降到 1
4. **宿主 ABI 接线已实装** —— `engine/patches/ios-wiring/apply.sh` 把取帧/按键接到 goldfish 设备，`--bridge` 完整链接通过、符号齐备。审计确认原以为要重写的主循环其实不用动（signalfd 无调用者、pthread_kill 仅 KVM 用、主循环是 `select()`）
5. **已完成：iOS arm64 编译 + 链接 + 打包** —— `libqemu-arm.a`（arm64 Mach-O / 250 对象）已由 macOS CI 编出，`-force_load` 链接进 IPA，`engine-latest` 资产迁移后 push 打包也稳定带引擎（见 [docs/PORTING.md 2.8–2.9](docs/PORTING.md)）
6. **剩余硬阻塞：运行时 JIT 权限** —— TCG 需要可执行内存。旧 IPA 点击「开始」即闪退，根因是 `code_gen_prologue` 在数据段、`map_exec()` 的 `mprotect(PROT_EXEC)` 被 iOS 拒绝且返回值被忽略。`engine/patches/ios-jit/` 已把它改成 `MAP_JIT` + `pthread_jit_write_protect_np` 线程级 W^X 切换，并加了 `qemu_ios_jit_status()` 预检（无权限时明确报错而非闪退）、`Documents/qemu-runtime.log` 崩溃栈日志。**必须用 TrollStore 安装**让 `dynamic-codesigning` 生效；`get-task-allow` 让巨魔显示「Open with JIT」作为第二条 JIT 路径（见 [PORTING.md 2.11](docs/PORTING.md)）。普通重签会丢掉这两个 entitlement
7. **性能 / 真机验证** —— guest 能否起来、帧率多少，只能在带 JIT 权限的真机上确认；这份源码树没有 TCI 解释器，无 JIT 权限时没有替代路线

细节见 [docs/PORTING.md](docs/PORTING.md) 和 [engine/host/README.md](engine/host/README.md)。

---

## 边界

- **不可上架 App Store**：2.5.2（下载/执行改变功能的代码）、4.7（模拟 Android 不属复古游戏主机）、GPLv2 与 App Store DRM 冲突。仅限自用侧载 / 越狱 / 企业签名
- **GPL-2.0 传染性**：链接 QEMU 后整体须开源，见 [NOTICE.md](NOTICE.md)
- **镜像版权**：Android 系统镜像来自 Google 分发的 SDK，随 IPA 分发仅限自用

## 目录

```
.github/workflows/   3 个 macOS workflow
iOiEmulator/
  Views/             SettingsView / BootView / EmulatorView / FloatingControlsView
  Model/             VMConfiguration / AndroidImage / ImageStaging
  Engine/            EmulatorEngine 抽象 + 占位实现
  AndroidImage/      内嵌镜像落地目录（.gitkeep 占位，内容不入库）
EngineLinked/        条件编译的宿主 ABI 桥接（仅链接引擎时纳入）
engine/SOURCES.json  引擎源码锁定清单
scripts/             镜像/源码/链接/打包脚本（CI 与本地共用）
docs/PORTING.md      移植状态与剩余工作
docs/CI.md           流水线与排查
```
