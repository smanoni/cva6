# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zicfiss shadow stack, Sv32
#-----------------------------------------------------------------------
# Test Description:
# In S-mode with Sv32 and menvcfg.SSE set:
#   1. SSPUSH and SSPOPCHK move ssp by 4, SSRDP reads it, loads read the
#      shadow stack page.
#   2. SSPOPCHK of a value other than the link register raises a
#      software-check exception (cause 18, tval 3).
#   3. Shadow stack accesses to a read-write page, and stores to a shadow
#      stack page, raise a store/AMO access fault.
#   4. SSAMOSWAP.W swaps a word of a shadow stack page.
#
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zicfiss, Sv32 and TvalEn.
#=======================================================================
#include "encoding.h"

.option arch, +zicfiss

#define CAUSE_SW_CHECK     18
#define SHADOW_STACK_FAULT 3
#define MENVCFG_SSE        0x8
#define CSR_SSP            0x011
#define NO_TRAP            -1
#define PRV_S              1

#define PTE_SS    (PTE_D | PTE_A | PTE_W | PTE_V)
#define PTE_RW    (PTE_D | PTE_A | PTE_W | PTE_R | PTE_V)
#define PTE_CODE  (PTE_D | PTE_A | PTE_X | PTE_W | PTE_R | PTE_V)

# VPN1 = 0x201: l0_data[n] maps VA_BASE + n * 4 KiB
#define VA_BASE   0x80400000
#define VA_SS     (VA_BASE + 0x1000)
#define VA_RW     (VA_BASE + 0x2000)

#define VAL_A 0x11223344
#define VAL_B 0x55667788

.macro PTE_OF sym, flags
  la   t0, \sym
  srli t0, t0, 12
  slli t0, t0, 10
  ori  t0, t0, \flags
.endm

.macro EXPECT_TRAP cause, epc, resume
  li   s10, \cause
  li   s9, 0
  la   s8, \epc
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

    # root[0x200]: 4 MiB identity megapage for the code and the data
    li   t0, ((0x80000000 >> 12) << 10) | PTE_CODE
    la   t1, pgtb_root
    li   t2, (0x200 * 4)
    add  t1, t1, t2
    sw   t0, 0(t1)
    PTE_OF pgtb_l0_data, PTE_V
    sw   t0, 4(t1)
    PTE_OF frame_ss, PTE_SS
    la   t1, pgtb_l0_data
    sw   t0, 4(t1)
    PTE_OF frame_rw, PTE_RW
    sw   t0, 8(t1)

    la   t0, pgtb_root
    srli t0, t0, 12
    li   t1, SATP32_MODE
    or   t0, t0, t1
    csrw satp, t0
    sfence.vma

    li   t0, MENVCFG_SSE
    csrs menvcfg, t0
    li   t0, (VA_SS + 4096)
    csrw CSR_SSP, t0
    li   t0, MSTATUS_MPP
    csrc mstatus, t0
    li   t0, (PRV_S << 11)
    csrs mstatus, t0
    la   t0, s_code
    csrw mepc, t0
    mret

s_code:
    # ---------------- 1. push, pop, read ---------------------------
    li   ra, VAL_A
    li   t0, VAL_B
    sspush ra
    sspush t0
    ssrdp a0
    li   t1, (VA_SS + 4096 - 8)
    bne  a0, t1, fail
    lw   t2, 0(t1)
    bne  t2, t0, fail
    lw   t2, 4(t1)
    bne  t2, ra, fail
    sspopchk t0
    sspopchk ra
    CHECK_SSP (VA_SS + 4096)

    # ---------------- 2. mismatch ----------------------------------
    sspush ra
    EXPECT_TRAP CAUSE_SW_CHECK, mismatch, after_mismatch
    li   s9, SHADOW_STACK_FAULT
mismatch:
    sspopchk t0
    j    fail
after_mismatch:
    CHECK_TRAPPED
    CHECK_SSP (VA_SS + 4096 - 4)
    sspopchk ra

    # ---------------- 3. access faults -----------------------------
    li   t0, (VA_RW + 4096)
    csrw CSR_SSP, t0
    EXPECT_TRAP CAUSE_STORE_ACCESS, push_rw, after_push_rw
    li   s9, (VA_RW + 4092)
push_rw:
    sspush ra
    j    fail
after_push_rw:
    CHECK_TRAPPED

    EXPECT_TRAP CAUSE_STORE_ACCESS, store_ss, after_store_ss
    li   s9, VA_SS
    li   t1, VA_SS
store_ss:
    sw   ra, 0(t1)
    j    fail
after_store_ss:
    CHECK_TRAPPED

    # ---------------- 4. SSAMOSWAP.W -------------------------------
    li   t1, VA_SS
    li   t2, VAL_B
    ssamoswap.w t3, t2, (t1)
    bnez t3, fail
    li   t2, VAL_A
    ssamoswap.w t3, t2, (t1)
    li   t4, VAL_B
    bne  t3, t4, fail

    li   a0, 0
    j    exit

fail:
    li   a0, 1
    j    exit

.align 2
trap_handler:
    csrr t5, mcause
    bne  t5, s10, fail
    csrr t5, mtval
    bne  t5, s9, fail
    csrr t5, mepc
    bne  t5, s8, fail
    li   t5, MSTATUS_MPP
    csrc mstatus, t5
    li   t5, (PRV_S << 11)
    csrs mstatus, t5
    li   s10, NO_TRAP
    csrw mepc, s11
    mret

exit:
    csrw satp, zero
    slli a0, a0, 1
    addi a0, a0, 1
    la   t0, tohost
    sw   a0, 0(t0)
    sw   zero, 4(t0)
self_loop: j self_loop

.data
.align 12
pgtb_root:      .zero 4096
pgtb_l0_data:   .zero 4096
frame_ss:       .zero 4096
frame_rw:       .zero 4096

.align 4; .global tohost;   tohost:   .dword 0;
.align 4; .global fromhost; fromhost: .dword 0;
