#!/usr/bin/env bash
# 把 Android 4.0.4（API 15）ARM 系统镜像准备进 iOiEmulator/AndroidImage/，
# 供 Tuist 打进 IPA。CI 与本地共用。
#
# 来源二选一：
#   1) 已有 SDK：设 ANDROID_SYSTEM_IMAGE_DIR 指向
#      <sdk>/system-images/android-15/default/armeabi-v7a
#   2) 没有就现拉：从 dl.google.com 下载 armeabi-v7a-15_r05.zip（约 98 MB），
#      校验 SHA1 后解压。
#
# 产出（都写进 iOiEmulator/AndroidImage/）：
#   android404_kernel        goldfish zImage
#   android404_ramdisk       ramdisk.img
#   android404_system        system.img，ext4 只读根分区（约 550 MB）
#   android404_userdata.gz   userdata.img 的 gzip（2 GiB 的空 ext4，压完约 17 MB）
#
# 为什么 userdata 要压：SDK 里那个 userdata.img 是 2 GiB 的空 ext4，
# 原样塞进 IPA 会让 .app 变成 2.5 GB；压完只有十几 MB，首启解压一次即可。
#
# 注意：本脚本「故意不用 set -u」。macOS 自带 bash 3.2 对未赋值变量与
# 非 ASCII 变量名处理有缺陷，配合 set -u 会误报 unbound variable。
set -eo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/iOiEmulator/AndroidImage"
WORK="$ROOT/.engine-work/android-image"

ZIP_NAME="armeabi-v7a-15_r05.zip"
ZIP_URL="https://dl.google.com/android/repository/sys-img/android/$ZIP_NAME"
ZIP_SHA1="03d7ed95a9d3b107e3f2e5b166d017ea12529e70"
ZIP_BYTES="102452069"

mkdir -p "$DEST" "$WORK"

say() { echo "  $*"; }

# 已经准备过就跳过（CI 里 prepare 与 build 可能各跑一次）
if [ "${FORCE_IMAGE_FETCH:-0}" != "1" ] \
   && [ -f "$DEST/android404_system" ] \
   && [ -f "$DEST/android404_kernel" ] \
   && [ -f "$DEST/android404_ramdisk" ] \
   && [ -f "$DEST/android404_userdata.gz" ]; then
  echo "== 镜像已就位，跳过 =="
  ls -lh "$DEST"/android404_* | awk '{print "  " $5 "  " $9}'
  exit 0
fi

# ---------------------------------------------------------------- 定位源目录
SRC=""
if [ -n "${ANDROID_SYSTEM_IMAGE_DIR:-}" ] && [ -f "$ANDROID_SYSTEM_IMAGE_DIR/system.img" ]; then
  SRC="$ANDROID_SYSTEM_IMAGE_DIR"
  echo "== 使用已有的 SDK 镜像目录 =="
  say "$SRC"
else
  echo "== 下载 SDK 系统镜像 =="
  say "url   : $ZIP_URL"
  say "sha1  : $ZIP_SHA1"
  ZIP_PATH="$WORK/$ZIP_NAME"

  if [ -f "$ZIP_PATH" ]; then
    ACTUAL_BYTES="$(wc -c < "$ZIP_PATH" | tr -d ' ')"
    if [ "$ACTUAL_BYTES" != "$ZIP_BYTES" ]; then
      say "本地缓存大小不符（$ACTUAL_BYTES != $ZIP_BYTES），重新下载"
      rm -f "$ZIP_PATH"
    fi
  fi

  if [ ! -f "$ZIP_PATH" ]; then
    curl -fL --retry-all-errors --retry 6 --retry-delay 5 \
         --connect-timeout 20 --max-time 1800 \
         -o "$ZIP_PATH" "$ZIP_URL" || {
      echo "ERROR: 镜像下载失败" >&2
      exit 1
    }
  fi

  ACTUAL_BYTES="$(wc -c < "$ZIP_PATH" | tr -d ' ')"
  if [ "$ACTUAL_BYTES" != "$ZIP_BYTES" ]; then
    echo "ERROR: 镜像大小不符（$ACTUAL_BYTES != $ZIP_BYTES）" >&2
    exit 1
  fi
  ACTUAL_SHA1="$(shasum -a 1 "$ZIP_PATH" | awk '{print $1}')"
  if [ "$ACTUAL_SHA1" != "$ZIP_SHA1" ]; then
    echo "ERROR: SHA1 不符（$ACTUAL_SHA1）" >&2
    exit 1
  fi
  say "校验通过（$ZIP_BYTES 字节）"

  rm -rf "$WORK/unzipped"
  mkdir -p "$WORK/unzipped"
  unzip -q -o "$ZIP_PATH" -d "$WORK/unzipped"
  SRC="$WORK/unzipped/armeabi-v7a"
  if [ ! -f "$SRC/system.img" ]; then
    # 有的包把内容直接放在根
    SRC="$WORK/unzipped"
  fi
fi

for f in kernel-qemu ramdisk.img system.img userdata.img; do
  if [ ! -f "$SRC/$f" ]; then
    echo "ERROR: 源目录缺少 $f（$SRC）" >&2
    exit 1
  fi
done

# ---------------------------------------------------------------- 复制启动件
echo "== 写入 AndroidImage/ =="
cp -f "$SRC/kernel-qemu"  "$DEST/android404_kernel"
cp -f "$SRC/ramdisk.img"  "$DEST/android404_ramdisk"
cp -f "$SRC/system.img"   "$DEST/android404_system"

echo "== 压缩 userdata（2 GiB → 十几 MB）=="
gzip -6 -c "$SRC/userdata.img" > "$DEST/android404_userdata.gz"

# ---------------------------------------------------------------- 汇总
echo "== 结果 =="
ls -lh "$DEST"/android404_* | awk '{print "  " $5 "  " $9}'
echo
echo "SHA256:"
( cd "$DEST" && shasum -a 256 android404_* | sed 's/^/  /' )

# 供 CI 写进 build-info
if [ -n "${GITHUB_ENV:-}" ]; then
  TOTAL="$(du -sk "$DEST" | awk '{print $1}')"
  echo "ANDROID_IMAGE_EMBEDDED=true" >> "$GITHUB_ENV"
  echo "ANDROID_IMAGE_SIZE_KB=$TOTAL" >> "$GITHUB_ENV"
fi

echo "OK: Android 4.0.4 镜像已准备完毕"
