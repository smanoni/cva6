# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zicfiss shadow stack in U-mode and in the virtualized modes
#-----------------------------------------------------------------------
# Test Description:
#   1. U-mode: senvcfg.SSE activates the shadow stack instructions, which
#      access a user shadow stack page; without it ssp and SSAMOSWAP are
#      illegal and the instructions revert to Zimop/Zcmop.
#   2. VS-mode: henvcfg.SSE activates them, without it ssp and SSAMOSWAP
#      raise a virtual-instruction exception and pte.xwr = 010 is reserved
#      in the VS-stage page table; without menvcfg.SSE ssp is illegal.
#   3. VU-mode: henvcfg.SSE and senvcfg.SSE activate them, without
#      senvcfg.SSE ssp raises a virtual-instruction exception.
#   4. The G-stage has to give read and write permission to the shadow
#      stack accesses, SSPOPCHK included: else a store/AMO guest-page
#      fault is raised.
#
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zicfiss, the hypervisor extension, Sv39 and TvalEn.
#=======================================================================
#include "encoding.h"

.option arch, +zicfiss

#define ENVCFG_SSE        0x8
#define CSR_SSP           0x011
#define NO_TRAP           -1
#define PRV_U             0
#define PRV_S             1
#define PRV_M             3
#define CAUSE_VIRTUAL_INSTRUCTION 22
#define CAUSE_STORE_GUEST_PAGE_FAULT 23
#define MSTATUS_MPV_BIT   39
#define CAUSE_VIRTUAL_SUPERVISOR_ECALL 10

#define PTE_SS    (PTE_D | PTE_A | PTE_W | PTE_V)
#define PTE_USS   (PTE_D | PTE_A | PTE_U | PTE_W | PTE_V)
#define PTE_CODE  (PTE_D | PTE_A | PTE_X | PTE_W | PTE_R | PTE_V)
#define PTE_UCODE (PTE_D | PTE_A | PTE_U | PTE_X | PTE_W | PTE_R | PTE_V)
#define GPTE_RWX  (PTE_D | PTE_A | PTE_U | PTE_X | PTE_W | PTE_R | PTE_V)
#define GPTE_RO   (PTE_D | PTE_A | PTE_U | PTE_R | PTE_V)

# code at 0x8000_0000 is also mapped with U = 1 at 0x8020_0000
#define UALIAS    0x200000
#define VA_BASE   0x80400000
#define VA_SS     (VA_BASE + 0x1000)
#define VA_USS    (VA_BASE + 0x2000)
#define VA_GSS    (VA_BASE + 0x3000)
# guest physical alias of the memory, read-only in the G-stage
#define GPA_RO    0x40000000

#define VAL_A 0x1111222233334444
#define VAL_B 0x5555666677778888

.macro PTE_OF sym, flags
  la   t0, \sym
  srli t0, t0, 12
  slli t0, t0, 10
  ori  t0, t0, \flags
.endm

.macro FILL_L0 table, flags
  la   t1, \table
  li   t2, 0x80000000
  li   t3, 512
  li   t4, \flags
1:  srli t0, t2, 12
  slli t0, t0, 10
  or   t0, t0, t4
  sd   t0, 0(t1)
  addi t1, t1, 8
  li   t5, 4096
  add  t2, t2, t5
  addi t3, t3, -1
  bnez t3, 1b
.endm

/* The next trap must have cause \cause and be taken on \epc, with mtval
   s9 and mtval2 s5 (set by the caller after the macro), then go on at
   \resume in M-mode. The addresses are computed relative to the pc: in
   code running from the U alias, \off brings \resume back to the
   physical address M-mode runs from. */
.macro EXPECT_TRAP cause, epc, resume, off
  li   s10, \cause
  li   s9, 0
  li   s5, 0
  la   s8, \epc
  la   s11, \resume
  li   t5, \off
  sub  s11, s11, t5
.endm

.macro CHECK_TRAPPED
  li   t5, NO_TRAP
  bne  s10, t5, fail
.endm

/* M-mode: continue at \label (plus \off) in mode \prv, virtualized if \v */
.macro ENTER prv, v, label, off
  li   t5, MSTATUS_MPP
  csrc mstatus, t5
  li   t5, (\prv << 11)
  csrs mstatus, t5
  li   t5, 1
  slli t5, t5, MSTATUS_MPV_BIT
  csrc mstatus, t5
  .if \v
  csrs mstatus, t5
  .endif
  la   t5, \label
  li   t6, \off
  add  t5, t5, t6
  csrw mepc, t5
  mret
.endm

/* back to M-mode through an ecall: \cause is the ecall cause */
.macro BACK_TO_M cause, off
  EXPECT_TRAP \cause, 98f, 99f, \off
98:
  ecall
99:
  CHECK_TRAPPED
.endm

.text
.global _start
_start:
    la   t0, trap_handler
    csrw mtvec, t0
    csrw medeleg, zero
    csrw hedeleg, zero
    li   s10, NO_TRAP
    li   t0, -1
    csrw pmpaddr0, t0
    li   t0, 0x1f
    csrw pmpcfg0, t0

    # ---------------- page tables: satp and vsatp ------------------
    PTE_OF pgtb_l1, PTE_V
    la   t1, pgtb_l2
    sd   t0, (2 * 8)(t1)
    PTE_OF pgtb_l0_code, PTE_V
    la   t1, pgtb_l1
    sd   t0, 0(t1)
    PTE_OF pgtb_l0_ucode, PTE_V
    la   t1, pgtb_l1
    sd   t0, 8(t1)
    PTE_OF pgtb_l0_data, PTE_V
    la   t1, pgtb_l1
    sd   t0, (2 * 8)(t1)
    FILL_L0 pgtb_l0_code, PTE_CODE
    FILL_L0 pgtb_l0_ucode, PTE_UCODE
    PTE_OF frame_ss, PTE_SS
    la   t1, pgtb_l0_data
    sd   t0, 8(t1)
    PTE_OF frame_uss, PTE_USS
    la   t1, pgtb_l0_data
    sd   t0, 16(t1)
    # VA_GSS -> GPA_RO alias of frame_gss
    PTE_OF frame_gss, PTE_SS
    li   t2, (((0x80000000 - GPA_RO) >> 12) << 10)
    sub  t0, t0, t2
    la   t1, pgtb_l0_data
    sd   t0, 24(t1)

    # ---------------- G-stage: 1 GiB pages, Sv39x4 -----------------
    li   t0, ((0x80000000 >> 12) << 10) | GPTE_RWX
    la   t1, pgtb_g
    sd   t0, (2 * 8)(t1)
    li   t0, ((0x80000000 >> 12) << 10) | GPTE_RO
    sd   t0, (1 * 8)(t1)

    la   t0, pgtb_l2
    srli t0, t0, 12
    li   t1, SATP_MODE_SV39
    slli t1, t1, 60
    or   t0, t0, t1
    csrw satp, t0
    csrw vsatp, t0
    csrw hgatp, zero
    sfence.vma
    hfence.gvma
    hfence.vvma

    li   t0, ENVCFG_SSE
    csrs menvcfg, t0

    # ---------------- 1. U-mode ------------------------------------
    li   t0, ENVCFG_SSE
    csrs senvcfg, t0
    li   t0, (VA_USS + 4096)
    csrw CSR_SSP, t0
    ENTER PRV_U, 0, u_code, UALIAS
u_code:
    li   ra, VAL_A
    sspush ra
    ssrdp a0
    li   t1, (VA_USS + 4088)
    bne  a0, t1, fail_u
    csrr a1, CSR_SSP
    bne  a1, t1, fail_u
    sspopchk ra
    BACK_TO_M CAUSE_USER_ECALL, UALIAS

    li   t0, ENVCFG_SSE
    csrc senvcfg, t0
    ENTER PRV_U, 0, u_code_2, UALIAS
u_code_2:
    sspush ra
    ssrdp a0
    bnez a0, fail_u
    EXPECT_TRAP CAUSE_ILLEGAL_INSTRUCTION, u_ssp, after_u_ssp, UALIAS
u_ssp:
    csrr a1, CSR_SSP
    j    fail_u
after_u_ssp:
    CHECK_TRAPPED
    li   t1, (VA_USS + 4096)
    csrr a1, CSR_SSP
    bne  a1, t1, fail
    ENTER PRV_U, 0, u_code_3, UALIAS
u_code_3:
    EXPECT_TRAP CAUSE_ILLEGAL_INSTRUCTION, u_swap, after_u_swap, UALIAS
    li   a5, VA_USS
u_swap:
    ssamoswap.d a1, ra, (a5)
    j    fail_u
after_u_swap:
    CHECK_TRAPPED

    # ---------------- 2. VS-mode -----------------------------------
    li   t0, ENVCFG_SSE
    csrs henvcfg, t0
    li   t0, (VA_SS + 4096)
    csrw CSR_SSP, t0
    ENTER PRV_S, 1, vs_code, 0
vs_code:
    li   ra, VAL_A
    li   t0, VAL_B
    sspush ra
    sspush t0
    li   t1, VA_SS
    li   t2, VAL_A
    ssamoswap.d t3, t2, (t1)
    csrr a1, CSR_SSP
    li   t1, (VA_SS + 4080)
    bne  a1, t1, fail
    sspopchk t0
    sspopchk ra
    BACK_TO_M CAUSE_VIRTUAL_SUPERVISOR_ECALL, 0

    li   t0, ENVCFG_SSE
    csrc henvcfg, t0
    ENTER PRV_S, 1, vs_code_2, 0
vs_code_2:
    sspush ra
    ssrdp a0
    bnez a0, fail
    EXPECT_TRAP CAUSE_VIRTUAL_INSTRUCTION, vs_ssp, after_vs_ssp, 0
vs_ssp:
    csrr a1, CSR_SSP
    j    fail
after_vs_ssp:
    CHECK_TRAPPED
    ENTER PRV_S, 1, vs_code_3, 0
vs_code_3:
    EXPECT_TRAP CAUSE_VIRTUAL_INSTRUCTION, vs_swap, after_vs_swap, 0
    li   a5, VA_SS
vs_swap:
    ssamoswap.d a1, ra, (a5)
    j    fail
after_vs_swap:
    CHECK_TRAPPED
    # the VS-stage xwr = 010 encoding is reserved
    ENTER PRV_S, 1, vs_code_4, 0
vs_code_4:
    EXPECT_TRAP CAUSE_LOAD_PAGE_FAULT, vs_load, after_vs_load, 0
    li   s9, VA_SS
    li   a5, VA_SS
vs_load:
    ld   a1, 0(a5)
    j    fail
after_vs_load:
    CHECK_TRAPPED
    # henvcfg.SSE is read-only zero without menvcfg.SSE, ssp is illegal
    li   t0, ENVCFG_SSE
    csrs henvcfg, t0
    csrc menvcfg, t0
    csrr t1, henvcfg
    and  t1, t1, t0
    bnez t1, fail
    ENTER PRV_S, 1, vs_code_5, 0
vs_code_5:
    EXPECT_TRAP CAUSE_ILLEGAL_INSTRUCTION, vs_ssp_2, after_vs_ssp_2, 0
vs_ssp_2:
    csrr a1, CSR_SSP
    j    fail
after_vs_ssp_2:
    CHECK_TRAPPED
    # henvcfg.SSE is unspecified once writable again
    li   t0, ENVCFG_SSE
    csrs menvcfg, t0
    csrs henvcfg, t0

    # ---------------- 3. VU-mode -----------------------------------
    li   t0, ENVCFG_SSE
    csrs senvcfg, t0
    li   t0, (VA_USS + 4096)
    csrw CSR_SSP, t0
    ENTER PRV_U, 1, vu_code, UALIAS
vu_code:
    li   ra, VAL_A
    sspush ra
    ssrdp a0
    li   t1, (VA_USS + 4088)
    bne  a0, t1, fail_u
    sspopchk ra
    BACK_TO_M CAUSE_USER_ECALL, UALIAS

    li   t0, ENVCFG_SSE
    csrc senvcfg, t0
    ENTER PRV_U, 1, vu_code_2, UALIAS
vu_code_2:
    ssrdp a0
    bnez a0, fail_u
    EXPECT_TRAP CAUSE_VIRTUAL_INSTRUCTION, vu_ssp, after_vu_ssp, UALIAS
vu_ssp:
    csrr a1, CSR_SSP
    j    fail_u
after_vu_ssp:
    CHECK_TRAPPED

    # ---------------- 4. G-stage -----------------------------------
    la   t0, pgtb_g
    srli t0, t0, 12
    li   t1, SATP_MODE_SV39
    slli t1, t1, 60
    or   t0, t0, t1
    csrw hgatp, t0
    hfence.gvma
    li   t0, (VA_GSS + 4096)
    csrw CSR_SSP, t0
    ENTER PRV_S, 1, vs_code_6, 0
vs_code_6:
    # loads only need the read permission of the G-stage
    li   a5, VA_GSS
    ld   a1, 0(a5)
    EXPECT_TRAP CAUSE_STORE_GUEST_PAGE_FAULT, vs_push_g, after_vs_push_g, 0
    li   s9, (VA_GSS + 4088)
    la   s5, frame_gss + 4088 - (0x80000000 - GPA_RO)
    srli s5, s5, 2
vs_push_g:
    sspush ra
    j    fail
after_vs_push_g:
    CHECK_TRAPPED
    li   t0, (VA_GSS + 4088)
    csrw CSR_SSP, t0
    ENTER PRV_S, 1, vs_code_7, 0
vs_code_7:
    EXPECT_TRAP CAUSE_STORE_GUEST_PAGE_FAULT, vs_pop_g, after_vs_pop_g, 0
    li   s9, (VA_GSS + 4088)
    la   s5, frame_gss + 4088 - (0x80000000 - GPA_RO)
    srli s5, s5, 2
vs_pop_g:
    sspopchk ra
    j    fail
after_vs_pop_g:
    CHECK_TRAPPED

    li   a0, 0
    j    exit

fail_u:
fail:
    li   a0, 1
    j    exit

.align 2
trap_handler:
    csrr t5, mcause
    bne  t5, s10, fail
    # mtval of an illegal or virtual instruction may be the instruction or 0
    csrr t5, mtval
    li   t6, CAUSE_ILLEGAL_INSTRUCTION
    beq  s10, t6, 1f
    li   t6, CAUSE_VIRTUAL_INSTRUCTION
    beq  s10, t6, 1f
    bne  t5, s9, fail
1:
    csrr t5, mtval2
    bne  t5, s5, fail
    csrr t5, mepc
    bne  t5, s8, fail
    li   t5, MSTATUS_MPP
    csrs mstatus, t5
    li   t5, 1
    slli t5, t5, MSTATUS_MPV_BIT
    csrc mstatus, t5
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
.align 14
pgtb_g:         .zero 16384
pgtb_l2:        .zero 4096
pgtb_l1:        .zero 4096
pgtb_l0_code:   .zero 4096
pgtb_l0_ucode:  .zero 4096
pgtb_l0_data:   .zero 4096
frame_ss:       .zero 4096
frame_uss:      .zero 4096
frame_gss:      .zero 4096

.align 4; .global tohost;   tohost:   .dword 0;
.align 4; .global fromhost; fromhost: .dword 0;
