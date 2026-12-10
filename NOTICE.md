# 授权与第三方声明

本仓库的 **App 外壳、Swift 抽象层、CI 工作流与脚本** 采用 MIT 许可（见 `LICENSE`）。

## 引擎代码是 GPL，不是 MIT

`engine/SOURCES.json` 锁定并可由 `scripts/fetch-engine.sh` 拉取的引擎源码：

| 项目 | 版本 | 许可证 |
| --- | --- | --- |
| `platform/external/qemu`（AOSP QEMU 分支） | `android-4.0.4_r2.1` | **GPL-2.0** |
| 上游 QEMU（该分支的基线） | 0.13/1.0 时代 | GPL-2.0（部分文件为其他兼容许可） |

一旦把 `libqemu-arm` 链接进 App，**整个组合作品必须按 GPL-2.0 条款提供对应源代码**，
并保留各组件自带的许可证与源码声明（GLib、pixman、zlib 等）。

因此：

- 自用 / 侧载：没问题，但不要误以为可以闭源分发。
- 任何形式的公开分发：需随 IPA 提供完整对应源码与构建脚本，或取得全部版权持有人授权。
- App Store 分发：还存在 GPLv2 与 App Store 条款的已知冲突（2011 年 VLC 下架即此类），
  且本类应用本身也难过审（2.5.2 / 4.7）。

## Android 系统镜像

`scripts/fetch-android-image.sh` 拉取的是 Google 通过 Android SDK 分发的
**`system-images;android-15;default;armeabi-v7a`**（Android 4.0.4，API 15）。

- 该镜像的版权归 Google / AOSP 贡献者所有，随 SDK 以 Android SDK 许可条款分发
- 本仓库的 **git 树不含镜像**（单文件远超 GitHub 100 MB 限制），由 CI 在打包前下载
- **产出的 IPA 内含镜像**。这属于「自用侧载」范畴；再分发前请自行确认符合
  Android SDK 许可与所在地法律
- Android 是 Google LLC 的商标；本项目与 Google 无任何关联

## 与本项目无关的商标

Apple、iPhone、iOS 是 Apple Inc. 的商标。本项目与 Apple 无任何关联，
不使用、也不包含任何 Apple 固件、IPSW、解密组件或 SDK 内容。

## 参考与致谢

- 引擎源码：[AOSP `platform/external/qemu`](https://android.googlesource.com/platform/external/qemu)
- iOS 宿主嵌入层（显示/输入/帧轮询 ABI）的写法参考了
  [`blake-lucas/qemu-ios`](https://github.com/blake-lucas/qemu-ios) 的
  `contrib/ios-app/`，该部分同为 GPL-2.0
- UML 路线与「在 iOS 上跑 Android」的可行性判断参考了
  [`imxieyi/Kernarium`](https://github.com/imxieyi/Kernarium)（GPL-2.0-or-later）。
  本项目最终没有采用 UML，原因见 `README.md`「为什么不是 Kernarium 那套」
- 工程结构与工作流参考自 `daren866/gudaoios-testyes`（Tuist SwiftUI Starter，MIT，
  Copyright 2025 Fabian S. Klinke），已按要求改名、重写并增加 Releases 发布能力
