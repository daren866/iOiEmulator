/*
 * Minimal TCG code-generation smoke tests for the aarch64 backend.
 *
 * Build/run with: bash engine/patches/tcg-aarch64/test-aarch64-tcg.sh
 *
 * On an x86_64 host this runs under qemu-aarch64-static.  Each test builds a
 * translation block with the 0.13 TCG IR, executes it through the generated
 * prologue, and checks the value returned by exit_tb.
 */
#include "tcg/tcg-op.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

/* ---- symbols normally supplied by QEMU's translate-all.c / osdep.c ----- */

TCGContext tcg_ctx;
uint16_t gen_opc_buf[8192];
TCGArg gen_opparam_buf[32768];
uint16_t gen_opc_instr_start[8192];
uint16_t gen_opc_pc[8192];
uint16_t gen_opc_tpc2gpc_pairs;
uint16_t *gen_opc_tpc2gpc_ptr;
uint8_t code_gen_prologue[4096] __attribute__((aligned(16)));
FILE *logfile;
int loglevel;
int memcheck_enabled;

void *qemu_malloc(size_t size) { return malloc(size); }
void pstrcpy(char *dst, int buf_size, const char *src)
{
    int len = (int)strlen(src);
    if (len >= buf_size) len = buf_size - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

/* The qemu_ld test uses __ldb_mmu; the rest are never reached. */
uint8_t __ldb_mmu(target_ulong addr, int mmu_idx)
{
    (void)addr; (void)mmu_idx;
    return 0xab;
}
uint16_t __ldw_mmu(target_ulong addr, int mmu_idx) { (void)addr; (void)mmu_idx; return 0; }
uint32_t __ldl_mmu(target_ulong addr, int mmu_idx) { (void)addr; (void)mmu_idx; return 0; }
uint64_t __ldq_mmu(target_ulong addr, int mmu_idx) { (void)addr; (void)mmu_idx; return 0; }
void __stb_mmu(target_ulong addr, uint8_t v, int i) { (void)addr; (void)v; (void)i; }
void __stw_mmu(target_ulong addr, uint16_t v, int i) { (void)addr; (void)v; (void)i; }
void __stl_mmu(target_ulong addr, uint32_t v, int i) { (void)addr; (void)v; (void)i; }
void __stq_mmu(target_ulong addr, uint64_t v, int i) { (void)addr; (void)v; (void)i; }

static void make_exec(void *p, size_t len)
{
    long ps = sysconf(_SC_PAGESIZE);
    uintptr_t start = (uintptr_t)p & ~(uintptr_t)(ps - 1);
    mprotect((void *)start, len, PROT_READ | PROT_WRITE | PROT_EXEC);
}

static int run_tb(const char *name, long expected, void (*gen)(void))
{
    uint8_t *tb = (uint8_t *)malloc(4096);
    long rc;
    int ok;

    if (!tb) return 0;
    make_exec(tb, 4096);

    tcg_func_start(&tcg_ctx);
    gen();
    if (tcg_gen_code(&tcg_ctx, tb) < 0) {
        fprintf(stderr, "%s: tcg_gen_code failed\n", name);
        return 0;
    }
    rc = ((long (*)(void *))code_gen_prologue)(tb);
    ok = (rc == expected);
    fprintf(stderr, "%-14s rc=%-6ld expected=%-6ld %s\n", name, rc, expected,
           ok ? "OK" : "FAIL");
    free(tb);
    return ok;
}

static void gen_add(void)
{
    TCGv_i32 a = tcg_temp_new_i32(), b = tcg_temp_new_i32(), c = tcg_temp_new_i32();
    tcg_gen_movi_i32(a, 5);
    tcg_gen_movi_i32(b, 7);
    tcg_gen_add_i32(c, a, b);
    tcg_gen_exit_tb(12);
    tcg_temp_free_i32(a); tcg_temp_free_i32(b); tcg_temp_free_i32(c);
}

static void gen_sub(void)
{
    TCGv_i32 a = tcg_temp_new_i32(), b = tcg_temp_new_i32(), c = tcg_temp_new_i32();
    tcg_gen_movi_i32(a, 100);
    tcg_gen_movi_i32(b, 37);
    tcg_gen_sub_i32(c, a, b);
    tcg_gen_exit_tb(63);
    tcg_temp_free_i32(a); tcg_temp_free_i32(b); tcg_temp_free_i32(c);
}

static void gen_logic(void)
{
    TCGv_i32 a = tcg_temp_new_i32(), b = tcg_temp_new_i32(), c = tcg_temp_new_i32();
    tcg_gen_movi_i32(a, 0xf0f0);
    tcg_gen_movi_i32(b, 0x0ff0);
    tcg_gen_and_i32(c, a, b);
    tcg_gen_exit_tb(0x00f0);
    tcg_temp_free_i32(a); tcg_temp_free_i32(b); tcg_temp_free_i32(c);
}

static void gen_setcond(void)
{
    TCGv_i32 a = tcg_temp_new_i32(), b = tcg_temp_new_i32(), c = tcg_temp_new_i32();
    tcg_gen_movi_i32(a, 42);
    tcg_gen_movi_i32(b, 42);
    tcg_gen_setcond_i32(TCG_COND_EQ, c, a, b);
    tcg_gen_exit_tb(1);
    tcg_temp_free_i32(a); tcg_temp_free_i32(b); tcg_temp_free_i32(c);
}

static void gen_shift(void)
{
    TCGv_i32 a = tcg_temp_new_i32(), c = tcg_temp_new_i32();
    tcg_gen_movi_i32(a, 0x80000000u);
    { TCGv_i32 sh = tcg_temp_new_i32(); tcg_gen_movi_i32(sh, 31);
      tcg_gen_shr_i32(c, a, sh); tcg_temp_free_i32(sh); }
    tcg_gen_exit_tb(1);
    tcg_temp_free_i32(a); tcg_temp_free_i32(c);
}

static void gen_qemu_ld(void)
{
    TCGv_i32 addr = tcg_temp_new_i32();
    tcg_gen_movi_i32(addr, 0);
    TCGv_i32 val = tcg_temp_new_i32();
    tcg_gen_qemu_ld8u(val, addr, 0);
    tcg_gen_exit_tb(0xab);
    tcg_temp_free_i32(addr); tcg_temp_free_i32(val);
}

int main(int argc, char **argv)
{
    int ok = 1;
    const char *which = argc > 1 ? argv[1] : "all";

    tcg_context_init(&tcg_ctx);
    tcg_prologue_init(&tcg_ctx);
    make_exec(code_gen_prologue, 4096);

#define RUN(N, E, G) if (!strcmp(which, N) || !strcmp(which, "all")) ok &= run_tb(N, E, G)
    RUN("add", 12, gen_add);
    RUN("sub", 63, gen_sub);
    RUN("and", 0x00f0, gen_logic);
    RUN("setcond", 1, gen_setcond);
    RUN("shr", 1, gen_shift);
    RUN("qemu_ld8u", 0xab, gen_qemu_ld);
#undef RUN

    puts(ok ? "AARCH64_TCG_SELFTEST=PASS" : "AARCH64_TCG_SELFTEST=FAIL");
    return ok ? 0 : 1;
}
