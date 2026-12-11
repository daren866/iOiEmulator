/*
 * AArch64 TCG backend for the AOSP Android-4.0.4 QEMU1 tree (QEMU 0.13 era).
 *
 * Written against the 0.13 TCG API (TCGv_i32/i64 are integer temp indices).
 * Instruction encodings follow the AArch64 backend introduced in QEMU 2.1
 * (here taken from AOSP emu-2.4-release, GPL-2.0).
 *
 * Copyright (c) 2013 Huawei Technologies Duesseldorf GmbH (encodings)
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef TCG_TARGET_AARCH64_H
#define TCG_TARGET_AARCH64_H

#define TCG_TARGET_AARCH64 1
#define TCG_TARGET_REG_BITS 64
/* #define TCG_TARGET_WORDS_BIGENDIAN */

#define TCG_TARGET_NB_REGS 32

enum {
    TCG_REG_X0 = 0, TCG_REG_X1, TCG_REG_X2, TCG_REG_X3,
    TCG_REG_X4, TCG_REG_X5, TCG_REG_X6, TCG_REG_X7,
    TCG_REG_X8, TCG_REG_X9, TCG_REG_X10, TCG_REG_X11,
    TCG_REG_X12, TCG_REG_X13, TCG_REG_X14, TCG_REG_X15,
    TCG_REG_X16, TCG_REG_X17, TCG_REG_X18, TCG_REG_X19,
    TCG_REG_X20, TCG_REG_X21, TCG_REG_X22, TCG_REG_X23,
    TCG_REG_X24, TCG_REG_X25, TCG_REG_X26, TCG_REG_X27,
    TCG_REG_X28, TCG_REG_X29, TCG_REG_X30,

    /* X31 is either SP or XZR depending on the instruction. */
    TCG_REG_SP = 31,
    TCG_REG_XZR = 31,
};

#define TCG_REG_FP  TCG_REG_X29
#define TCG_REG_LR  TCG_REG_X30

/* Scratch registers, excluded from allocation. X18 is reserved by Darwin. */
#define TCG_REG_TMP0 TCG_REG_X16
#define TCG_REG_TMP1 TCG_REG_X17
#define TCG_REG_TMP2 TCG_REG_X30

#define TCG_REG_CALL_STACK TCG_REG_SP
#define TCG_TARGET_STACK_ALIGN 16
#define TCG_TARGET_CALL_STACK_OFFSET 0

/* No optional TCG opcodes are advertised.  target-arm/translate.c only
 * needs the base instruction set; not advertising the optional ones keeps
 * tcg_out_op() small and removes the need for two-address constraints. */
/* #define TCG_TARGET_HAS_div_i32 */
/* #define TCG_TARGET_HAS_rot_i32 */
/* #define TCG_TARGET_HAS_ext8s_i32 */
/* ... etc ... */

/* env lives in x19; must match AREG0 in dyngen-exec.h. */
#define TCG_AREG0 TCG_REG_X19

#ifdef IOS_CROSS_BUILD
/* Apple clang lowers __builtin___clear_cache to the external symbol
   ___clear_cache, which iOS libSystem does not export. Use the OS
   cache-control API instead (declared in <libkern/OSCacheControl.h>). */
#include <libkern/OSCacheControl.h>
static inline void flush_icache_range(unsigned long start, unsigned long stop)
{
    sys_icache_invalidate((void *)start, (size_t)(stop - start));
}
#else
static inline void flush_icache_range(unsigned long start, unsigned long stop)
{
    __builtin___clear_cache((char *)start, (char *)stop);
}
#endif

#endif /* TCG_TARGET_AARCH64_H */
