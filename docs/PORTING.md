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

### 2.2 待补的 iOS 宿主嵌入层

AOSP QEMU 0.13 分支是 POSIX/Linux 假设的，要跑在 iOS 上至少得补：

| 模块 | 现状 | 要做的 |
| --- | --- | --- |
| 显示 | `hw/goldfish_fb.c` 往一块内存写像素，无 iOS 后端 | 加一个 `qemu_ios_ui_frame()` 式的取帧 ABI（可参考 qemu-ios 的 `qemu-ios-ui.c`），上层用 `CADisplayLink` 轮询 → `CGImage` → `UIImageView`（`QemuEngineHostView` 已经写好了，等引擎供帧） |
| 输入 | `hw/goldfish_events_device.c` 走 PS/2 式事件队列 | 补触摸注入（`qemu_ios_ui_touch`）与**按键注入**（`qemu_ios_ui_key(keycode, down)`，目前缺失） |
| 主循环 | `vl-android.c` 依赖 `pthread_kill` 唤醒 vCPU 线程、`signalfd` | iOS 没有 `signalfd`，需换成 `pthread_cond` / `mach` 端口唤醒 |
| 块设备 | 依赖 `pread`/`pwrite` + `O_DIRECT` | iOS 沙盒支持 `pread`/`pwrite`，但 `O_DIRECT` 要去掉 |
| 网络 | `slirp-android` | 可先禁用，Android 起来不需要网络也能到桌面 |

### 2.3 交叉编译

AOSP QEMU 的构建入口是 `android-configure.sh`（不是上游 `configure`），产物用 `make`，不是 meson/ninja。原来那套 `configure-engine-ios.sh` / `build-engine-lib.sh` 全部作废，需要按新构建系统重写。

依赖仍然要先编成 iOS 静态库：glib、pixman（`scripts/build-ios-deps.sh` + `ios-deps.json` 是可用起点，未针对新 QEMU 验证）。

### 2.4 按键注入 ABI

悬浮窗六个键已经接到 `GuestKey`（`back=4`、`home=3`、`appSwitch=187`、`power=26`、`volumeUp=24`、`volumeDown=25`，取自 `KeyEvent.java`），但引擎侧没有通道，`QemuEngineBridge.sendKey` 目前只写日志。补法：在 `hw/goldfish_events_device.c` 加一个入口，导出 `qemu_ios_ui_key`，桥接层改成 `@_silgen_name` 调用。

### 2.5 性能预期

TCG 纯软件翻译 ARM32 guest，无 JIT。参考同类项目，Android 4.0.4 的启动大概需要数分钟，桌面滑动可能只有个位数帧率。这是全系统模拟的固有代价，不是实现缺陷。

---

## 三、验证状态

| 项 | 状态 |
| --- | --- |
| Swift 代码编译 | **未验证** —— 本机是 Linux，无 Xcode/`swiftc`，无法编译 iOS 工程 |
| 镜像拉取与内嵌 | **已验证** —— 脚本本地跑通，四个文件产出且 gzip 完整性通过 |
| 引擎源码锁定 | **已验证** —— 浅克隆成功，commit 与 tag 一致，19 个 goldfish 文件齐备 |
| 引擎交叉编译 | **未开始** |
| 真机启动 Android | **未做** |
| 界面视觉 | **未在真机核对**，按设计稿的尺寸与色值实现 |

上面「未验证」的两项只能靠 macOS 上的 `tuist generate` + `xcodebuild` 与真机侧载来确认。CI 每次 push 都会跑一遍编译，那是最早能拿到真实反馈的地方。
