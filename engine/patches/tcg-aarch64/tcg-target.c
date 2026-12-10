/*
 * AArch64 TCG backend for the AOSP Android-4.0.4 QEMU1 tree (QEMU 0.13 era).
 *
 * The instruction encodings come from the AArch64 backend first added in
 * QEMU 2.1 (taken here from AOSP emu-2.4-release, GPL-2.0).  Everything that
 * touches the TCG core has been rewritten for the 0.13 API, where TCGv_i32
 * and TCGv_i64 are integer temporary indices instead of pointers.
 *
 * Deliberate simplifications (correctness first, speed later):
 *   - all optional TCG opcodes are disabled in tcg-target.h;
 *   - all input constraints are "r", so the core materialises constants;
 *   - guest memory access always calls __ldX_mmu/__stX_mmu (no TLB fast path);
 *   - goto_tb uses the tb_next indirect table (no direct-jump patching).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "../../softmmu_defs.h"

#define A64_GLUE2(a, b) a ## b
#define A64_GLUE(a, b)  A64_GLUE2(a, b)

static void tcg_out_movi(TCGContext *s, TCGType type, int rd,
                         tcg_target_long value);
static void tcg_out_mov(TCGContext *s, TCGType type, int rd, int rm);

enum {
    MO_8 = 0, MO_16 = 1, MO_32 = 2, MO_64 = 3,
};

typedef enum {
    LDST_ST = 0,
    LDST_LD = 1,
    LDST_LD_S_X = 2,
    LDST_LD_S_W = 3,
} AArch64LdstType;

enum aarch64_cond_code {
    COND_EQ = 0x0, COND_NE = 0x1,
    COND_CS = 0x2, COND_HS = COND_CS,
    COND_CC = 0x3, COND_LO = COND_CC,
    COND_MI = 0x4, COND_PL = 0x5,
    COND_VS = 0x6, COND_VC = 0x7,
    COND_HI = 0x8, COND_LS = 0x9,
    COND_GE = 0xa, COND_LT = 0xb,
    COND_GT = 0xc, COND_LE = 0xd,
    COND_AL = 0xe,
};

static const enum aarch64_cond_code tcg_cond_to_aarch64[] = {
    [TCG_COND_EQ]  = COND_EQ,
    [TCG_COND_NE]  = COND_NE,
    [TCG_COND_LT]  = COND_LT,
    [TCG_COND_GE]  = COND_GE,
    [TCG_COND_LE]  = COND_LE,
    [TCG_COND_GT]  = COND_GT,
    [TCG_COND_LTU] = COND_LO,
    [TCG_COND_GEU] = COND_HS,
    [TCG_COND_LEU] = COND_LS,
    [TCG_COND_GTU] = COND_HI,
};

typedef enum {
    I3202_B_C   = 0x54000000,
    I3206_B     = 0x14000000,
    I3206_BL    = 0x94000000,
    I3207_BR    = 0xd61f0000,
    I3207_BLR   = 0xd63f0000,
    I3207_RET   = 0xd65f0000,

    I3312_STRB  = 0x38000000 | LDST_ST << 22 | MO_8  << 30,
    I3312_STRH  = 0x38000000 | LDST_ST << 22 | MO_16 << 30,
    I3312_STRW  = 0x38000000 | LDST_ST << 22 | MO_32 << 30,
    I3312_STRX  = 0x38000000 | LDST_ST << 22 | MO_64 << 30,
    I3312_LDRB  = 0x38000000 | LDST_LD << 22 | MO_8  << 30,
    I3312_LDRH  = 0x38000000 | LDST_LD << 22 | MO_16 << 30,
    I3312_LDRW  = 0x38000000 | LDST_LD << 22 | MO_32 << 30,
    I3312_LDRX  = 0x38000000 | LDST_LD << 22 | MO_64 << 30,
    I3312_LDRSBX= 0x38000000 | LDST_LD_S_X << 22 | MO_8 << 30,
    I3312_LDRSHX= 0x38000000 | LDST_LD_S_X << 22 | MO_16 << 30,
    I3312_LDRSWX= 0x38000000 | LDST_LD_S_X << 22 | MO_32 << 30,
    I3312_LDRSBW= 0x38000000 | LDST_LD_S_W << 22 | MO_8 << 30,
    I3312_LDRSHW= 0x38000000 | LDST_LD_S_W << 22 | MO_16 << 30,

    I3314_LDP   = 0x28400000,
    I3314_STP   = 0x28000000,

    I3401_ADDI  = 0x11000000,
    I3401_SUBI  = 0x51000000,

    I3402_SBFM  = 0x13000000,
    I3402_UBFM  = 0x53000000,

    I3405_MOVN  = 0x12800000,
    I3405_MOVZ  = 0x52800000,
    I3405_MOVK  = 0x72800000,

    I3502_ADD   = 0x0b000000,
    I3502_SUB   = 0x4b000000,
    I3502S_ADD  = 0x0b000000,
    I3503_ADC   = 0x1a000000,
    I3503_SBC   = 0x5a000000,
    I3506_CSEL  = 0x1a800000,
    I3506_CSINC = 0x1a800400,
    I3508_UDIV  = 0x1ac00800,
    I3508_SDIV  = 0x1ac00c00,
    I3509_MADD  = 0x1b000000,
    I3510_AND   = 0x0a000000,
    I3510_ORR   = 0x2a000000,
    I3510_EOR   = 0x4a000000,
} AArch64Insn;

/* ---- low level emitters ------------------------------------------------ */

static void tcg_out_insn_3202(TCGContext *s, AArch64Insn insn,
                              TCGCond c, int imm19)
{
    tcg_out32(s, insn | tcg_cond_to_aarch64[c] | (imm19 & 0x7ffff) << 5);
}

static void tcg_out_insn_3206(TCGContext *s, AArch64Insn insn, int imm26)
{
    tcg_out32(s, insn | (imm26 & 0x03ffffff));
}

static void tcg_out_insn_3207(TCGContext *s, AArch64Insn insn, int rn)
{
    tcg_out32(s, insn | rn << 5);
}

static void tcg_out_insn_3312(TCGContext *s, AArch64Insn insn,
                              int rd, int rn, intptr_t offset)
{
    tcg_out32(s, insn | (offset & 0x1ff) << 12 | rn << 5 | rd);
}

static void tcg_out_insn_3314(TCGContext *s, AArch64Insn insn,
                              int r1, int r2, int rn,
                              int ofs, int pre, int w)
{
    tcg_out32(s, (insn | 1u << 31 | pre << 24 | w << 23 |
                  (ofs & (0x7f << 3)) << (15 - 3) | r2 << 10 | rn << 5 | r1));
}

static void tcg_out_insn_3401(TCGContext *s, AArch64Insn insn, TCGType ext,
                              int rd, int rn, uint64_t aimm)
{
    if (aimm > 0xfff) {
        aimm >>= 12;
        aimm |= 1 << 12;
    }
    tcg_out32(s, insn | ext << 31 | aimm << 10 | rn << 5 | rd);
}

static void tcg_out_insn_3402(TCGContext *s, AArch64Insn insn, TCGType ext,
                              int rd, int rn, int n, int immr, int imms)
{
    tcg_out32(s, insn | ext << 31 | n << 22 | immr << 16 | imms << 10 |
              rn << 5 | rd);
}

static void tcg_out_insn_3405(TCGContext *s, AArch64Insn insn, TCGType ext,
                              int rd, uint16_t half, unsigned shift)
{
    tcg_out32(s, insn | ext << 31 | shift << 17 | half << 5 | rd);
}

static inline void tcg_out_insn_3502(TCGContext *s, AArch64Insn insn,
                                     TCGType ext, int rd, int rn, int rm)
{
    tcg_out32(s, insn | ext << 31 | rm << 16 | rn << 5 | rd);
}

static inline void tcg_out_insn_3502S(TCGContext *s, AArch64Insn insn,
                                      TCGType ext, int rd, int rn,
                                      int rm, int imm6)
{
    tcg_out32(s, insn | ext << 31 | rm << 16 | imm6 << 10 | rn << 5 | rd);
}

static void tcg_out_insn_3506(TCGContext *s, AArch64Insn insn, TCGType ext,
                              int rd, int rn, int rm, TCGCond c)
{
    tcg_out32(s, insn | ext << 31 | rm << 16 | rn << 5 | rd |
              tcg_cond_to_aarch64[c] << 12);
}

static void tcg_out_insn_3509(TCGContext *s, AArch64Insn insn, TCGType ext,
                              int rd, int rn, int rm, int ra)
{
    tcg_out32(s, insn | ext << 31 | rm << 16 | ra << 10 | rn << 5 | rd);
}

#define tcg_out_insn_3503 tcg_out_insn_3502
#define tcg_out_insn_3508 tcg_out_insn_3502
#define tcg_out_insn_3510 tcg_out_insn_3502

/* ---- comparisons, branches and calls ----------------------------------- */

static void tcg_out_cmp(TCGContext *s, TCGType ext, int a, int b)
{
    /* SUBS (shifted register), result discarded. */
    tcg_out32(s, (ext ? 0x6b000000 : 0x2b000000) | b << 16 | a << 5 | 31);
}

static void tcg_out_brcond(TCGContext *s, TCGCond cond, int a, int b,
                           int label_index)
{
    TCGLabel *l = &s->labels[label_index];
    int32_t diff;

    tcg_out_cmp(s, TCG_TYPE_I64, a, b);
    diff = l->has_value
        ? (int32_t)((uint8_t *)l->u.value - s->code_ptr)
        : 0;
    if (l->has_value && (diff >> 2) >= -0x40000 && (diff >> 2) < 0x40000) {
        tcg_out_insn_3202(s, I3202_B_C, cond, diff >> 2);
    } else {
        uint8_t *ptr = s->code_ptr;
        tcg_out_insn_3202(s, I3202_B_C, cond, 0);
        tcg_out_reloc(s, ptr, 1 /* AARCH64_REL_BCOND */, label_index, 0);
    }
}

static void tcg_out_br(TCGContext *s, int label_index)
{
    TCGLabel *l = &s->labels[label_index];
    int32_t diff;

    if (l->has_value) {
        diff = (int32_t)((uint8_t *)l->u.value - s->code_ptr);
        if ((diff >> 2) >= -0x2000000 && (diff >> 2) < 0x2000000) {
            tcg_out_insn_3206(s, I3206_B, diff >> 2);
            return;
        }
    }
    {
        uint8_t *ptr = s->code_ptr;
        tcg_out_insn_3206(s, I3206_B, 0);
        tcg_out_reloc(s, ptr, 0 /* AARCH64_REL_B */, label_index, 0);
    }
}

/* Call a helper.  LR is saved on the stack; helper may clobber X0-X17. */
static void tcg_out_call(TCGContext *s, tcg_target_long target)
{
    /* stp x29, x30, [sp, #-16]! */
    tcg_out_insn_3314(s, I3314_STP, TCG_REG_FP, TCG_REG_LR, TCG_REG_SP,
                      -16, 1, 1);
    tcg_out_movi(s, TCG_TYPE_PTR, TCG_REG_TMP0, target);
    tcg_out_insn_3207(s, I3207_BLR, TCG_REG_TMP0);
    /* ldp x29, x30, [sp], #16 */
    tcg_out_insn_3314(s, I3314_LDP, TCG_REG_FP, TCG_REG_LR, TCG_REG_SP,
                      16, 0, 1);
}

/* ---- relocations ------------------------------------------------------- */

enum {
    AARCH64_REL_B = 0,
    AARCH64_REL_BCOND = 1,
};

static void patch_reloc(uint8_t *code_ptr, int type,
                        tcg_target_long value, tcg_target_long addend)
{
    uint32_t insn = *(uint32_t *)code_ptr;
    tcg_target_long diff = value - (tcg_target_long)code_ptr + addend;

    if (type == AARCH64_REL_B) {
        insn = (insn & ~0x03ffffffu) | ((diff >> 2) & 0x03ffffffu);
    } else if (type == AARCH64_REL_BCOND) {
        insn = (insn & ~0x007fff0u) | (((diff >> 2) & 0x7ffffu) << 5);
    } else {
        tcg_abort();
    }
    *(uint32_t *)code_ptr = insn;
    flush_icache_range((unsigned long)code_ptr, (unsigned long)code_ptr + 4);
}

/* ---- constraints ------------------------------------------------------- */

#define TCG_CT_CONST_AIMM 0x100
#define TCG_CT_CONST_LIMM 0x200
#define TCG_CT_CONST_ZERO 0x400

static int target_parse_constraint(TCGArgConstraint *ct, const char **pct_str)
{
    const char *ct_str = *pct_str;

    switch (*ct_str++) {
    case 'r':
        ct->ct |= TCG_CT_REG;
        tcg_regset_set32(ct->u.regs, 0, 0xffffffffu);
        break;
    case 'A':
        ct->ct |= TCG_CT_CONST_AIMM;
        break;
    case 'L':
        ct->ct |= TCG_CT_CONST_LIMM;
        break;
    case 'Z':
        ct->ct |= TCG_CT_CONST_ZERO;
        break;
    default:
        return -1;
    }
    *pct_str = ct_str;
    return 0;
}

static int tcg_target_const_match(tcg_target_long val, const TCGArgConstraint *ct)
{
    int ct_mask = (TCG_CT_CONST_AIMM | TCG_CT_CONST_LIMM | TCG_CT_CONST_ZERO);

    if (ct->ct & TCG_CT_CONST) {
        return 1;
    }
    if (!(ct->ct & ct_mask)) {
        return 0;
    }
    if ((ct->ct & TCG_CT_CONST_ZERO) && val == 0) {
        return 1;
    }
    /* AIMM: 0..255 replicated in every byte; LIMM: bitmask pattern.
     * The backend never uses either, so conservatively return false. */
    return 0;
}

static inline int tcg_target_get_call_iarg_regs_count(int flags)
{
    return 8;
}

static void tcg_out_addi(TCGContext *s, int reg, tcg_target_long val)
{
    if (val < 0) {
        tcg_out_insn_3401(s, I3401_SUBI, TCG_TYPE_I64, reg, reg, -val);
    } else if (val > 0) {
        tcg_out_insn_3401(s, I3401_ADDI, TCG_TYPE_I64, reg, reg, val);
    }
}

/* ---- register allocation ----------------------------------------------- */

#ifdef CONFIG_DEBUG_TCG
static const char *const tcg_target_reg_names[TCG_TARGET_NB_REGS] = {
    "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7",
    "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15",
    "x16", "x17", "x18", "x19", "x20", "x21", "x22", "x23",
    "x24", "x25", "x26", "x27", "x28", "fp", "lr", "sp",
};
#endif

/* X16/X17 are backend scratch; X18 is reserved by Darwin; X19 holds env;
 * X29 is the frame pointer; X30 is used as a branch scratch and to save LR;
 * X31 is SP/XZR.  That leaves X0-X15 and X20-X28 for TCG temps. */
static const int tcg_target_reg_alloc_order[] = {
    TCG_REG_X20, TCG_REG_X21, TCG_REG_X22, TCG_REG_X23,
    TCG_REG_X24, TCG_REG_X25, TCG_REG_X26, TCG_REG_X27,
    TCG_REG_X28,
    TCG_REG_X8, TCG_REG_X9, TCG_REG_X10, TCG_REG_X11,
    TCG_REG_X12, TCG_REG_X13, TCG_REG_X14, TCG_REG_X15,
    TCG_REG_X0, TCG_REG_X1, TCG_REG_X2, TCG_REG_X3,
    TCG_REG_X4, TCG_REG_X5, TCG_REG_X6, TCG_REG_X7,
};

static const int tcg_target_call_iarg_regs[8] = {
    TCG_REG_X0, TCG_REG_X1, TCG_REG_X2, TCG_REG_X3,
    TCG_REG_X4, TCG_REG_X5, TCG_REG_X6, TCG_REG_X7,
};
static const int tcg_target_call_oarg_regs[1] = { TCG_REG_X0 };

static uint8_t *tb_ret_addr;

/* ---- emit helpers ------------------------------------------------------ */

static void tcg_out_movi(TCGContext *s, TCGType type, int rd,
                         tcg_target_long value)
{
    uint64_t v = (uint64_t)value;
    int shift;

    tcg_out_insn_3405(s, I3405_MOVZ, type, rd, v & 0xffff, 0);
    for (shift = 16; shift < 64; shift += 16) {
        uint16_t chunk = (v >> shift) & 0xffff;
        if (chunk != 0) {
            tcg_out_insn_3405(s, I3405_MOVK, type, rd, chunk, shift);
        }
    }
}

static void tcg_out_mov(TCGContext *s, TCGType type, int rd, int rm)
{
    if (rd != rm) {
        /* ORR rd, xzr, rm */
        tcg_out32(s, 0x2a000000 | (type == TCG_TYPE_I64 ? 1u << 31 : 0) |
                  rm << 16 | 31 << 5 | rd);
    }
}

static void tcg_out_sx(TCGContext *s, TCGType type, int rd, int rn,
                       int bits)
{
    if (bits == (type == TCG_TYPE_I64 ? 64 : 32)) {
        tcg_out_mov(s, type, rd, rn);
    } else {
        int immr = (type == TCG_TYPE_I64 ? 64 : 32) - bits;
        tcg_out_insn_3402(s, I3402_SBFM, type, rd, rn,
                          type == TCG_TYPE_I64, immr & 63, bits - 1);
    }
}

static void tcg_out_zx(TCGContext *s, TCGType type, int rd, int rn,
                       int bits)
{
    if (bits == (type == TCG_TYPE_I64 ? 64 : 32)) {
        tcg_out_mov(s, type, rd, rn);
    } else {
        tcg_out_insn_3402(s, I3402_UBFM, type, rd, rn,
                          type == TCG_TYPE_I64, 0, bits - 1);
    }
}

/* TCG spills use byte offsets; the AArch64 unsigned-offset field is scaled. */
static void tcg_out_ld(TCGContext *s, TCGType type, int rd,
                       int base, tcg_target_long offset)
{
    AArch64Insn op = (type == TCG_TYPE_I64) ? I3312_LDRX : I3312_LDRW;
    int scale = (type == TCG_TYPE_I64) ? 8 : 4;

    tcg_out_insn_3312(s, op, rd, base, offset / scale);
}

static void tcg_out_st(TCGContext *s, TCGType type, int rs,
                       int base, tcg_target_long offset)
{
    AArch64Insn op = (type == TCG_TYPE_I64) ? I3312_STRX : I3312_STRW;
    int scale = (type == TCG_TYPE_I64) ? 8 : 4;

    tcg_out_insn_3312(s, op, rs, base, offset / scale);
}

/* args[2] of ld/st ops is a byte offset; AArch64's field is access-scaled. */
static void tcg_out_ldst_off(TCGContext *s, AArch64Insn op,
                             int rd, int rn, tcg_target_long off, int scale)
{
    tcg_out_insn_3312(s, op, rd, rn, off / scale);
}

/* ---- opcode table ------------------------------------------------------ */

static const TCGTargetOpDef aarch64_op_defs[] = {
    { INDEX_op_exit_tb, { } },
    { INDEX_op_goto_tb, { } },
    { INDEX_op_call, { "r" } },
    { INDEX_op_jmp, { "r" } },
    { INDEX_op_br, { } },

    { INDEX_op_mov_i32, { "r", "r" } },
    { INDEX_op_movi_i32, { "r" } },
    { INDEX_op_ld8u_i32, { "r", "r" } },
    { INDEX_op_ld8s_i32, { "r", "r" } },
    { INDEX_op_ld16u_i32, { "r", "r" } },
    { INDEX_op_ld16s_i32, { "r", "r" } },
    { INDEX_op_ld_i32, { "r", "r" } },
    { INDEX_op_st8_i32, { "r", "r" } },
    { INDEX_op_st16_i32, { "r", "r" } },
    { INDEX_op_st_i32, { "r", "r" } },

    { INDEX_op_add_i32, { "r", "r", "r" } },
    { INDEX_op_sub_i32, { "r", "r", "r" } },
    { INDEX_op_mul_i32, { "r", "r", "r" } },
    { INDEX_op_and_i32, { "r", "r", "r" } },
    { INDEX_op_or_i32, { "r", "r", "r" } },
    { INDEX_op_xor_i32, { "r", "r", "r" } },
    { INDEX_op_shl_i32, { "r", "r", "r" } },
    { INDEX_op_shr_i32, { "r", "r", "r" } },
    { INDEX_op_sar_i32, { "r", "r", "r" } },
    { INDEX_op_brcond_i32, { "r", "r" } },
    { INDEX_op_setcond_i32, { "r", "r", "r" } },

    { INDEX_op_mov_i64, { "r", "r" } },
    { INDEX_op_movi_i64, { "r" } },
    { INDEX_op_ld8u_i64, { "r", "r" } },
    { INDEX_op_ld8s_i64, { "r", "r" } },
    { INDEX_op_ld16u_i64, { "r", "r" } },
    { INDEX_op_ld16s_i64, { "r", "r" } },
    { INDEX_op_ld32u_i64, { "r", "r" } },
    { INDEX_op_ld32s_i64, { "r", "r" } },
    { INDEX_op_ld_i64, { "r", "r" } },
    { INDEX_op_st8_i64, { "r", "r" } },
    { INDEX_op_st16_i64, { "r", "r" } },
    { INDEX_op_st32_i64, { "r", "r" } },
    { INDEX_op_st_i64, { "r", "r" } },

    { INDEX_op_add_i64, { "r", "r", "r" } },
    { INDEX_op_sub_i64, { "r", "r", "r" } },
    { INDEX_op_mul_i64, { "r", "r", "r" } },
    { INDEX_op_and_i64, { "r", "r", "r" } },
    { INDEX_op_or_i64, { "r", "r", "r" } },
    { INDEX_op_xor_i64, { "r", "r", "r" } },
    { INDEX_op_shl_i64, { "r", "r", "r" } },
    { INDEX_op_shr_i64, { "r", "r", "r" } },
    { INDEX_op_sar_i64, { "r", "r", "r" } },
    { INDEX_op_brcond_i64, { "r", "r" } },
    { INDEX_op_setcond_i64, { "r", "r", "r" } },

    { INDEX_op_qemu_ld8u, { "r", "r" } },
    { INDEX_op_qemu_ld8s, { "r", "r" } },
    { INDEX_op_qemu_ld16u, { "r", "r" } },
    { INDEX_op_qemu_ld16s, { "r", "r" } },
    { INDEX_op_qemu_ld32u, { "r", "r" } },
    { INDEX_op_qemu_ld32s, { "r", "r" } },
    { INDEX_op_qemu_ld64, { "r", "r" } },
    { INDEX_op_qemu_st8, { "r", "r" } },
    { INDEX_op_qemu_st16, { "r", "r" } },
    { INDEX_op_qemu_st32, { "r", "r" } },
    { INDEX_op_qemu_st64, { "r", "r" } },

    { -1 },
};

void tcg_target_init(TCGContext *s)
{
    if ((1 << CPU_TLB_ENTRY_BITS) != sizeof(CPUTLBEntry)) {
        tcg_abort();
    }

    tcg_regset_set32(tcg_target_available_regs[TCG_TYPE_I32], 0, 0xffffffff);
    tcg_regset_set32(tcg_target_available_regs[TCG_TYPE_I64], 0, 0xffffffff);
    tcg_regset_set32(tcg_target_call_clobber_regs, 0,
                     (1u << TCG_REG_X0)  | (1u << TCG_REG_X1)  |
                     (1u << TCG_REG_X2)  | (1u << TCG_REG_X3)  |
                     (1u << TCG_REG_X4)  | (1u << TCG_REG_X5)  |
                     (1u << TCG_REG_X6)  | (1u << TCG_REG_X7)  |
                     (1u << TCG_REG_X8)  | (1u << TCG_REG_X9)  |
                     (1u << TCG_REG_X10) | (1u << TCG_REG_X11) |
                     (1u << TCG_REG_X12) | (1u << TCG_REG_X13) |
                     (1u << TCG_REG_X14) | (1u << TCG_REG_X15) |
                     (1u << TCG_REG_X16) | (1u << TCG_REG_X17) |
                     (1u << TCG_REG_X30));

    tcg_regset_clear(s->reserved_regs);
    tcg_regset_set_reg(s->reserved_regs, TCG_REG_SP);
    tcg_regset_set_reg(s->reserved_regs, TCG_REG_FP);
    tcg_regset_set_reg(s->reserved_regs, TCG_REG_X16);
    tcg_regset_set_reg(s->reserved_regs, TCG_REG_X17);
    tcg_regset_set_reg(s->reserved_regs, TCG_REG_X18);
    /* X19 holds env. It must NOT be in reserved_regs: tcg_global_reg_new_ptr()
     * aborts if the env register is reserved. It is excluded from
     * tcg_target_reg_alloc_order instead, which keeps it out of allocation. */
    tcg_regset_set_reg(s->reserved_regs, TCG_REG_X30);

    tcg_add_target_add_op_defs(aarch64_op_defs);
}

/* PUSH_SIZE: FP, LR + X20..X28 (20 registers, 160 bytes).
 * The frame is aligned to 16 bytes and leaves room for TCG temps/calls. */
#define A64_PUSH_SIZE 160
#define A64_FRAME_SIZE ((A64_PUSH_SIZE + TCG_STATIC_CALL_ARGS_SIZE + 15) & ~15)

void tcg_target_qemu_prologue(TCGContext *s)
{
    int r;

    /* stp x29, x30, [sp, #-16]! */
    tcg_out_insn_3314(s, I3314_STP, TCG_REG_FP, TCG_REG_LR,
                      TCG_REG_SP, -16, 1, 1);
    /* stp x20, x21, [sp, #-160]! (pre-index allocates the whole frame) */
    tcg_out_insn_3314(s, I3314_STP, TCG_REG_X20, TCG_REG_X21,
                      TCG_REG_SP, -A64_PUSH_SIZE, 1, 1);
    for (r = TCG_REG_X22; r <= TCG_REG_X27; r += 2) {
        int ofs = (r - TCG_REG_X20 + 2) * 8;
        tcg_out_insn_3314(s, I3314_STP, r, r + 1, TCG_REG_SP, ofs, 1, 0);
    }
    tcg_out_insn_3401(s, I3401_SUBI, TCG_TYPE_I64, TCG_REG_SP, TCG_REG_SP,
                      A64_FRAME_SIZE - A64_PUSH_SIZE);
    tcg_set_frame(s, TCG_REG_SP, TCG_STATIC_CALL_ARGS_SIZE, 0);

    /* First argument is the TB pointer (env is in x19, kept by the C caller). */
    tcg_out_insn_3207(s, I3207_BR, TCG_REG_X0);

    tb_ret_addr = s->code_ptr;

    tcg_out_insn_3401(s, I3401_ADDI, TCG_TYPE_I64, TCG_REG_SP, TCG_REG_SP,
                      A64_FRAME_SIZE - A64_PUSH_SIZE);
    for (r = TCG_REG_X22; r <= TCG_REG_X27; r += 2) {
        int ofs = (r - TCG_REG_X20 + 2) * 8;
        tcg_out_insn_3314(s, I3314_LDP, r, r + 1, TCG_REG_SP, ofs, 1, 0);
    }
    tcg_out_insn_3314(s, I3314_LDP, TCG_REG_X20, TCG_REG_X21,
                      TCG_REG_SP, A64_PUSH_SIZE, 0, 1);
    tcg_out_insn_3314(s, I3314_LDP, TCG_REG_FP, TCG_REG_LR,
                      TCG_REG_SP, 16, 0, 1);
    tcg_out_insn_3207(s, I3207_RET, TCG_REG_LR);
}

/* ---- main opcode dispatcher -------------------------------------------- */

static void tcg_out_op(TCGContext *s, int opc, const TCGArg *args,
                       const int *const_args)
{
    switch (opc) {
    case INDEX_op_exit_tb:
        tcg_out_movi(s, TCG_TYPE_PTR, TCG_REG_X0, args[0]);
        tcg_out_insn_3206(s, I3206_B,
                          ((uint8_t *)tb_ret_addr - s->code_ptr) >> 2);
        break;

    case INDEX_op_goto_tb:
        /* Indirect jump through s->tb_next[slot]; no direct-patch support. */
        s->tb_next_offset[args[0]] = (uint8_t *)s->code_ptr - s->code_buf;
        tcg_out_movi(s, TCG_TYPE_PTR, TCG_REG_TMP0,
                     (tcg_target_long)&s->tb_next[args[0]]);
        tcg_out_insn_3312(s, I3312_LDRX, TCG_REG_TMP0, TCG_REG_TMP0, 0);
        tcg_out_insn_3207(s, I3207_BR, TCG_REG_TMP0);
        break;

    case INDEX_op_call:
        tcg_out_call(s, args[0]);
        break;

    case INDEX_op_jmp:
        tcg_out_insn_3207(s, I3207_BR, args[0]);
        break;

    case INDEX_op_br:
        tcg_out_br(s, args[0]);
        break;

    case INDEX_op_movi_i32:
        tcg_out_movi(s, TCG_TYPE_I32, args[0], (uint32_t)args[1]);
        break;
    case INDEX_op_movi_i64:
        tcg_out_movi(s, TCG_TYPE_I64, args[0], args[1]);
        break;

    case INDEX_op_ld8u_i32:
        tcg_out_ldst_off(s, I3312_LDRB, args[0], args[1], args[2], 1);
        break;
    case INDEX_op_ld8u_i64:
        tcg_out_ldst_off(s, I3312_LDRB, args[0], args[1], args[2], 1);
        break;
    case INDEX_op_ld8s_i32:
        tcg_out_ldst_off(s, I3312_LDRSBW, args[0], args[1], args[2], 1);
        break;
    case INDEX_op_ld8s_i64:
        tcg_out_ldst_off(s, I3312_LDRSBX, args[0], args[1], args[2], 1);
        break;
    case INDEX_op_ld16u_i32:
    case INDEX_op_ld16u_i64:
        tcg_out_ldst_off(s, I3312_LDRH, args[0], args[1], args[2], 2);
        break;
    case INDEX_op_ld16s_i32:
        tcg_out_ldst_off(s, I3312_LDRSHW, args[0], args[1], args[2], 2);
        break;
    case INDEX_op_ld16s_i64:
        tcg_out_ldst_off(s, I3312_LDRSHX, args[0], args[1], args[2], 2);
        break;
    case INDEX_op_ld_i32:
    case INDEX_op_ld32u_i64:
        tcg_out_ldst_off(s, I3312_LDRW, args[0], args[1], args[2], 4);
        break;
    case INDEX_op_ld32s_i64:
        tcg_out_ldst_off(s, I3312_LDRSWX, args[0], args[1], args[2], 4);
        break;
    case INDEX_op_ld_i64:
        tcg_out_ldst_off(s, I3312_LDRX, args[0], args[1], args[2], 8);
        break;

    case INDEX_op_st8_i32:
    case INDEX_op_st8_i64:
        tcg_out_ldst_off(s, I3312_STRB, args[1], args[0], args[2], 1);
        break;
    case INDEX_op_st16_i32:
    case INDEX_op_st16_i64:
        tcg_out_ldst_off(s, I3312_STRH, args[1], args[0], args[2], 2);
        break;
    case INDEX_op_st_i32:
    case INDEX_op_st32_i64:
        tcg_out_ldst_off(s, I3312_STRW, args[1], args[0], args[2], 4);
        break;
    case INDEX_op_st_i64:
        tcg_out_ldst_off(s, I3312_STRX, args[1], args[0], args[2], 8);
        break;

    case INDEX_op_add_i32:
        tcg_out_insn_3502(s, I3502_ADD, TCG_TYPE_I32,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_add_i64:
        tcg_out_insn_3502(s, I3502_ADD, TCG_TYPE_I64,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_sub_i32:
        tcg_out_insn_3502(s, I3502_SUB, TCG_TYPE_I32,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_sub_i64:
        tcg_out_insn_3502(s, I3502_SUB, TCG_TYPE_I64,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_mul_i32:
        tcg_out_insn_3509(s, I3509_MADD, TCG_TYPE_I32,
                          args[0], args[1], args[2], TCG_REG_XZR);
        break;
    case INDEX_op_mul_i64:
        tcg_out_insn_3509(s, I3509_MADD, TCG_TYPE_I64,
                          args[0], args[1], args[2], TCG_REG_XZR);
        break;
    case INDEX_op_and_i32:
        tcg_out_insn_3510(s, I3510_AND, TCG_TYPE_I32,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_and_i64:
        tcg_out_insn_3510(s, I3510_AND, TCG_TYPE_I64,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_or_i32:
        tcg_out_insn_3510(s, I3510_ORR, TCG_TYPE_I32,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_or_i64:
        tcg_out_insn_3510(s, I3510_ORR, TCG_TYPE_I64,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_xor_i32:
        tcg_out_insn_3510(s, I3510_EOR, TCG_TYPE_I32,
                          args[0], args[1], args[2]);
        break;
    case INDEX_op_xor_i64:
        tcg_out_insn_3510(s, I3510_EOR, TCG_TYPE_I64,
                          args[0], args[1], args[2]);
        break;

    case INDEX_op_shl_i32:
        tcg_out_insn_3402(s, I3402_UBFM, TCG_TYPE_I32, args[0], args[1], 0,
                          (-(int)args[2]) & 31, 31 - args[2]);
        break;
    case INDEX_op_shl_i64:
        tcg_out_insn_3402(s, I3402_UBFM, TCG_TYPE_I64, args[0], args[1], 1,
                          (-(int)args[2]) & 63, 63 - args[2]);
        break;
    case INDEX_op_shr_i32:
        tcg_out_insn_3402(s, I3402_UBFM, TCG_TYPE_I32, args[0], args[1], 0,
                          args[2], 31);
        break;
    case INDEX_op_shr_i64:
        tcg_out_insn_3402(s, I3402_UBFM, TCG_TYPE_I64, args[0], args[1], 1,
                          args[2], 63);
        break;
    case INDEX_op_sar_i32:
        tcg_out_insn_3402(s, I3402_SBFM, TCG_TYPE_I32, args[0], args[1], 0,
                          args[2], 31);
        break;
    case INDEX_op_sar_i64:
        tcg_out_insn_3402(s, I3402_SBFM, TCG_TYPE_I64, args[0], args[1], 1,
                          args[2], 63);
        break;

    case INDEX_op_brcond_i32:
    case INDEX_op_brcond_i64:
        tcg_out_brcond(s, args[2], args[0], args[1], args[3]);
        break;

    case INDEX_op_setcond_i32:
    case INDEX_op_setcond_i64: {
        TCGType type = (opc == INDEX_op_setcond_i64)
                     ? TCG_TYPE_I64 : TCG_TYPE_I32;
        /* cset = csinc xd, xzr, xzr, invert(cond) */
        tcg_out_cmp(s, type, args[1], args[2]);
        tcg_out_insn_3506(s, I3506_CSINC, type, args[0], TCG_REG_XZR,
                          TCG_REG_XZR, tcg_invert_cond(args[3]));
        break;
    }

    /* Guest memory: always call the softmmu helper. */
    case INDEX_op_qemu_ld8u:
    case INDEX_op_qemu_ld8s:
    case INDEX_op_qemu_ld16u:
    case INDEX_op_qemu_ld16s:
    case INDEX_op_qemu_ld32u:
    case INDEX_op_qemu_ld32s:
    case INDEX_op_qemu_ld64: {
        static void *const ld_helpers[6] = {
            __ldb_mmu, __ldw_mmu, __ldl_mmu,
            __ldl_mmu, __ldl_mmu, __ldq_mmu,
        };
        int kind;

        switch (opc) {
        case INDEX_op_qemu_ld8u:  kind = 0; break;
        case INDEX_op_qemu_ld8s:  kind = 0; break;
        case INDEX_op_qemu_ld16u: kind = 1; break;
        case INDEX_op_qemu_ld16s: kind = 1; break;
        case INDEX_op_qemu_ld32u: kind = 2; break;
        case INDEX_op_qemu_ld32s: kind = 2; break;
        default:                  kind = 5; break;
        }
        tcg_out_mov(s, TCG_TYPE_I64, TCG_REG_X0, args[1]);
        tcg_out_movi(s, TCG_TYPE_I32, TCG_REG_X1, args[2]);
        tcg_out_call(s, (tcg_target_long)ld_helpers[kind]);

        if (opc == INDEX_op_qemu_ld8s) {
            tcg_out_sx(s, TCG_TYPE_I32, args[0], TCG_REG_X0, 8);
        } else if (opc == INDEX_op_qemu_ld16s) {
            tcg_out_sx(s, TCG_TYPE_I32, args[0], TCG_REG_X0, 16);
        } else if (opc == INDEX_op_qemu_ld32s) {
            tcg_out_sx(s, TCG_TYPE_I64, args[0], TCG_REG_X0, 32);
        } else if (opc == INDEX_op_qemu_ld32u) {
            tcg_out_zx(s, TCG_TYPE_I32, args[0], TCG_REG_X0, 32);
        } else if (opc == INDEX_op_qemu_ld64) {
            /* split the 64-bit result into two 32-bit TCG temps */
            tcg_out_mov(s, TCG_TYPE_I32, args[0], TCG_REG_X0);
            tcg_out_insn_3402(s, I3402_UBFM, TCG_TYPE_I64, args[1],
                              TCG_REG_X0, 1, 32, 63);
        } else {
            tcg_out_mov(s, TCG_TYPE_I32, args[0], TCG_REG_X0);
        }
        break;
    }

    case INDEX_op_qemu_st8:
    case INDEX_op_qemu_st16:
    case INDEX_op_qemu_st32:
    case INDEX_op_qemu_st64: {
        static void *const st_helpers[4] = {
            __stb_mmu, __stw_mmu, __stl_mmu, __stq_mmu,
        };
        int kind;

        switch (opc) {
        case INDEX_op_qemu_st8:  kind = 0; break;
        case INDEX_op_qemu_st16: kind = 1; break;
        case INDEX_op_qemu_st32: kind = 2; break;
        default:                 kind = 3; break;
        }
        tcg_out_mov(s, TCG_TYPE_I64, TCG_REG_X0, args[1]);
        tcg_out_mov(s, TCG_TYPE_I64, TCG_REG_X1, args[0]);
        tcg_out_movi(s, TCG_TYPE_I32, TCG_REG_X2, args[2]);
        tcg_out_call(s, (tcg_target_long)st_helpers[kind]);
        break;
    }

    case INDEX_op_end:
    case INDEX_op_nop:
    case INDEX_op_nop1:
    case INDEX_op_nop2:
    case INDEX_op_nop3:
    case INDEX_op_discard:
    case INDEX_op_set_label:
    case INDEX_op_debug_insn_start:
        break;

    default:
        fprintf(stderr, "unsupported TCG opcode %d\n", opc);
        tcg_abort();
    }
}
