#!/usr/bin/env bash
# 把 xcodebuild archive 产出的未签名 .app 打成侧载用 .ipa。
# CI 与本地共用同一份逻辑，避免工作流里塞一长串 shell。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="${APP_NAME:-iOiEmulator}"
ARCHIVE_PATH="${ARCHIVE_PATH:-$ROOT/build/iOiEmulator.xcarchive}"
IPA_DIR="${IPA_DIR:-$ROOT/build/ipa}"
SHORT_SHA="$(echo "${GITHUB_SHA:-local}" | cut -c1-7)"
IPA_NAME="${IPA_NAME:-${APP_NAME}_unsigned_arm64_${SHORT_SHA}.ipa}"

echo "== 定位 .app =="
APP_DIR="$ARCHIVE_PATH/Products/Applications"
if [ ! -d "$APP_DIR" ]; then
  echo "ERROR: 找不到 $APP_DIR" >&2
  exit 1
fi
APP_BUNDLE="$(find "$APP_DIR" -maxdepth 1 -name '*.app' -type d | head -n 1)"
if [ -z "$APP_BUNDLE" ]; then
  echo "ERROR: $APP_DIR 中没有 .app" >&2
  exit 1
fi
BUNDLE_BASE="$(basename "$APP_BUNDLE" .app)"
BIN="$APP_BUNDLE/${BUNDLE_BASE}"
if [ ! -f "$BIN" ]; then
  BIN="$APP_BUNDLE/$APP_NAME"
fi
if [ ! -f "$BIN" ]; then
  echo "ERROR: 找不到主可执行文件" >&2
  exit 1
fi
echo "  app : $APP_BUNDLE"
echo "  bin : $BIN"

echo "== 校验架构 =="
lipo -info "$BIN"
if ! lipo -archs "$BIN" | grep -qw arm64; then
  echo "ERROR: 二进制不含 arm64" >&2
  exit 1
fi

echo "== 修复可执行权限 =="
chmod +x "$BIN"

echo "== ad-hoc 伪签名 + iOS JIT entitlements（TrollStore 需要）=="
ENT="$ROOT/iOiEmulator/iOiEmulator.entitlements"
if [ -f "$ENT" ]; then
  echo "  entitlements: $(basename "$ENT")"
  # iOS 的 JIT entitlement 是 dynamic-codesigning；get-task-allow 让巨魔
  # 显示「Open with JIT」（TSAppInfo.isDebuggable 的判据）。两个都要在。
  /usr/libexec/PlistBuddy -c "Print :dynamic-codesigning" "$ENT" 2>/dev/null \
    || echo "WARN: 缺少 dynamic-codesigning，iOS 不会授予 MAP_JIT" >&2
  /usr/libexec/PlistBuddy -c "Print :get-task-allow" "$ENT" 2>/dev/null \
    || echo "WARN: 缺少 get-task-allow，巨魔不会显示 Open with JIT" >&2
fi
if command -v ldid >/dev/null 2>&1; then
  if [ -f "$ENT" ] && ldid -S"$ENT" "$BIN"; then
    echo "  ldid -S<entitlements> 完成（dynamic-codesigning / get-task-allow 已写入代码签名）"
  elif ldid -S "$BIN"; then
    echo "WARN: 带 entitlement 签名失败，退化为普通 ad-hoc 签名（JIT 不可用）" >&2
  else
    echo "WARN: ldid 失败，产出纯未签名 IPA" >&2
  fi
else
  echo "WARN: 未找到 ldid，产出纯未签名 IPA（可用 AltStore 等重签）" >&2
fi

echo "== 打包 Payload =="
rm -rf "$IPA_DIR/Payload" "$IPA_DIR/$IPA_NAME"
mkdir -p "$IPA_DIR/Payload"
cp -R "$APP_BUNDLE" "$IPA_DIR/Payload/"
find "$IPA_DIR/Payload" -name '.DS_Store' -delete
( cd "$IPA_DIR" && zip -qry "$IPA_NAME" Payload )

echo "== 生成校验值与构建信息 =="
( cd "$IPA_DIR" && shasum -a 256 "$IPA_NAME" > SHA256SUMS )

XCODE_VER="$(xcodebuild -version 2>/dev/null | head -n 1 || echo 'unknown')"
SDK_VER="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo 'unknown')"
cat > "$IPA_DIR/build-info.txt" <<EOF
iOi模拟机 unsigned IPA build info
-----------------------------------
ipa            : $IPA_NAME
commit         : ${GITHUB_SHA:-local}
short_sha      : $SHORT_SHA
branch         : ${GITHUB_REF_NAME:-local}
run_number     : ${GITHUB_RUN_NUMBER:-local}
app_name       : $APP_NAME
bundle_id      : com.daren866.iOiEmulator
display_name   : iOi模拟机
arch           : arm64
min_os         : 15.0
signing        : none (ad-hoc ldid signature may be present)
xcode          : $XCODE_VER
iphoneos_sdk   : $SDK_VER
guest_os       : Android 4.0.4 (API 15, goldfish arm)
android_image  : ${ANDROID_IMAGE_EMBEDDED:-false} (kernel/ramdisk/system + userdata.gz in bundle)
android_image_kb: ${ANDROID_IMAGE_SIZE_KB:-0}
engine_linked  : ${ENGINE_LINKED:-false} (libqemu-arm.a linked when true)
jit_entitlement: $([ -f "$ENT" ] && echo 'dynamic-codesigning + get-task-allow (TrollStore required; Open with JIT available)' || echo 'none')
built_at       : $(date -u '+%Y-%m-%dT%H:%M:%SZ')
EOF

echo "== 产物 =="
ls -lh "$IPA_DIR/$IPA_NAME"
cat "$IPA_DIR/SHA256SUMS"
echo "OK: $IPA_DIR/$IPA_NAME"
