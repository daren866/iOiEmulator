# CI 流水线

三个 workflow，全部 `runs-on: macos-15`（Apple Silicon）。

| 文件 | 触发 | 职责 | 产物 |
| --- | --- | --- | --- |
| [`build-unsigned-ipa.yml`](../.github/workflows/build-unsigned-ipa.yml) | `push` / `workflow_dispatch` / `workflow_call` | **主链路**：拉镜像 → Tuist → archive → IPA → 发 Release | `.ipa` + `SHA256SUMS` + `build-info.txt` |
| [`engine-source.yml`](../.github/workflows/engine-source.yml) | `workflow_call` / `workflow_dispatch` | 浅克隆引擎源码、校验 commit、列 goldfish 设备 | `engine-source` artifact |
| [`engine-pipeline.yml`](../.github/workflows/engine-pipeline.yml) | `workflow_dispatch` | ① 源码校验 → ② 打包，一键串跑 | 同主链路 |

## 主链路做了什么

```
checkout（强制对齐到目标 commit）
  ↓
scripts/fetch-android-image.sh      ← 下载 98 MB zip，校验 SHA1，取出 4 个启动件
  ↓                                  产出 557 MB 到 iOiEmulator/AndroidImage/
scripts/prepare-engine-link.sh      ← 有 libqemu-arm.a 就接入，没有就退化
  ↓
tuist generate                      ← Project.swift 条件化把镜像列为资源
  ↓
xcodebuild archive                  ← 未签名 arm64
  ↓
校验 4 个镜像文件确实在 .app 里       ← 防止「资源没打进 bundle」静默失败
  ↓
scripts/package-ipa.sh              ← ldid 伪签名 + zip + SHA256
  ↓
上传 artifact + 发 Release
```

`push` 不触发引擎编译（那要几十分钟），只跑打包，约 15–25 分钟（大头是镜像下载与 gzip）。

## 为什么没有「编译 QEMU」的 job

目标引擎从 `qemu-ios`（meson/ninja，自带 `contrib/ios-app` 宿主层）换成了 AOSP QEMU 0.13 分支（`android-configure.sh` + make，**没有** iOS 宿主层）。原来那套流水线对这个源码树不适用，需要按新构建系统重写，还要先补 iOS 宿主嵌入层。

与其留一个必然失败的 job，不如显式留空。打包链路本身不依赖引擎是否编通 —— 没有 `libqemu-arm.a` 时 `Project.swift` 自动退化成「界面外壳 + 内嵌镜像」。

## 手动触发

- **只打包**：Actions → `Build Unsigned IPA` → Run workflow
  - `skip_image=true` 可跳过镜像，出一个几十 MB 的纯界面外壳（调试界面很快）
- **校验引擎源码**：Actions → `引擎 ① 源码校验` → Run workflow
- **全链**：Actions → `引擎 ⋯ 源码校验 → 打包` → Run workflow

## 排查

| 现象 | 原因 / 处理 |
| --- | --- |
| `fetch-android-image.sh` 报 SHA1 不符 | Google 更新了 `armeabi-v7a-15_r05.zip`。核对 `sys-img2-1.xml` 里的 checksum，改脚本顶部 `ZIP_SHA1` / `ZIP_BYTES` |
| 镜像步骤超时 | runner 到 `dl.google.com` 慢。可先本地跑 `just fetch-image`，把 `iOiEmulator/AndroidImage/` 提交到临时分支（注意 550 MB，GitHub 单文件 100 MB 限制会拦，需 LFS 或拆分） |
| `tuist generate` 报资源路径不存在 | `AndroidImage/` 里只有 `.gitkeep`。`Project.swift` 的 `androidImageReady` 靠 `android404_` 前缀判断，没有就自动不列资源 —— 若仍报错，检查是不是手工加过路径 |
| `.app` 里找不到 `android404_system` | 资源没被打进 bundle。看 `tuist generate` 后 `.xcodeproj` 的 Resources 阶段；也可能是 `AndroidImage/*` 被 `.gitignore` 影响（`.gitkeep` 有 `!` 例外，其他文件本来就该忽略） |
| `fetch-engine.sh` commit 不符 | 有人改了 tag 指向或 `SOURCES.json` 的 `commit`。两者必须一致 |
| IPA 里镜像在但启动报「缺少镜像」 | `AndroidImage.url(for:)` 会探测 bundle 根和 `AndroidImage/` 子目录两处；若 Tuist 换了资源布局，两处都探测不到就补第三种路径 |
| archive 体积暴涨 | 镜像 557 MB 是预期的。`skip_image=true` 可验证是不是镜像导致 |

## 构建信息

`build-info.txt` 会记录 `guest_os`、`android_image`（是否内嵌）、`android_image_kb`、`engine_linked`，方便事后核对某个 IPA 到底带了什么。
