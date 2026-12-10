#!/usr/bin/env bash
# 在 macOS + Xcode 上编译期探测 iphoneos SDK，收集 QEMU1 交叉编译会撞到的
# POSIX/Linux 假设的第一手事实（而不是靠猜）。这个脚本只能在 macOS 上跑，
# 所以放到 GitHub Actions 的 macos-15 runner 上验证。
#
# 探测项分两类：
#   - 头文件存在性：sys/epoll.h、sys/eventfd.h、sys/signalfd.h、sys/prctl.h ...
#   - 符号可用性：O_DIRECT、MAP_ANONYMOUS、pthread_kill、IOPRIO_* ...
# 结果写成 JSON（$OUT）并同时打印一张表；全部「缺失」是预期结果，用来给出
# PORTING.md 里 iOS 那一跳到底要补哪些适配的准确清单。
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$ROOT/.engine-work}"
OUT="${OUT:-$WORK/ios-sdk-probe.json}"
mkdir -p "$(dirname "$OUT")"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: 本脚本只能在 macOS 上运行（当前 $(uname -s)）" >&2
  echo "  在 Linux 上请用 bash scripts/build-engine.sh --check / --self-test" >&2
  exit 2
fi
if ! command -v xcrun >/dev/null 2>&1; then
  echo "ERROR: 找不到 xcrun，需要 macOS + Xcode" >&2
  exit 2
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SDKVER="$(xcrun --sdk iphoneos --show-sdk-version)"
CLANG="$(xcrun --sdk iphoneos --find clang)"
echo "== iOS SDK 探测环境 =="
echo "  macOS    : $(sw_vers -productVersion) / $(uname -m)"
echo "  clang    : $CLANG"
echo "  iphoneos : $SDKVER"
echo "  SDK path : $SDK"
echo

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 探测一个头文件是否能被 iphoneos clang 找到并预处理通过。
probe_header() {
  local h="$1"
  printf '#include <%s>\nint main(void){return 0;}\n' "$h" > "$TMP/h.c"
  if "$CLANG" -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
       -fsyntax-only "$TMP/h.c" >/dev/null 2>&1; then
    echo present
  else
    echo absent
  fi
}

# 探测一个「头文件 + C 表达式」是否编译通过（用来验证宏/类型/函数符号）。
probe_expr() {
  local inc="$1" expr="$2"
  {
    echo "$inc"
    echo 'int main(void){'
    echo "  (void)($expr);"
    echo '  return 0;'
    echo '}'
  } > "$TMP/e.c"
  if "$CLANG" -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
       -fsyntax-only "$TMP/e.c" >/dev/null 2>&1; then
    echo yes
  else
    echo no
  fi
}

# ---- 汇总到 TSV：kind \t item \t result \t note -------------------------------
ROWS="$TMP/rows.tsv"
: > "$ROWS"
add() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$ROWS"; }

echo "== 头文件 =="
for h in \
  sys/epoll.h sys/eventfd.h sys/signalfd.h sys/prctl.h sys/timerfd.h \
  linux/fs.h linux/seccomp.h poll.h pthread.h sched.h sys/mman.h \
  sys/resource.h sys/socket.h sys/un.h termios.h utime.h fcntl.h; do
  r="$(probe_header "$h")"
  add header "$h" "$r" ""
  printf '  %-20s %s\n' "$h" "$r"
done

echo
echo "== 宏 / 符号 =="
# inc|expr|note，用 | 分隔（expr 内不含 |）
while IFS='|' read -r name inc expr note; do
  [ -n "$name" ] || continue
  r="$(probe_expr "$inc" "$expr")"
  add symbol "$name" "$r" "$note"
  printf '  %-20s %s\n' "$name" "$r"
done <<'EOF'
O_DIRECT|#include <fcntl.h>|O_DIRECT|raw.c 非金属 AIO 直接 IO
MAP_ANONYMOUS|#include <sys/mman.h>|MAP_ANONYMOUS|malloc/TCG 申请可执行内存
MAP_JIT|#include <sys/mman.h>|MAP_JIT|Apple JIT 写后标记可执行（替代 mprotect）
pthread_kill|#include <pthread.h>|pthread_kill|qemu_thread_signal 唯一调用点（kvm 分支）
pthread_sigmask|#include <pthread.h>|pthread_sigmask|信号屏蔽
pthread_setname_np|#include <pthread.h>|pthread_setname_np|线程命名（iOS 签名与 Linux 不同）
sysconf_NPROCESSORS|#include <unistd.h>|sysconf(_SC_NPROCESSORS_ONLN)|CPU 数探测
epoll_create1|#include <sys/epoll.h>|epoll_create1|main loop（QEMU1 用 epoll 不是 selector）
eventfd|#include <sys/eventfd.h>|eventfd(0,0)|event loop 唤醒
signalfd|#include <sys/signalfd.h>|signalfd(-1,0,0)|信号 fd
prctl|#include <sys/prctl.h>|prctl(0)|PR_SET_* 
gettid|#include <unistd.h>|gettid()|Linux 线程 id
EOF

# ---- 写 JSON -----------------------------------------------------------------
python3 - "$ROWS" "$OUT" "$SDKVER" <<'PY'
import json, sys
rows_path, out, sdkver = sys.argv[1], sys.argv[2], sys.argv[3]
items = []
with open(rows_path) as f:
    for line in f:
        parts = line.rstrip('\n').split('\t')
        if len(parts) < 4: continue
        kind, item, result, note = parts[:4]
        items.append({"kind": kind, "item": item, "result": result, "note": note})
doc = {
    "sdk": "iphoneos",
    "sdk_version": sdkver,
    "arch": "arm64",
    "items": items,
    "missing": [i["item"] for i in items if i["result"] in ("absent", "no")],
}
with open(out, "w") as f:
    json.dump(doc, f, indent=2, ensure_ascii=False)
    f.write("\n")
print(f"PROBE_REPORT={out}")
print(f"MISSING_COUNT={len(doc['missing'])}")
print("MISSING_ITEMS=" + ", ".join(doc["missing"]))
PY

# ---- 写 GitHub Step Summary（若可用）------------------------------------------
SUMMARY="${GITHUB_STEP_SUMMARY:-}"
if [ -n "$SUMMARY" ]; then
  {
    echo "## iOS SDK 兼容性探测（iphoneos $SDKVER / arm64）"
    echo
    echo "QEMU1 交叉编译会撞到的 POSIX/Linux 假设，逐项编译期实测："
    echo
    echo "| 项 | 类别 | 结果 | 说明 |"
    echo "| --- | --- | --- | --- |"
    python3 - "$OUT" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
mark = {"present":"✅ 存在","yes":"✅ 可用","absent":"❌ 缺失","no":"❌ 不可用"}
for i in d["items"]:
    print(f"| {i['item']} | {i['kind']} | {mark.get(i['result'], i['result'])} | {i['note']} |")
print()
print(f"缺失项共 {len(d['missing'])} 个（详见 JSON 报告）；这些就是 iOS 那一跳需要补的适配面。")
PY
  } >> "$SUMMARY"
fi

echo "IOS_SDK_PROBE=PASS"
