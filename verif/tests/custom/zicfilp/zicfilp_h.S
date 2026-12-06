# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zicfilp landing pads in VS-mode and VU-mode
#-----------------------------------------------------------------------
# Test Description:
#   1. henvcfg.LPE enables the landing pads in VS-mode, whatever
#      menvcfg.LPE: a jump to an instruction that is not an LPAD raises a
#      software-check exception (cause 18, tval 2) with MPELP set, MPP = S
#      and MPV = 1.
#   2. senvcfg.LPE enables them in VU-mode.
#   3. With medeleg[18] and hedeleg[18] the exception is taken in VS-mode,
#      with SPELP set in vsstatus.
#   4. SRET in VS-mode restores ELP from vsstatus.SPELP; SRET from HS-mode
#      to VS-mode restores it from mstatus.SPELP when henvcfg.LPE is set.
#   5. MRET to VS-mode does not restore ELP when henvcfg.LPE is clear.
#
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zicfilp, the hypervisor extension and TvalEn.
#=======================================================================
#include "encoding.h"

.option arch, +zicfilp

#define CAUSE_SW_CHECK    18
#define LANDING_PAD_FAULT 2
#define ENVCFG_LPE        0x4
#define SSTATUS_SPELP     0x00800000
#define MSTATUS_MPELP_BIT 41
#define MSTATUS_MPV_BIT   39
#define HSTATUS_SPV       0x80
#define NO_TRAP           -1
#define PRV_U             0
#define PRV_S             1
#define CAUSE_VIRTUAL_SUPERVISOR_ECALL 10

#define SET_MPELP   li t5, 1; slli t5, t5, MSTATUS_MPELP_BIT; csrs mstatus, t5
#define CLEAR_MPELP li t5, 1; slli t5, t5, MSTATUS_MPELP_BIT; csrc mstatus, t5

/* The next trap must have cause \cause and tval \tval, be taken on \epc
   from mode \prv (virtualized) with xPELP \pelp, and return to \resume. */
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

/* M-mode: continue at \label in mode \prv with V = 1 */
.macro ENTER_V prv, label
  li   t5, MSTATUS_MPP
  csrc mstatus, t5
  li   t5, (\prv << 11)
  csrs mstatus, t5
  li   t5, 1
  slli t5, t5, MSTATUS_MPV_BIT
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
    la   t0, hs_handler
    csrw stvec, t0
    la   t0, vs_handler
    csrw vstvec, t0
    csrw medeleg, zero
    csrw hedeleg, zero
    csrw mideleg, zero
    csrw satp, zero
    csrw vsatp, zero
    csrw hgatp, zero
    li   s10, NO_TRAP
    li   t0, -1
    csrw pmpaddr0, t0
    li   t0, 0x1f
    csrw pmpcfg0, t0

    # ---------------- 1. VS-mode, henvcfg.LPE ----------------------
    li   t0, ENVCFG_LPE
    csrs henvcfg, t0
    csrr t1, henvcfg
    and  t1, t1, t0
    beqz t1, fail

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, vs_not_lp_1, 1, PRV_S, after_1
    ENTER_V PRV_S, vs_code_1
vs_code_1:
    la   t1, vs_lp_1
    jalr t1
    j    fail
.align 2
vs_lp_1:
    lpad 0
    la   t1, vs_not_lp_1
    jalr t1
    j    fail
.align 2
vs_not_lp_1:
    nop
    j    fail
after_1:
    CHECK_TRAPPED

    # henvcfg.LPE clear, menvcfg.LPE set: no check in VS-mode
    li   t0, ENVCFG_LPE
    csrc henvcfg, t0
    csrs menvcfg, t0
    EXPECT_TRAP CAUSE_VIRTUAL_SUPERVISOR_ECALL, 0, vs_ecall_2, 0, PRV_S, after_2
    ENTER_V PRV_S, vs_code_2
vs_code_2:
    la   t1, vs_not_lp_2
    jalr t1
    j    fail
.align 2
vs_not_lp_2:
    nop
vs_ecall_2:
    ecall
after_2:
    CHECK_TRAPPED

    # MRET to VS-mode with henvcfg.LPE clear does not restore ELP
    EXPECT_TRAP CAUSE_VIRTUAL_SUPERVISOR_ECALL, 0, vs_ecall_3, 0, PRV_S, after_3
    li   t5, MSTATUS_MPP
    csrc mstatus, t5
    li   t5, (PRV_S << 11)
    csrs mstatus, t5
    li   t5, 1
    slli t5, t5, MSTATUS_MPV_BIT
    csrs mstatus, t5
    SET_MPELP
    la   t5, vs_not_lp_3
    csrw mepc, t5
    mret
.align 2
vs_not_lp_3:
    nop
vs_ecall_3:
    ecall
after_3:
    CHECK_TRAPPED

    # ---------------- 2. VU-mode, senvcfg.LPE ----------------------
    li   t0, ENVCFG_LPE
    csrs senvcfg, t0
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, vu_not_lp_4, 1, PRV_U, after_4
    ENTER_V PRV_U, vu_code_4
vu_code_4:
    la   t1, vu_not_lp_4
    jalr t1
    j    fail
.align 2
vu_not_lp_4:
    nop
    j    fail
after_4:
    CHECK_TRAPPED
    li   t0, ENVCFG_LPE
    csrc senvcfg, t0

    # ---------------- 3. delegation to VS-mode ---------------------
    li   t0, ENVCFG_LPE
    csrs henvcfg, t0
    li   t0, (1 << CAUSE_SW_CHECK)
    csrs medeleg, t0
    csrs hedeleg, t0

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, vs_not_lp_5, 1, PRV_S, vs_after_5
    ENTER_V PRV_S, vs_code_5
vs_code_5:
    la   t1, vs_not_lp_5
    jalr t1
    j    fail
.align 2
vs_not_lp_5:
    nop
    j    fail
vs_after_5:
    CHECK_TRAPPED

    # ---------------- 4. SRET in VS-mode restores ELP ---------------
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, vs_not_lp_6, 1, PRV_S, vs_after_6
    li   t5, SSTATUS_SPP
    csrs sstatus, t5
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    la   t5, vs_not_lp_6
    csrw sepc, t5
    sret
.align 2
vs_not_lp_6:
    nop
    j    fail
vs_after_6:
    CHECK_TRAPPED
    EXPECT_TRAP CAUSE_VIRTUAL_SUPERVISOR_ECALL, 0, vs_ecall_7, 0, PRV_S, after_7
vs_ecall_7:
    ecall
after_7:
    CHECK_TRAPPED

    # SRET from HS-mode to VS-mode restores ELP from mstatus.SPELP. With
    # medeleg[18] only, the exception is taken in HS-mode.
    li   t0, (1 << CAUSE_SW_CHECK)
    csrc hedeleg, t0
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, vs_not_lp_9, 1, PRV_S, hs_after_9
    li   t5, MSTATUS_MPP
    csrc mstatus, t5
    li   t5, (PRV_S << 11)
    csrs mstatus, t5
    la   t5, hs_sret_9
    csrw mepc, t5
    mret
hs_sret_9:
    li   t5, HSTATUS_SPV
    csrs hstatus, t5
    li   t5, SSTATUS_SPP
    csrs sstatus, t5
    li   t5, SSTATUS_SPELP
    csrs sstatus, t5
    la   t5, vs_not_lp_9
    csrw sepc, t5
    sret
.align 2
vs_not_lp_9:
    nop
    j    fail
hs_after_9:
    CHECK_TRAPPED

    li   a0, 0
    j    exit

fail:
    li   a0, 1
    j    exit

# M-mode: checks the trap, returns in M-mode
.align 2
m_handler:
    csrr t5, mcause
    bne  t5, s10, fail
    csrr t5, mtval
    bne  t5, s9, fail
    csrr t5, mepc
    bne  t5, s8, fail
    csrr t5, mstatus
    srli t5, t5, MSTATUS_MPELP_BIT
    andi t5, t5, 1
    bne  t5, s7, fail
    csrr t5, mstatus
    srli t5, t5, 11
    andi t5, t5, 3
    bne  t5, s6, fail
    # the traps of this test are taken from virtualized modes, except the
    # ecall of HS-mode
    csrr t5, mstatus
    srli t5, t5, MSTATUS_MPV_BIT
    andi t5, t5, 1
    li   t4, CAUSE_SUPERVISOR_ECALL
    beq  s10, t4, 1f
    beqz t5, fail
1:
    CLEAR_MPELP
    li   t5, 1
    slli t5, t5, MSTATUS_MPV_BIT
    csrc mstatus, t5
    li   t5, MSTATUS_MPP
    csrs mstatus, t5
    li   s10, NO_TRAP
    csrw mepc, s11
    mret

# HS-mode: SRET from HS to VS took the delegated exception to HS
.align 2
hs_handler:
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
    # back to M-mode through an ecall, which M-mode checks in turn
    li   s10, CAUSE_SUPERVISOR_ECALL
    li   s9, 0
    la   s8, hs_ecall
    li   s7, 0
    li   s6, PRV_S
hs_ecall:
    ecall

# VS-mode: checks the trap, returns in VS-mode
.align 2
vs_handler:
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

.data
.align 4; .global tohost;   tohost:   .dword 0;
.align 4; .global fromhost; fromhost: .dword 0;
