# 路线 A：把 QEMU 2.x 的 tcg/aarch64 移植进 QEMU1 (0.13)

## 已完成

在 `android-4.0.4_r2.1` 的 QEMU1 源码树里新增了 `tcg/aarch64/` 后端：

| 文件 | 说明 |
| --- | --- |
| `tcg-target.h` | 0.13 风格后端定义：32 个 X 寄存器、x19 = env、x29/x30/SP 保留 |
| `tcg-target.c` | AArch64 指令发射、`tcg_out_op()`、寄存器约束、prologue、softmmu helper 调用 |

指令编码取自 AOSP `emu-2.4-release` 的 `tcg/aarch64/tcg-target.inc.c`（GPL-2.0），
但**所有与 TCG 核心交互的代码都重写成 0.13 API**：

- 0.13 的 `TCGv_i32/i64` 是整数索引，2.4 是指针类型 —— 不能直接拷贝后端文件
- 所有输入约束声明成 `"r"`，让 TCG 核心负责把常量物化到寄存器
- 不启用任何可选 opcode（`div/rot/ext*/andc/...`），`tcg_out_op()` 只覆盖基础集
- softmmu 走 `__ldX_mmu` / `__stX_mmu` helper 调用，不做 TLB 快路径
- `goto_tb` 走 `tb_next` 间接表，不做直接跳转打桩
- iOS 上 X18 是平台保留寄存器，已从可分配集合中排除

`apply.sh` 幂等地把后端拷进 vendor 树，并给 `dyngen-exec.h` 加 `__aarch64__ → AREG0 "x19"`、
给 `Makefile.target` 加 `HOST_ARCH=aarch64 → TCG_TARGET=aarch64`。它还做了三件让完整
交叉编译能跑起来的事：`android-configure.sh` 增加 `--cross-aarch64`（探针走 qemu-user、
生成 `HOST_AARCH64`/64 位配置头）、把代码生成脚本用 `2to3` 转成 Python3、
给 `Makefile.android` 的 `-m32` 加 aarch64 例外。

## 已验证

```bash
bash engine/patches/tcg-aarch64/apply.sh
bash engine/patches/tcg-aarch64/test-aarch64-tcg.sh
```

输出（六个独立的 aarch64 进程，均在 `qemu-aarch64-static` 下）：

```
add            rc=12     expected=12     OK
sub            rc=63     expected=63     OK
and            rc=240    expected=240    OK
setcond        rc=1      expected=1      OK
shr            rc=1      expected=1      OK
qemu_ld8u      rc=171    expected=171    OK
AARCH64_TCG_SELFTEST=PASS
```

这证明：**0.13 的 TCG 核心 + 新 aarch64 后端能够生成并实际执行有效的 AArch64 机器码**，
包括算术、逻辑、setcond、移位和一次 softmmu helper 调用与返回。

另：`aarch64-linux-gnu-gcc` 编译整个 `tcg/tcg.c`（含后端）零警告通过。

**完整 QEMU1 交叉编译也已跑通**：

```bash
bash scripts/build-qemu-aarch64.sh --verify
```

从干净状态一条命令完成 apply → `--cross-aarch64` configure → make，产出
`objs/libs/emulator-target-arm.a`（8.7 MB / 64 个 aarch64 对象）与可运行的
`objs/qemu-android-arm`（ELF aarch64）。`aarch64_op_defs` / `tcg_cond_to_aarch64` /
`tcg_target_reg_alloc_order` 等后端符号齐备。过程中修了三个真实问题：

- env 寄存器 X19 误入 `reserved_regs`，导致 guest 翻译期 `tcg_global_reg_new`
  触发 fatal error（x86_64 后端同样把 env 寄存器从 reserved 里排除）；
- Ubuntu 交叉 GCC 默认 PIE + stack-protector，与 QEMU1 的 `R_AARCH64_ADR_PREL_PG_HI21`
  重定位冲突，configure 阶段加 `-fno-stack-protector -fno-pie -no-pie`；
- configure 把 `LD` 设成裸 `ld`，探针链不到 libc，改为 `LD=$CC`。

测试脚本会在 `/tmp/a64inc` 生成临时 `config-host.h`；那是用于单元验证的最小配置。
完整交叉编译用的是 `--cross-aarch64` 生成的 `objs/config-host.h`，两者不同。

## 尚未完成（不要误读为引擎已跑通）

1. **iOS arm64 链接**。上面产出的是 Linux aarch64 ELF，不能直接进 App。要得到
   `engine/prebuilt/libqemu-arm.a` 还需 Xcode 的 `arm64-apple-ios` 工具链 + iOS SDK、
   glib/pixman 的 iOS 静态库，以及 `vl-android.c` 主循环（`signalfd`/`pthread_kill`）、
   `O_DIRECT`、slirp/skins 的 POSIX 假设改造与宿主层接线（见 `engine/host/README.md`）。
   这是 `scripts/build-engine.sh --check` 里 `BLOCKERS=1` 的唯一来源。
2. **goldfish 真机引导**。自建 aarch64 QEMU 在 qemu-user 下能跑到 Android launcher 的
   AVD setup（`android_avdInfo == NULL`）才停——`qemu-android-arm` 是给 `emulator`
   前端经 socket 拉起的核心进程，本就不该单独运行；这是 launcher 限制，不是 TCG 问题。
   尚未拿到进入 Linux init / Android 桌面的证据。
3. **iOS 的 JIT 权限**。TCG 代码生成需要 `PROT_EXEC`；普通侧载仍受限。
4. **性能**。softmmu 每次访存都调 helper，比 TLB 快路径慢很多；这是有意先求正确。

## 复现

```bash
# 1. 拉取锁定源码（若尚未拉取）
bash scripts/fetch-engine.sh

# 2. 应用后端
bash engine/patches/tcg-aarch64/apply.sh

# 3. 后端自测（需 gcc-aarch64-linux-gnu + qemu-user-static）
bash engine/patches/tcg-aarch64/test-aarch64-tcg.sh

# 4. 完整 QEMU1 aarch64 交叉编译（需 gcc/g++-aarch64-linux-gnu + python3）
bash scripts/build-qemu-aarch64.sh --verify
```
