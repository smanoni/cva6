# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zicfiss shadow stack, Sv39
#-----------------------------------------------------------------------
# Test Description:
# In S-mode with Sv39 and menvcfg.SSE set:
#   1. SSPUSH, C.SSPUSH, SSPOPCHK and C.SSPOPCHK move ssp by 8 and access
#      the shadow stack page, SSRDP reads ssp, loads read the page.
#   2. SSPOPCHK of a value other than the link register raises a
#      software-check exception (cause 18, tval 3) and leaves ssp. The
#      MOP.RR.7, MOP.R.28 and C.MOP.n encodings Zicfiss does not define
#      keep their Zimop/Zcmop behaviour.
#   3. Shadow stack accesses to a read-only page raise a store/AMO page
#      fault, to a read-write or execute-only page a store/AMO access
#      fault, also for SSPOPCHK. The low bits of ssp are read-only zero.
#   4. SSPUSH needs the D bit, SSPOPCHK does not.
#   5. A store or an AMO to a shadow stack page raises a store/AMO access
#      fault, SSAMOSWAP swaps on a shadow stack page only, and a fetch
#      from a shadow stack page raises an instruction access fault.
#   6. Without translation, shadow stack instructions raise a store/AMO
#      access fault.
# With menvcfg.SSE clear, the instructions revert to their Zimop/Zcmop
# behaviour, SSAMOSWAP and ssp are illegal, and pte.xwr = 010 is
# reserved. In M-mode, SSAMOSWAP raises a store/AMO access fault.
#
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zicfiss, Zcmop, Sv39 and TvalEn.
#=======================================================================
#include "encoding.h"

.option arch, +zicfiss, +zcmop

#define CAUSE_SW_CHECK     18
#define SHADOW_STACK_FAULT 3
#define MENVCFG_SSE        0x8
#define CSR_SSP            0x011
#define NO_TRAP            -1
#define PRV_S              1
#define PRV_M              3

#define PTE_SS    (PTE_D | PTE_A | PTE_W | PTE_V)
#define PTE_SS_ND (PTE_A | PTE_W | PTE_V)
#define PTE_RO    (PTE_D | PTE_A | PTE_R | PTE_V)
#define PTE_RW    (PTE_D | PTE_A | PTE_W | PTE_R | PTE_V)
#define PTE_XO    (PTE_D | PTE_A | PTE_X | PTE_V)
#define PTE_CODE  (PTE_D | PTE_A | PTE_X | PTE_W | PTE_R | PTE_V)

# Virtual pages, VPN2 = 2 and VPN1 = 2: l0_data[n] maps VA_BASE + n * 4 KiB
#define VA_BASE   0x80400000
#define VA_SS     (VA_BASE + 0x1000)
#define VA_RO     (VA_BASE + 0x2000)
#define VA_RW     (VA_BASE + 0x3000)
#define VA_XO     (VA_BASE + 0x4000)
#define VA_SS_ND  (VA_BASE + 0x5000)
#define VA_SS_X   (VA_BASE + 0x6000)

#define VAL_A 0x1111222233334444
#define VAL_B 0x5555666677778888

/* t0 = PTE pointing at the page of \sym, with flags \flags */
.macro PTE_OF sym, flags
  la   t0, \sym
  srli t0, t0, 12
  slli t0, t0, 10
  ori  t0, t0, \flags
.endm

/* l0_data[\n] = page of \sym with \flags */
.macro MAP_DATA n, sym, flags
  PTE_OF \sym, \flags
  la   t1, pgtb_l0_data
  sd   t0, (\n * 8)(t1)
.endm

/* The next trap must have cause \cause, be taken on \epc with the tval
   in s9 (set by the caller after the macro), then go on at \resume in
   mode \prv. */
.macro EXPECT_TRAP cause, epc, prv, resume
  li   s10, \cause
  li   s9, 0
  la   s8, \epc
  li   s6, \prv
  la   s11, \resume
.endm

.macro CHECK_TRAPPED
  li   t5, NO_TRAP
  bne  s10, t5, fail
.endm

.macro CHECK_SSP val
  csrr t5, CSR_SSP
  li   t6, \val
  bne  t5, t6, fail
.endm

.text
.global _start
_start:
    la   t0, trap_handler
    csrw mtvec, t0
    csrw medeleg, zero
    li   s10, NO_TRAP
    li   t0, -1
    csrw pmpaddr0, t0
    li   t0, 0x1f
    csrw pmpcfg0, t0

    # ---------------- page tables --------------------------------
    PTE_OF pgtb_l1, PTE_V
    la   t1, pgtb_l2
    sd   t0, (2 * 8)(t1)
    PTE_OF pgtb_l0_code, PTE_V
    la   t1, pgtb_l1
    sd   t0, 0(t1)
    PTE_OF pgtb_l0_data, PTE_V
    la   t1, pgtb_l1
    sd   t0, (2 * 8)(t1)

    # l0_code: identity map the first 2 MiB from 0x8000_0000
    la   t1, pgtb_l0_code
    li   t2, 0x80000000
    li   t3, 512
    li   t4, PTE_CODE
1:  srli t0, t2, 12
    slli t0, t0, 10
    or   t0, t0, t4
    sd   t0, 0(t1)
    addi t1, t1, 8
    li   t5, 4096
    add  t2, t2, t5
    addi t3, t3, -1
    bnez t3, 1b

    MAP_DATA 1, frame_ss, PTE_SS
    MAP_DATA 2, frame_ro, PTE_RO
    MAP_DATA 3, frame_rw, PTE_RW
    MAP_DATA 4, frame_xo, PTE_XO
    MAP_DATA 5, frame_ss_nd, PTE_SS_ND
    MAP_DATA 6, frame_ss_x, PTE_SS

    # the clean shadow stack page holds VAL_A at its top
    la   t1, frame_ss_nd + 4088
    li   t0, VAL_A
    sd   t0, 0(t1)

    la   t0, pgtb_l2
    srli t0, t0, 12
    li   t1, SATP_MODE_SV39
    slli t1, t1, 60
    or   t0, t0, t1
    csrw satp, t0
    sfence.vma

    li   t0, MENVCFG_SSE
    csrs menvcfg, t0
    csrr t1, menvcfg
    and  t1, t1, t0
    beqz t1, fail

    # ---------------- 1. push, pop, read ---------------------------
    li   t0, (VA_SS + 4096)
    csrw CSR_SSP, t0
    li   t1, (PRV_S << 11)
    li   t0, MSTATUS_MPP
    csrc mstatus, t0
    csrs mstatus, t1
    la   t0, s_code
    csrw mepc, t0
    mret

s_code:
    li   ra, VAL_A
    li   t0, VAL_B
    sspush ra
    sspush t0
    c.sspush ra
    ssrdp a0
    li   t1, (VA_SS + 4096 - 24)
    bne  a0, t1, fail
    CHECK_SSP (VA_SS + 4096 - 24)
    # the shadow stack is readable by loads
    li   t1, (VA_SS + 4096 - 24)
    ld   t2, 0(t1)
    bne  t2, ra, fail
    ld   t2, 8(t1)
    bne  t2, t0, fail
    ld   t2, 16(t1)
    bne  t2, ra, fail

    li   t0, VAL_A
    c.sspopchk t0
    li   t0, VAL_B
    sspopchk t0
    sspopchk ra
    CHECK_SSP (VA_SS + 4096)

    # back-to-back pushes and pops, mixed with stores and loads
    li   s2, 16
    li   ra, 0x100
    li   t1, (VA_RW + 2048)
push_loop:
    sspush ra
    sd   ra, 0(t1)
    addi ra, ra, 1
    c.sspush ra
    addi ra, ra, 1
    addi s2, s2, -1
    bnez s2, push_loop
    CHECK_SSP (VA_SS + 4096 - 256)
    li   s2, 16
pop_loop:
    addi t0, ra, -1
    c.sspopchk t0
    addi ra, ra, -2
    ld   t2, 0(t1)
    sspopchk ra
    addi s2, s2, -1
    bnez s2, pop_loop
    CHECK_SSP (VA_SS + 4096)

    # ---------------- 2. mismatch ----------------------------------
    sspush ra
    EXPECT_TRAP CAUSE_SW_CHECK, mismatch, PRV_S, after_mismatch
    li   s9, SHADOW_STACK_FAULT
    li   t0, VAL_B
mismatch:
    sspopchk t0
    j    fail
after_mismatch:
    CHECK_TRAPPED
    CHECK_SSP (VA_SS + 4096 - 8)
    sspopchk ra
    CHECK_SSP (VA_SS + 4096)

    # MOP.RR.7, MOP.R.28 and C.MOP.n encodings that Zicfiss does not
    # define keep their Zimop/Zcmop behaviour while it is active
    li   ra, VAL_A
    li   t2, -1
    .word 0xce1043f3             # mop.rr.7 t2, x0, ra
    bnez t2, fail
    li   t2, -1
    .word 0xceb143f3             # mop.rr.7 t2, sp, a1
    bnez t2, fail
    .word 0xce154073             # mop.rr.7 x0, a0, ra
    .word 0xce204073             # mop.rr.7 x0, x0, sp
    li   t2, -1
    .word 0xcdc0c3f3             # mop.r.28 t2, ra
    bnez t2, fail
    .word 0xcdc14073             # mop.r.28 x0, sp
    .hword 0x6181                # c.mop.3
    .hword 0x6381                # c.mop.7
    CHECK_SSP (VA_SS + 4096)

    # ---------------- 3. other pages and misaligned ssp ------------
    li   t0, (VA_RO + 4096)
    csrw CSR_SSP, t0
    EXPECT_TRAP CAUSE_STORE_PAGE_FAULT, push_ro, PRV_S, after_push_ro
    li   s9, (VA_RO + 4088)
push_ro:
    sspush ra
    j    fail
after_push_ro:
    CHECK_TRAPPED
    CHECK_SSP (VA_RO + 4096)

    li   t0, (VA_RO + 4088)
    csrw CSR_SSP, t0
    EXPECT_TRAP CAUSE_STORE_PAGE_FAULT, pop_ro, PRV_S, after_pop_ro
    li   s9, (VA_RO + 4088)
pop_ro:
    sspopchk ra
    j    fail
after_pop_ro:
    CHECK_TRAPPED

    li   t0, (VA_RW + 4096)
    csrw CSR_SSP, t0
    EXPECT_TRAP CAUSE_STORE_ACCESS, push_rw, PRV_S, after_push_rw
    li   s9, (VA_RW + 4088)
push_rw:
    sspush ra
    j    fail
after_push_rw:
    CHECK_TRAPPED

    li   t0, (VA_RW + 4088)
    csrw CSR_SSP, t0
    EXPECT_TRAP CAUSE_STORE_ACCESS, pop_rw, PRV_S, after_pop_rw
    li   s9, (VA_RW + 4088)
pop_rw:
    sspopchk ra
    j    fail
after_pop_rw:
    CHECK_TRAPPED

    li   t0, (VA_XO + 4096)
    csrw CSR_SSP, t0
    EXPECT_TRAP CAUSE_STORE_ACCESS, push_xo, PRV_S, after_push_xo
    li   s9, (VA_XO + 4088)
push_xo:
    sspush ra
    j    fail
after_push_xo:
    CHECK_TRAPPED

    # ssp is XLEN aligned: its low bits are read-only zero
    li   t0, (VA_SS + 4092)
    csrw CSR_SSP, t0
    CHECK_SSP (VA_SS + 4088)

    # ---------------- 4. D bit -------------------------------------
    li   t0, (VA_SS_ND + 4088)
    csrw CSR_SSP, t0
    li   ra, VAL_A
    sspopchk ra
    CHECK_SSP (VA_SS_ND + 4096)
    EXPECT_TRAP CAUSE_STORE_PAGE_FAULT, push_nd, PRV_S, after_push_nd
    li   s9, (VA_SS_ND + 4088)
push_nd:
    sspush ra
    j    fail
after_push_nd:
    CHECK_TRAPPED
    CHECK_SSP (VA_SS_ND + 4096)

    # ---------------- 5. stores, AMOs, SSAMOSWAP, fetch ------------
    EXPECT_TRAP CAUSE_STORE_ACCESS, store_ss, PRV_S, after_store_ss
    li   s9, VA_SS
    li   t1, VA_SS
store_ss:
    sd   ra, 0(t1)
    j    fail
after_store_ss:
    CHECK_TRAPPED

    EXPECT_TRAP CAUSE_STORE_ACCESS, amo_ss, PRV_S, after_amo_ss
    li   s9, VA_SS
    li   t1, VA_SS
amo_ss:
    amoswap.d t2, ra, (t1)
    j    fail
after_amo_ss:
    CHECK_TRAPPED

    li   t1, VA_SS
    li   t2, VAL_B
    ssamoswap.d t3, t2, (t1)
    ld   t4, 0(t1)
    bne  t4, t2, fail
    li   t2, VAL_A
    ssamoswap.d t3, t2, (t1)
    li   t4, VAL_B
    bne  t3, t4, fail
    li   t2, 0x7654321
    ssamoswap.w t3, t2, (t1)
    li   t4, 0x33334444
    bne  t3, t4, fail
    lw   t3, 0(t1)
    bne  t3, t2, fail

    EXPECT_TRAP CAUSE_STORE_ACCESS, swap_rw, PRV_S, after_swap_rw
    li   s9, VA_RW
    li   t1, VA_RW
swap_rw:
    ssamoswap.d t3, t2, (t1)
    j    fail
after_swap_rw:
    CHECK_TRAPPED

    EXPECT_TRAP CAUSE_FETCH_ACCESS, after_fetch_ss, PRV_S, after_fetch_ss
    li   s8, VA_SS_X
    li   s9, VA_SS_X
    li   t1, VA_SS_X
    jr   t1
    j    fail
after_fetch_ss:
    CHECK_TRAPPED

    # ---------------- 6. no translation ----------------------------
    EXPECT_TRAP CAUSE_SUPERVISOR_ECALL, s_ecall, PRV_M, m_code
s_ecall:
    ecall
m_code:
    CHECK_TRAPPED
    csrw satp, zero
    li   t0, (VA_SS + 4096)
    csrw CSR_SSP, t0
    li   t1, (PRV_S << 11)
    li   t0, MSTATUS_MPP
    csrc mstatus, t0
    csrs mstatus, t1
    la   t0, s_bare
    csrw mepc, t0
    mret
s_bare:
    EXPECT_TRAP CAUSE_STORE_ACCESS, push_bare, PRV_M, m_code_2
    li   s9, (VA_SS + 4088)
push_bare:
    sspush ra
    j    fail
m_code_2:
    CHECK_TRAPPED

    # ---------------- M-mode ---------------------------------------
    # Zicfiss is never active in M-mode
    li   t0, 0x80001000
    csrw CSR_SSP, t0
    sspush ra
    sspopchk ra
    ssrdp a0
    bnez a0, fail
    CHECK_SSP 0x80001000
    EXPECT_TRAP CAUSE_STORE_ACCESS, swap_m, PRV_M, after_swap_m
    la   s9, frame_rw
    la   t1, frame_rw
swap_m:
    ssamoswap.d t3, t2, (t1)
    j    fail
after_swap_m:
    CHECK_TRAPPED

    # ---------------- menvcfg.SSE clear ----------------------------
    la   t0, pgtb_l2
    srli t0, t0, 12
    li   t1, SATP_MODE_SV39
    slli t1, t1, 60
    or   t0, t0, t1
    csrw satp, t0
    sfence.vma
    li   t0, MENVCFG_SSE
    csrc menvcfg, t0
    li   t0, (VA_SS + 4096)
    csrw CSR_SSP, t0
    li   t1, (PRV_S << 11)
    li   t0, MSTATUS_MPP
    csrc mstatus, t0
    csrs mstatus, t1
    la   t0, s_no_sse
    csrw mepc, t0
    mret
s_no_sse:
    li   ra, VAL_A
    sspush ra
    c.sspush ra
    sspopchk ra
    c.sspopchk t0
    li   a0, 1
    ssrdp a0
    bnez a0, fail

    EXPECT_TRAP CAUSE_ILLEGAL_INSTRUCTION, read_ssp, PRV_S, after_read_ssp
    la   t5, read_ssp
    lwu  s9, 0(t5)
.align 2
read_ssp:
    csrr a0, CSR_SSP
    j    fail
after_read_ssp:
    CHECK_TRAPPED

    EXPECT_TRAP CAUSE_ILLEGAL_INSTRUCTION, swap_no_sse, PRV_S, after_swap_no_sse
    la   t5, swap_no_sse
    lwu  s9, 0(t5)
    li   a5, VA_RW
.align 2
swap_no_sse:
    ssamoswap.d a1, t2, (a5)
    j    fail
after_swap_no_sse:
    CHECK_TRAPPED

    # pte.xwr = 010 is reserved
    EXPECT_TRAP CAUSE_LOAD_PAGE_FAULT, load_reserved, PRV_S, after_load_reserved
    li   s9, VA_SS
    li   t1, VA_SS
load_reserved:
    ld   t2, 0(t1)
    j    fail
after_load_reserved:
    CHECK_TRAPPED

    li   a0, 0
    j    exit

fail:
    li   a0, 1
    j    exit

.align 2
trap_handler:
    csrr t5, mcause
    bne  t5, s10, fail
    # mtval of an illegal instruction may be the instruction or 0
    csrr t5, mtval
    beq  t5, s9, 1f
    li   t6, CAUSE_ILLEGAL_INSTRUCTION
    bne  s10, t6, fail
    bnez t5, fail
1:
    csrr t5, mepc
    bne  t5, s8, fail
    li   t5, MSTATUS_MPP
    csrc mstatus, t5
    slli t5, s6, 11
    csrs mstatus, t5
    li   s10, NO_TRAP
    csrw mepc, s11
    mret

exit:
    csrw satp, zero
    slli a0, a0, 1
    addi a0, a0, 1
    la   t0, tohost
    sd   a0, 0(t0)
self_loop: j self_loop

.data
.align 12
pgtb_l2:        .zero 4096
pgtb_l1:        .zero 4096
pgtb_l0_code:   .zero 4096
pgtb_l0_data:   .zero 4096
frame_ss:       .zero 4096
frame_ro:       .zero 4096
frame_rw:       .zero 4096
frame_xo:       .zero 4096
frame_ss_nd:    .zero 4096
frame_ss_x:     .zero 4096

.align 4; .global tohost;   tohost:   .dword 0;
.align 4; .global fromhost; fromhost: .dword 0;
