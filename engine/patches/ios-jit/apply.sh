#!/usr/bin/env bash
# iOS 运行时 JIT 适配：把 QEMU 0.13 的代码生成内存迁到 MAP_JIT 区。
#
# 背景（docs/PORTING.md 2.3）：iOS 普通第三方 App 不能把匿名映射变成可执行。
# 带 com.apple.security.cs.allow-jit entitlement 的侧载（TrollStore / 越狱）
# 可以拿到 MAP_JIT 映射，但即使有 entitlement，QEMU 0.13 的这两处也仍然跑不起来：
#
#   1) code_gen_prologue 是 exec.c 里的 static uint8_t[1024]（数据段），
#      tcg_qemu_tb_exec() 把它当函数指针直接调用；
#   2) map_exec() 用 mprotect(PROT_READ|PROT_WRITE|PROT_EXEC)，iOS 一律拒绝，
#      而原代码忽略返回值，于是「分配成功」却在执行第一条 TB 时 EXC_BAD_ACCESS。
#
# 本补丁做三件事：
#   a) 用 mmap(MAP_JIT) 分配一块 R/W/X 内存，prologue 与 TB buffer 都放在里面；
#   b) A12+/arm64e 上用 pthread_jit_write_protect_np() 做线程级 W↔X 切换
#      （dlsym 动态解析，避免 SDK 版本/设备差异导致链接期 undefined symbol）；
#   c) 提供 qemu_ios_jit_status() / ios_jit_diagnose()，让 App 能明确报告
#      「JIT 是否可用」，而不是黑屏崩溃。
#
# 幂等：所有改动先检查锚点/new 是否已存在。
set -euo pipefail

PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU_DIR="${1:-$(cd "$PATCH_DIR/../../.." && pwd)/engine/vendor/qemu-android-4.0.4_r2.1}"

if [ ! -f "$QEMU_DIR/exec.c" ]; then
  echo "ERROR: 不是 QEMU1 源码树: $QEMU_DIR" >&2
  exit 2
fi

python3 - "$QEMU_DIR" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])

def patch(rel, old, new):
    p = root / rel
    s = p.read_text()
    if new in s:
        print("skip (already applied)", rel)
        return
    if old not in s:
        raise SystemExit(f"patch anchor missing in {rel}: {old[:80]!r}")
    p.write_text(s.replace(old, new, 1))
    print("patched", rel)

# --- 1. exec.c 需要 dlsym ----------------------------------------------------
patch("exec.c",
      '#include <sys/types.h>\n#include <sys/mman.h>\n#endif',
      '#include <sys/types.h>\n#include <sys/mman.h>\n#include <dlfcn.h>\n#endif')

# --- 2. prologue 从静态数组改成 JIT 区指针 ------------------------------------
patch("exec.c",
      'uint8_t code_gen_prologue[1024] code_gen_section;\n'
      'static uint8_t *code_gen_buffer;',
      '''#if defined(IOS_CROSS_BUILD)
/* iOS: the prologue must live in MAP_JIT memory, not in the data segment.
   code_gen_alloc() assigns this from the JIT region before tcg_prologue_init(). */
uint8_t *code_gen_prologue;
#define IOS_CODE_GEN_PROLOGUE_SIZE 1024
#else
uint8_t code_gen_prologue[1024] code_gen_section;
#endif
static uint8_t *code_gen_buffer;''')

# --- 3. iOS JIT helper（放在全局变量之后、map_exec 之前）----------------------
patch("exec.c",
      'static int tb_phys_invalidate_count;\n',
      '''static int tb_phys_invalidate_count;

#if defined(IOS_CROSS_BUILD)
/* ---------------------------------------------------------------------------
 * iOS MAP_JIT / W^X support for TCG
 *
 * With com.apple.security.cs.allow-jit a MAP_JIT mapping may be toggled
 * between writable and executable per thread.  On A12+ (arm64e) this is the
 * ONLY way to write generated code; mprotect() cannot add PROT_EXEC.
 * On older devices MAP_JIT is still RWX and no toggling is needed.
 *
 * pthread_jit_write_protect_np() is looked up with dlsym() instead of being
 * declared: its availability annotation differs between SDK versions, and a
 * hard reference would become an undefined symbol when linking the IPA with
 * NOUNDEFS.  A missing symbol simply means "no hardware W^X toggle".
 * --------------------------------------------------------------------------- */
#include <pthread.h>

#ifndef MAP_JIT
#define MAP_JIT 0
#endif

typedef void (*ios_jit_wp_fn)(int);
typedef int  (*ios_jit_wp_supported_fn)(void);

static ios_jit_wp_fn ios_jit_wp;
static ios_jit_wp_supported_fn ios_jit_wp_supported;
static int ios_jit_wp_ready;      /* 0 until ios_jit_probe() ran */
static int ios_jit_wp_active;    /* hardware W^X toggle is required+present */
static int ios_jit_can_exec;     /* result of the entitlement probe */
static void *ios_jit_region;
static unsigned long ios_jit_region_size;

/* enable=1: write protection ON  -> region is executable, not writable
   enable=0: write protection OFF -> region is writable, not executable */
void ios_jit_write_protect(int enable)
{
    if (ios_jit_wp_active && ios_jit_wp)
        ios_jit_wp(enable);
}

static void *ios_jit_alloc(unsigned long size)
{
    void *p = mmap(NULL, size, PROT_READ | PROT_WRITE | PROT_EXEC,
                   MAP_PRIVATE | MAP_ANONYMOUS | MAP_JIT, -1, 0);
    if (p == MAP_FAILED)
        return NULL;
    ios_jit_region = p;
    ios_jit_region_size = size;
    return p;
}

/* Runtime capability probe.  On iOS the kernel gates MAP_JIT behind
   com.apple.security.cs.allow-jit, so a successful MAP_JIT mmap is the
   entitlement test.  Pre-A12 devices get an RWX mapping (verify with
   mprotect), while A12+/arm64e use a per-thread W^X toggle where
   mprotect(...PROT_EXEC) is *always* rejected -- so it must not be used
   as the verdict there. */
static int ios_jit_probe(void)
{
    long pg = getpagesize();
    void *p;
    int can_exec;

    ios_jit_wp = (ios_jit_wp_fn)dlsym(RTLD_DEFAULT,
                                      "pthread_jit_write_protect_np");
    ios_jit_wp_supported = (ios_jit_wp_supported_fn)dlsym(
                               RTLD_DEFAULT,
                               "pthread_jit_write_protect_supported_np");
    ios_jit_wp_ready = 1;
    ios_jit_wp_active = (ios_jit_wp && ios_jit_wp_supported &&
                         ios_jit_wp_supported());

    p = mmap(NULL, pg, PROT_READ | PROT_WRITE | PROT_EXEC,
             MAP_PRIVATE | MAP_ANONYMOUS | MAP_JIT, -1, 0);
    if (p == MAP_FAILED) {
        fprintf(stderr,
                "qemu: MAP_JIT mmap failed (errno=%d). JIT entitlement "
                "(dynamic-codesigning) is required; install via TrollStore "
                "and/or use Open with JIT.\\n", errno);
        ios_jit_can_exec = 0;
        return 0;
    }
    if (ios_jit_wp_active) {
        /* A12+ / arm64e: pthread_jit_write_protect_np() is the only W<->X
           switch.  mprotect(PROT_EXEC) on a MAP_JIT region is rejected even
           with the entitlement, so treat the successful mmap as the verdict.
           Exercise the toggle once so a broken dlsym/symbol cannot slip by. */
        ios_jit_wp(0);                        /* writable */
        *(volatile uint8_t *)p = 0xC0;       /* arm64 RET, first byte */
        ios_jit_wp(1);                        /* executable */
        can_exec = 1;
    } else {
        /* Pre-A12: MAP_JIT is RWX; verify the kernel did not strip PROT_EXEC. */
        can_exec = (mprotect(p, pg, PROT_READ | PROT_EXEC) == 0);
    }
    munmap(p, pg);
    if (!can_exec) {
        fprintf(stderr,
                "qemu: MAP_JIT region is not executable (mprotect EPERM). "
                "Install via TrollStore / a JIT-entitled signature.\\n");
    }
    ios_jit_can_exec = can_exec;
    return can_exec;
}

/* Exported to Swift via @_silgen_name so the UI can explain a failure.
   0 = no JIT entitlement, 1 = RWX MAP_JIT, 2 = MAP_JIT + W^X toggle. */
int qemu_ios_jit_status(void)
{
    if (!ios_jit_wp_ready)
        ios_jit_probe();
    return ios_jit_can_exec ? (ios_jit_wp_active ? 2 : 1) : 0;
}

void ios_jit_diagnose(void)
{
    if (!ios_jit_wp_ready)
        ios_jit_probe();
    fprintf(stderr,
            "qemu: iOS JIT diag: MAP_JIT=0x%x can_exec=%d "
            "W^X-toggle=%s region=%p size=%lu status=%d\\n",
            MAP_JIT, ios_jit_can_exec,
            ios_jit_wp_active ? "yes" : "no",
            ios_jit_region, ios_jit_region_size,
            qemu_ios_jit_status());
}
#endif /* IOS_CROSS_BUILD */
''')

# --- 4. map_exec() 在 iOS 上不能 mprotect(PROT_EXEC) -------------------------
patch("exec.c",
      'static void map_exec(void *addr, long size)\n{\n'
      '    unsigned long start, end, page_size;',
      '''static void map_exec(void *addr, long size)
{
#if defined(IOS_CROSS_BUILD)
    /* MAP_JIT regions are already executable; W^X is toggled per thread by
       ios_jit_write_protect().  mprotect(...PROT_EXEC) is rejected on iOS. */
    (void)addr; (void)size;
#else
    unsigned long start, end, page_size;''')

patch("exec.c",
      '    mprotect((void *)start, end - start,\n'
      '             PROT_READ | PROT_WRITE | PROT_EXEC);\n'
      '}\n#endif\n\nstatic void page_init(void)',
      '    mprotect((void *)start, end - start,\n'
      '             PROT_READ | PROT_WRITE | PROT_EXEC);\n'
      '#endif\n}\n#endif\n\nstatic void page_init(void)')

# --- 5. code_gen_alloc()：iOS 用 MAP_JIT，并在区内切出 prologue ---------------
patch("exec.c",
      '#else\n'
      '    code_gen_buffer = qemu_malloc(code_gen_buffer_size);\n'
      '    map_exec(code_gen_buffer, code_gen_buffer_size);\n'
      '#endif\n#endif /* !USE_STATIC_CODE_GEN_BUFFER */\n'
      '    map_exec(code_gen_prologue, sizeof(code_gen_prologue));',
      '''#elif defined(IOS_CROSS_BUILD)
    {
        unsigned long total;
        uint8_t *jit;
        /* iOS jetsam is tight and MAP_JIT regions are a scarce resource;
           64 MB of translated blocks is plenty for an ICS guest. */
        if (code_gen_buffer_size > (64 * 1024 * 1024))
            code_gen_buffer_size = 64 * 1024 * 1024;
        total = code_gen_buffer_size + IOS_CODE_GEN_PROLOGUE_SIZE;
        if (!ios_jit_probe()) {
            fprintf(stderr,
                    "qemu: no usable JIT memory on this iOS installation. "
                    "TCG cannot execute translated blocks; install via "
                    "TrollStore with com.apple.security.cs.allow-jit.\\n");
            exit(1);
        }
        jit = (uint8_t *)ios_jit_alloc(total);
        if (!jit) {
            fprintf(stderr,
                    "qemu: cannot allocate %lu bytes of MAP_JIT memory. "
                    "TCG cannot run without a JIT entitlement; aborting "
                    "instead of crashing on the first translated block.\\n",
                    total);
            exit(1);
        }
        /* prologue at the start of the JIT region, TB buffer after it.
           mmap is page aligned, which satisfies the old aligned(32) requirement. */
        code_gen_prologue = jit;
        code_gen_buffer = jit + IOS_CODE_GEN_PROLOGUE_SIZE;
        ios_jit_write_protect(1);   /* start in executable state */
    }
#else
    code_gen_buffer = qemu_malloc(code_gen_buffer_size);
    map_exec(code_gen_buffer, code_gen_buffer_size);
#endif
#endif /* !USE_STATIC_CODE_GEN_BUFFER */
#if !defined(IOS_CROSS_BUILD)
    map_exec(code_gen_prologue, sizeof(code_gen_prologue));
#endif''')

# --- 6. prologue 生成期间打开写权限 -------------------------------------------
patch("exec.c",
      '    tcg_prologue_init(&tcg_ctx);\n#endif\n}\n',
      '''#if defined(IOS_CROSS_BUILD)
    ios_jit_write_protect(0);       /* writable while emitting the prologue */
#endif
    tcg_prologue_init(&tcg_ctx);
#if defined(IOS_CROSS_BUILD)
    ios_jit_write_protect(1);       /* executable before any TB runs */
#endif
#endif
}
''')

# --- 7. TB 生成期间打开写权限，结束前恢复 --------------------------------------
patch("exec.c",
      '    cpu_gen_code(env, tb, &code_gen_size);\n'
      '    code_gen_ptr = (void *)',
      '''#if defined(IOS_CROSS_BUILD)
    ios_jit_write_protect(0);       /* writable while emitting host code */
#endif
    cpu_gen_code(env, tb, &code_gen_size);
#if defined(IOS_CROSS_BUILD)
    ios_jit_write_protect(1);       /* executable before tcg_qemu_tb_exec() */
#endif
    code_gen_ptr = (void *)''')

# --- 8. tcg.h：prologue 声明改成指针，导出状态/切换接口 ------------------------
patch("tcg/tcg.h",
      'extern uint8_t code_gen_prologue[];',
      '''#if defined(IOS_CROSS_BUILD)
extern uint8_t *code_gen_prologue;
void ios_jit_write_protect(int enable);
int  qemu_ios_jit_status(void);
void ios_jit_diagnose(void);
#else
extern uint8_t code_gen_prologue[];
#endif''')

# --- 9. vl-android.c：入口打印 JIT 诊断，便于真机日志定位 ---------------------
patch("vl-android.c",
      '#if defined(CONFIG_IOS_BRIDGE)\n'
      '/* iOS: App 已有自己的 main（UIKit），QEMU 入口改名供 Swift 调用。 */\n'
      'extern char **environ;\n'
      'int qemu_ios_main(int argc, char **argv)\n'
      '{\n'
      '    char **envp = environ;',
      '''#if defined(CONFIG_IOS_BRIDGE)
/* iOS: App 已有自己的 main（UIKit），QEMU 入口改名供 Swift 调用。 */
extern char **environ;
extern void ios_jit_diagnose(void);
extern int  qemu_ios_jit_status(void);
int qemu_ios_main(int argc, char **argv)
{
    char **envp = environ;
    ios_jit_diagnose();
    /* Never let a JIT-less process reach code_gen_alloc(): it would either
       exit(1) (killing the whole App) or fault on the first translated block.
       Return a distinct code so Swift can show an actionable message. */
    if (qemu_ios_jit_status() == 0) {
        fprintf(stderr, "qemu: JIT unavailable; refusing to start TCG.\\n");
        return 77;
    }''')
PY

echo "IOS_JIT_APPLIED=$QEMU_DIR"
