# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zicfilp landing pads in M-mode
#-----------------------------------------------------------------------
# Test Description:
# With mseccfg.MLPE set:
#   1. JALR, C.JR and C.JALR to an LPAD complete; to another
#      instruction they raise a software-check exception (cause 18) with
#      mtval 2 on the target, and mstatus.MPELP holds the ELP.
#   2. A jump through x1, x5 (return) or x7 (software guarded) needs no
#      LPAD, and a JAL never does.
#   3. The label of the LPAD has to match x7[31:12], unless it is 0.
#   4. An LPAD that is not 4-byte aligned faults.
#   5. ECALL, EBREAK and an illegal instruction at the target raise the
#      software-check exception instead of their own.
#   6. An LPAD reached without an indirect jump executes as a no-op.
#   7. MRET restores ELP from MPELP and clears MPELP.
#   8. A loop of indirect calls to labelled functions and returns, for
#      the jumps and landing pads to retire in every pairing of the
#      commit ports.
# With mseccfg.MLPE clear, nothing is checked and MRET does not restore
# ELP.
#
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zicfilp and TvalEn.
#=======================================================================
#include "encoding.h"

.option arch, +zicfilp

#define CAUSE_SW_CHECK   18
#define LANDING_PAD_FAULT 2
#define MSECCFG_MLPE     0x400
#define NO_TRAP          -1

/* MRET back to M-mode: a previous MRET left MPP at U */
#define MPP_M            li t5, MSTATUS_MPP; csrs mstatus, t5

#if __riscv_xlen == 64
#define READ_MPELP(reg)  csrr reg, mstatus; srli reg, reg, 41; andi reg, reg, 1
#define SET_MPELP        li t5, 1; slli t5, t5, 41; csrs mstatus, t5
#define CLEAR_MPELP      li t5, 1; slli t5, t5, 41; csrc mstatus, t5
#else
#define READ_MPELP(reg)  csrr reg, mstatush; srli reg, reg, 9; andi reg, reg, 1
#define SET_MPELP        li t5, 0x200; csrs mstatush, t5
#define CLEAR_MPELP      li t5, 0x200; csrc mstatush, t5
#endif

/* The next trap must have cause \cause and mtval \tval, be taken on \epc
   with MPELP \pelp, and return to \resume. */
.macro EXPECT_TRAP cause, tval, epc, pelp, resume
  li   s10, \cause
  li   s9, \tval
  la   s8, \epc
  li   s7, \pelp
  la   s11, \resume
.endm

/* The trap expected by EXPECT_TRAP must have been taken */
.macro CHECK_TRAPPED
  li   t5, NO_TRAP
  bne  s10, t5, fail
.endm

.text
.global _start
_start:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s10, NO_TRAP

    li   t0, MSECCFG_MLPE
    csrs 0x747, t0
    csrr t1, 0x747
    and  t1, t1, t0
    beqz t1, fail

    # ---------------- 1. indirect jumps ----------------------------
    la   t1, lp_ok_1
    jalr t1
    j    fail
.align 2
lp_ok_1:
    lpad 0

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, not_lp_1, 1, after_1
    la   t1, not_lp_1
    jalr ra, 0(t1)
    j    fail
.align 2
not_lp_1:
    addi a0, a0, 1
    j    fail
after_1:
    CHECK_TRAPPED

    # C.JR and C.JALR
.option push
.option rvc
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, not_lp_2, 1, after_2
    la   a2, not_lp_2
    c.jr a2
    j    fail
.align 2
not_lp_2:
    nop
    j    fail
after_2:
    CHECK_TRAPPED

    la   a2, lp_ok_2
    c.jalr a2
    j    fail
.align 2
lp_ok_2:
    lpad 0

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, not_lp_3, 1, after_3
    la   a2, not_lp_3
    c.jalr a2
    j    fail
.align 2
not_lp_3:
    c.nop
    j    fail
after_3:
    CHECK_TRAPPED
.option pop

    # ---------------- 2. no landing pad needed ---------------------
    la   ra, no_lp_ra
    jalr x0, 0(ra)
    j    fail
no_lp_ra:
    la   t0, no_lp_t0
    jalr x0, 0(t0)
    j    fail
no_lp_t0:
    la   t2, no_lp_t2
    jalr x0, 0(t2)
    j    fail
no_lp_t2:
    jal  ra, no_lp_jal
    j    fail
no_lp_jal:

    # ---------------- 3. labels ------------------------------------
    li   t2, 0x12345000
    la   t1, lp_label_ok
    jalr t1
    j    fail
.align 2
lp_label_ok:
    lpad 0x12345

    # a zero label matches any x7
    li   t2, 0x7654321f
    la   t1, lp_label_zero
    jalr t1
    j    fail
.align 2
lp_label_zero:
    lpad 0

    # only x7[31:12] is compared
    li   t2, 0x12345fff
    la   t1, lp_label_low
    jalr t1
    j    fail
.align 2
lp_label_low:
    lpad 0x12345

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, lp_label_bad, 1, after_label
    li   t2, 0x12346000
    la   t1, lp_label_bad
    jalr t1
    j    fail
.align 2
lp_label_bad:
    lpad 0x12345
    j    fail
after_label:
    CHECK_TRAPPED

    # ---------------- 4. misaligned landing pad --------------------
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, lp_misaligned, 1, after_misaligned
    la   t1, lp_misaligned
    jalr t1
    j    fail
.align 2
.option push
.option rvc
    c.nop
.option pop
lp_misaligned:
    lpad 0
    j    fail
after_misaligned:
    CHECK_TRAPPED

    # ---------------- 5. exceptions of the target instruction ------
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, ecall_target, 1, after_ecall
    la   t1, ecall_target
    jalr t1
    j    fail
.align 2
ecall_target:
    ecall
    j    fail
after_ecall:
    CHECK_TRAPPED

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, ebreak_target, 1, after_ebreak
    la   t1, ebreak_target
    jalr t1
    j    fail
.align 2
ebreak_target:
    ebreak
    j    fail
after_ebreak:
    CHECK_TRAPPED

    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, illegal_target, 1, after_illegal
    la   t1, illegal_target
    jalr t1
    j    fail
.align 2
illegal_target:
    .word 0x00000000
    j    fail
after_illegal:
    CHECK_TRAPPED

    # ---------------- 6. LPAD without an indirect jump -------------
    li   t2, 0
    lpad 0x5a5a5

    # ---------------- 7. MRET restores ELP -------------------------
    # MPP is M: ELP is restored from MPELP, the target is not an LPAD
    EXPECT_TRAP CAUSE_SW_CHECK, LANDING_PAD_FAULT, mret_not_lp, 1, after_mret_1
    SET_MPELP
    MPP_M
    la   t1, mret_not_lp
    csrw mepc, t1
    mret
.align 2
mret_not_lp:
    nop
    j    fail
after_mret_1:
    CHECK_TRAPPED

    # the target is an LPAD: it clears ELP, and MPELP was cleared
    SET_MPELP
    MPP_M
    la   t1, mret_lp
    csrw mepc, t1
    mret
.align 2
mret_lp:
    lpad 0
    READ_MPELP(t1)
    bnez t1, fail
    nop

    # ---------------- 8. indirect calls in a loop -----------------
    li   s2, 64
    li   s3, 0
call_loop:
    andi t3, s2, 1
    la   t1, func_a
    li   t2, 0x0000a000
    beqz t3, 1f
    la   t1, func_b
    li   t2, 0x0000b000
1:
    jalr ra, 0(t1)
    addi s2, s2, -1
    bnez s2, call_loop
    # each of the 32 calls to func_a adds 1, each of the 32 to func_b 2
    li   t1, 96
    bne  s3, t1, fail

    # ---------------- MLPE clear -----------------------------------
    li   t0, MSECCFG_MLPE
    csrc 0x747, t0
    csrr t1, 0x747
    and  t1, t1, t0
    bnez t1, fail

    la   t1, no_lpe_target
    jalr t1
    j    fail
.align 2
no_lpe_target:
    nop

    # MRET does not restore ELP when MLPE is clear
    SET_MPELP
    MPP_M
    la   t1, no_lpe_mret
    csrw mepc, t1
    mret
.align 2
no_lpe_mret:
    nop
    READ_MPELP(t1)
    bnez t1, fail

    li   a0, 0
    j    exit

fail:
    li   a0, 1
    j    exit

.align 2
func_a:
    lpad 0xa
    addi s3, s3, 1
    ret
.align 2
func_b:
    lpad 0xb
    addi s3, s3, 1
    addi s3, s3, 1
    ret

.align 2
trap_handler:
    csrr t5, mcause
    bne  t5, s10, fail
    csrr t5, mtval
    bne  t5, s9, fail
    csrr t5, mepc
    bne  t5, s8, fail
    READ_MPELP(t5)
    bne  t5, s7, fail
    CLEAR_MPELP
    li   s10, NO_TRAP
    csrw mepc, s11
    mret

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
