# engine/

本目录存放**引擎源码的锁定清单**，不直接存放源码（21 MB 工作树，且属 GPL）。

- `SOURCES.json` — 引擎仓库、tag、commit、许可、构建入口。
- `host/` — **已实装**的宿主 ABI 层（帧队列 / 输入队列 / QEMU glue / 自测）。
- `vendor/` — `scripts/fetch-engine.sh` 的落地目录，已被 `.gitignore` 忽略。

## 目标引擎

**AOSP 的 QEMU 分支**：`platform/external/qemu` @ `android-4.0.4_r2.1`
commit `7c36dab6d61ab61b2a2f8034938fc686c68d4960`

选它的唯一理由：只有它带 **goldfish** 设备模型，而 Android SDK 的 4.0.4 ARM 镜像就是给 goldfish 板子编译的。上游 `qemu/qemu` 没有 goldfish 机器，跑不了。

## 拉取

```bash
bash scripts/fetch-engine.sh          # 浅克隆 + 校验 commit + 删 .git + 写 .commit 戳
```

解包后的目录 `vendor/qemu-android-4.0.4_r2.1/`：

- `hw/goldfish_*.c` — 19 个 goldfish 设备模型（pipe / events / audio / battery / nand / fb / camera…）
- `target-arm/` — ARM 指令翻译
- `vl-android.c` — Android 专用的 QEMU 主循环
- `android-configure.sh` — **构建入口，不是上游的 `configure`**

## 两个坑

1. **不要用 tarball 哈希锁定**。`android.googlesource.com` 的 `+archive/<ref>.tar.gz` 是服务端动态打包，同一 ref 两次下载字节数都不同（实测 4033978 / 4033332）。只有 git commit 是可复现的锚点。
2. **没有 iOS 宿主层，也没有 aarch64 TCG 后端**。这个分支是 POSIX/Linux 假设的，`tcg/` 下只有 32 位 ARM / i386 / x86_64 / PPC / SPARC；iOS 15 是 arm64-only。宿主 ABI 层已在 `host/` 实装并自测，但 QEMU 核心的 aarch64 移植仍是硬阻塞 —— 见 [docs/PORTING.md](../docs/PORTING.md) 与 [host/README.md](host/README.md)。

## 边界

不要把 Android 系统镜像、或任何编好的 `.a` 放进本目录或提交到 git。
镜像由 `scripts/fetch-android-image.sh` 在打包前现拉。
