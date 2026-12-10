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
给 `Makefile.target` 加 `HOST_ARCH=aarch64 → TCG_TARGET=aarch64`。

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

测试脚本会在 `/tmp/a64inc` 生成临时 `config-host.h`；这是用于单元验证的最小配置，
**不是** QEMU 完整构建的配置。

## 尚未完成（不要误读为引擎已跑通）

1. **完整 QEMU1 交叉编译**。后端只是 TCG 的一部分；`vl-android.c` 的主循环
   （`signalfd`、`pthread_kill`）、`slirp-android`、`O_DIRECT`、SDL/ skins 仍按 POSIX
   假设编写，iOS 构建还需要 `android-configure.sh` 生成 aarch64 配置头与宿主层接线
   （见 `engine/host/README.md`）。
2. **ICE/goldfish 真机引导**。自测只覆盖 TCG 代码生成，没有跑 Android 内核。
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
```
