# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zicfilp landing pads in S-mode and U-mode
#-----------------------------------------------------------------------
# Test Description:
#   1. menvcfg.LPE enables the landing pads in S-mode: a jump to an
#      instruction that is not an LPAD raises a software-check exception
#      (cause 18, tval 2) in M-mode with MPELP set and MPP = S.
#   2. senvcfg.LPE enables them in U-mode in the same way.
#   3. With medeleg[18] the exception is taken in S-mode, with SPELP set
#      in sstatus.
#   4. SRET and MRET restore ELP from SPELP and MPELP only when the
#      landing pads are enabled in the mode they return to. SRET clears
#      SPELP, MRET to S-mode or U-mode leaves it.
#   5. An instruction access fault at the target of the jump has priority
#      over the landing pad check: ELP is saved in MPELP.
#
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zicfilp, S-mode, U-mode, TvalEn and 2 PMP entries with NAPOT.
#=======================================================================
#include "encoding.h"

.option arch, +zicfilp

#define CAUSE_SW_CHECK    18
#define LANDING_PAD_FAULT 2
#define MENVCFG_LPE       0x4
#define SSTATUS_SPELP     0x00800000
#define NO_TRAP           -1
#define PRV_U             0
#define PRV_S             1

#if __riscv_xlen == 64
#define READ_MPELP(reg)  csrr reg, mstatus; srli reg, reg, 41; andi reg, reg, 1
#define SET_MPELP        li t5, 1; slli t5, t5, 41; csrs mstatus, t5
#define CLEAR_MPELP      li t5, 1; slli t5, t5, 41; csrc mstatus, t5
#else
#define READ_MPELP(reg)  csrr reg, mstatush; srli reg, reg, 9; andi reg, reg, 1
#define SET_MPELP        li t5, 0x200; csrs mstatush, t5
#define CLEAR_MPELP      li t5, 0x200; csrc mstatush, t5
#endif

/* The next trap must have cause \cause and tval \tval, be taken on \epc
   from mode \prv with xPELP \pelp, and return to \resume. */
.macro EXPECT_TRAP cause, tval, epc, pelp, prv, resume
  li   s10, \cause
  li   s9, \tval
  la   s8, \epc
  li   s7, \pelp
  li   s6, \prv
  la   s11, \resume
.endm

.macro CHECK_TRAPPED
  li   t5, NO_TRAP
  bne  s10, t5, fail
.endm

/* M-mode: continue at \label in mode \prv (MPELP cleared) */
.macro ENTER prv, label
  li   t5, MSTATUS_MPP
  csrc mstatus, t5
  li   t5, (\prv << 11)
  csrs mstatus, t5
  CLEAR_MPELP
  la   t5, \label
  csrw mepc, t5
  mret
.endm

.text
.global _start
_start:
    la   t0, m_handler
    csrw mtvec, t0
    la   t0, s_handler
    csrw stvec, t0
    csrw medeleg, zero
    csrw mideleg, zero
    csrw satp, zero
    li   s10, NO_TRAP

    # PMP: entry 0 makes noexec_page readable only, entry 1 opens the rest
    la   t0, noexec_page
    srli t0, t0, 2
    ori  t0, t0, 0x1ff
    csrw pmpaddr0, t0
    li   t0, -1
    csrw pmpaddr1, t0
    li   t0, (0x1f << 8) | 0x19
    csrw pmpcfg0, t0

    # ---------------- 1. S-mode, menvcfg.LPE -----------------------
    li   t0, MENVCFG_LPE
    csrs menvcfg, t0
    csrr t1, menvcfg
    and  t1, t1, t0
    beqz t1, fail

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, s_not_lp_1, 1, PRV_S, after_1
    ENTER PRV_S, s_code_1
s_code_1:
    la   t1, s_lp_1
    jalr t1
    j    fail
.align 2
s_lp_1:
    lpad 0
    la   t1, s_not_lp_1
    jalr t1
    j    fail
.align 2
s_not_lp_1:
    nop
    j    fail
after_1:
    CHECK_TRAPPED

    # menvcfg.LPE clear: no check in S-mode
    li   t0, MENVCFG_LPE
    csrc menvcfg, t0
    EXPECT_TRAP CAUSE_SUPERVISOR_ECALL, 0, s_ecall_2, 0, PRV_S, after_2
    ENTER PRV_S, s_code_2
s_code_2:
    la   t1, s_not_lp_2
    jalr t1
    j    fail
.align 2
s_not_lp_2:
    nop
s_ecall_2:
    ecall
after_2:
    CHECK_TRAPPED

    # ---------------- 2. U-mode, senvcfg.LPE -----------------------
    li   t0, MENVCFG_LPE
    csrs senvcfg, t0
    csrr t1, senvcfg
    and  t1, t1, t0
    beqz t1, fail

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, u_not_lp_3, 1, PRV_U, after_3
    ENTER PRV_U, u_code_3
u_code_3:
    la   t1, u_lp_3
    jalr t1
    j    fail
.align 2
u_lp_3:
    lpad 0
    la   t1, u_not_lp_3
    jalr t1
    j    fail
.align 2
u_not_lp_3:
    nop
    j    fail
after_3:
    CHECK_TRAPPED

    # MRET to U-mode restores ELP from MPELP
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, u_not_lp_4, 1, PRV_U, after_4
    li   t5, MSTATUS_MPP
    csrc mstatus, t5
    SET_MPELP
    la   t5, u_not_lp_4
    csrw mepc, t5
    mret
.align 2
u_not_lp_4:
    nop
    j    fail
after_4:
    CHECK_TRAPPED

    # senvcfg.LPE clear: no check in U-mode and MRET does not restore ELP
    li   t0, MENVCFG_LPE
    csrc senvcfg, t0
    EXPECT_TRAP CAUSE_USER_ECALL, 0, u_ecall_5, 0, PRV_U, after_5
    li   t5, MSTATUS_MPP
    csrc mstatus, t5
    SET_MPELP
    la   t5, u_code_5
    csrw mepc, t5
    mret
u_code_5:
    la   t1, u_not_lp_5
    jalr t1
    j    fail
.align 2
u_not_lp_5:
    nop
u_ecall_5:
    ecall
after_5:
    CHECK_TRAPPED

    # ---------------- 3. delegation to S-mode ----------------------
    li   t0, MENVCFG_LPE
    csrs menvcfg, t0
    li   t0, (1 << CAUSE_SW_CHECK)
    csrs medeleg, t0

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, s_not_lp_6, 1, PRV_S, s_after_6
    ENTER PRV_S, s_code_6
s_code_6:
    la   t1, s_not_lp_6
    jalr t1
    j    fail
.align 2
s_not_lp_6:
    nop
    j    fail
s_after_6:
    CHECK_TRAPPED

    # ---------------- 4. SRET restores ELP -------------------------
    # S-mode with menvcfg.LPE: the target of the SRET is not an LPAD
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, s_not_lp_7, 1, PRV_S, s_after_7
    li   t5, SSTATUS_SPP
    csrs sstatus, t5
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    la   t5, s_not_lp_7
    csrw sepc, t5
    sret
.align 2
s_not_lp_7:
    nop
    j    fail
s_after_7:
    CHECK_TRAPPED

    # the target of the SRET is an LPAD
    li   t5, SSTATUS_SPP
    csrs sstatus, t5
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    la   t5, s_lp_8
    csrw sepc, t5
    sret
.align 2
s_lp_8:
    lpad 0
    csrr t1, sstatus
    li   t5, SSTATUS_SPELP
    and  t1, t1, t5
    bnez t1, fail

    # SRET to U-mode with senvcfg.LPE clear does not restore ELP
    EXPECT_TRAP CAUSE_USER_ECALL, 0, u_ecall_9, 0, PRV_U, after_9
    li   t5, SSTATUS_SPP
    csrc sstatus, t5
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    la   t5, u_not_lp_9
    csrw sepc, t5
    sret
.align 2
u_not_lp_9:
    nop
u_ecall_9:
    ecall
after_9:
    CHECK_TRAPPED
    csrw medeleg, zero

    # SRET to U-mode clears SPELP; the U-mode ECALL, taken in M-mode,
    # leaves it as the SRET did
    EXPECT_TRAP CAUSE_USER_ECALL, 0, u_ecall_11, 0, PRV_U, after_11
    ENTER PRV_S, s_code_11
s_code_11:
    li   t5, SSTATUS_SPP
    csrc sstatus, t5
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    la   t5, u_ecall_11
    csrw sepc, t5
    sret
u_ecall_11:
    ecall
after_11:
    CHECK_TRAPPED
    csrr t1, sstatus
    li   t5, SSTATUS_SPELP
    and  t1, t1, t5
    bnez t1, fail

    # MRET to S-mode and to U-mode leaves SPELP
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    EXPECT_TRAP CAUSE_SUPERVISOR_ECALL, 0, s_ecall_12, 0, PRV_S, after_12
    ENTER PRV_S, s_code_12
s_code_12:
    csrr t1, sstatus
    li   t5, SSTATUS_SPELP
    and  t1, t1, t5
    beqz t1, fail
s_ecall_12:
    ecall
after_12:
    CHECK_TRAPPED
    EXPECT_TRAP CAUSE_USER_ECALL, 0, u_ecall_13, 0, PRV_U, after_13
    ENTER PRV_U, u_ecall_13
u_ecall_13:
    ecall
after_13:
    CHECK_TRAPPED
    csrr t1, sstatus
    li   t5, SSTATUS_SPELP
    and  t1, t1, t5
    beqz t1, fail
    csrc sstatus, t5

    # ---------------- 5. instruction access fault first ------------
    EXPECT_TRAP CAUSE_FETCH_ACCESS, 0, noexec_page, 1, PRV_S, after_10
    la   s9, noexec_page
    ENTER PRV_S, s_code_10
s_code_10:
    la   t1, noexec_page
    jalr t1
    j    fail
after_10:
    CHECK_TRAPPED

    li   a0, 0
    j    exit

fail:
    li   a0, 1
    j    exit

.align 2
m_handler:
    csrr t5, mcause
    bne  t5, s10, fail
    csrr t5, mtval
    bne  t5, s9, fail
    csrr t5, mepc
    bne  t5, s8, fail
    READ_MPELP(t5)
    bne  t5, s7, fail
    csrr t5, mstatus
    srli t5, t5, 11
    andi t5, t5, 3
    bne  t5, s6, fail
    CLEAR_MPELP
    li   t5, MSTATUS_MPP
    csrs mstatus, t5
    li   s10, NO_TRAP
    csrw mepc, s11
    mret

.align 2
s_handler:
    csrr t5, scause
    bne  t5, s10, fail
    csrr t5, stval
    bne  t5, s9, fail
    csrr t5, sepc
    bne  t5, s8, fail
    csrr t5, sstatus
    srli t5, t5, 23
    andi t5, t5, 1
    bne  t5, s7, fail
    li   t5, SSTATUS_SPELP
    csrc sstatus, t5
    li   t5, SSTATUS_SPP
    csrs sstatus, t5
    li   s10, NO_TRAP
    csrw sepc, s11
    sret

exit:
    slli a0, a0, 1
    addi a0, a0, 1
    la   t0, tohost
    sw   a0, 0(t0)
    sw   zero, 4(t0)
self_loop: j self_loop

.align 12
noexec_page:
    lpad 0
    j    fail
.align 12

.data
.align 4; .global tohost;   tohost:   .dword 0;
.align 4; .global fromhost; fromhost: .dword 0;
