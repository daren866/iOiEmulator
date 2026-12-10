set dotenv-load := true
set shell := ["bash", "-eo", "pipefail", "-c"]

project_name := "iOiEmulator"
default_scheme := "iOiEmulator"
simulator_device := "iPhone 16 Pro"
simulator_os := "18.2"

alias b := build
alias t := test
alias o := open
alias a := archive-unsigned

default:
    @just --list

# 生成 Xcode 工程（CI 也用这一条）
[group('ios')]
generate:
    tuist generate --no-open

# 模拟器构建
[group('ios')]
build scheme=default_scheme device=simulator_device os=simulator_os: (generate)
    tuist xcodebuild build -workspace {{ project_name }}.xcworkspace -scheme {{ scheme }} -destination 'platform=iOS Simulator,name={{ device }},OS={{ os }}'

# 单元测试
[group('ios')]
test scheme=default_scheme device=simulator_device os=simulator_os: (generate)
    tuist test {{ scheme }} --device "{{ device }}" --os "{{ os }}" --no-selective-testing

[group('ios')]
open: (generate)
    open {{ project_name }}.xcworkspace

# 本地产出未签名 arm64 archive（与 CI 同一组参数）
[group('packaging')]
archive-unsigned: (generate)
    xcodebuild clean archive \
        -workspace {{ project_name }}.xcworkspace \
        -scheme {{ default_scheme }} \
        -configuration Release \
        -destination 'generic/platform=iOS' \
        -archivePath "$PWD/build/{{ project_name }}.xcarchive" \
        CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=NO IPHONEOS_DEPLOYMENT_TARGET=15.0 \
        ENABLE_BITCODE=NO SKIP_INSTALL=NO COMPILER_INDEX_STORE_ENABLE=NO

# 把 archive 打成 IPA（CI 共用 scripts/package-ipa.sh）
[group('packaging')]
package:
    bash scripts/package-ipa.sh

# 一步到位：archive + 打包
[group('packaging')]
ipa: (archive-unsigned) (package)

# ---------------------------------------------------------------- 镜像
# 拉 Android 4.0.4 镜像到 iOiEmulator/AndroidImage/（约 557 MB）
[group('image')]
fetch-image:
    bash scripts/fetch-android-image.sh

# 强制重拉（忽略已有文件）
[group('image')]
fetch-image-force:
    FORCE_IMAGE_FETCH=1 bash scripts/fetch-android-image.sh

# 用本机已装的 Android SDK 镜像，免下载
[group('image')]
fetch-image-local dir:
    ANDROID_SYSTEM_IMAGE_DIR={{ dir }} bash scripts/fetch-android-image.sh

# ---------------------------------------------------------------- 引擎
# 校验 / 拉取引擎源码（AOSP QEMU @ android-4.0.4_r2.1）
[group('engine')]
fetch-engine:
    bash scripts/fetch-engine.sh

# QEMU1 完整 aarch64 交叉编译（需 gcc/g++-aarch64-linux-gnu + qemu-user-static）
[group('engine')]
build-qemu-aarch64:
    bash scripts/build-qemu-aarch64.sh --verify

# 连宿主 ABI 接线一起编译（取帧/输入/运行态挂到 QEMU）
[group('engine')]
build-qemu-bridge:
    bash scripts/build-qemu-aarch64.sh --bridge

# 引擎就绪检查（列出剩余 BLOCKERS）
[group('engine')]
engine-check:
    bash scripts/build-engine.sh --check

# 带镜像的完整本地打包
[group('engine')]
ipa-with-image: (fetch-image) (generate) (package)

# 注意：build-qemu-aarch64 产出的是 Linux aarch64 核心库（验证后端可完整编过），
# 不是 iOS arm64 的 libqemu-arm.a。后者还需 Xcode/iOS SDK + 主循环改造，
# 见 docs/PORTING.md。没有 libqemu-arm.a 时 Project.swift 自动退化成
# 「界面外壳 + 内嵌镜像」的构建，IPA 照常产出。
