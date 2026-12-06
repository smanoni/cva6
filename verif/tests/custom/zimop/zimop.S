# Copyright 2026 University of Bologna
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
#=======================================================================
#      Zimop and Zcmop may-be-operations
#-----------------------------------------------------------------------
# Test Description:
#   1. MOP.R.n and MOP.RR.n write 0 to rd and leave their sources
#      unchanged, for a spread of n and of registers, including the
#      encodings Zicfiss reuses with a destination other than x0.
#   2. C.MOP.n, n odd from 1 to 15, writes no register.
#
# Runs in M-mode, where Zicfiss is never active: the encodings it
# redefines keep their Zimop and Zcmop behaviour.
# A failure or an unexpected trap writes 3 to tohost.
#
# Requires Zimop and Zcmop.
#=======================================================================
#include "encoding.h"

.option arch, +zimop, +zcmop

#define VAL_A 0x5a5a1234
#define VAL_B 0x0f0f4321

/* rd of the MOP must be 0, its sources keep their value */
.macro CHECK_MOP_R n, rd, rs
  li   \rd, VAL_A
  li   \rs, VAL_B
  mop.r.\n \rd, \rs
  bnez \rd, fail
  li   t6, VAL_B
  bne  \rs, t6, fail
.endm

.macro CHECK_MOP_RR n, rd, rs1, rs2
  li   \rd, VAL_A
  li   \rs1, VAL_B
  li   \rs2, VAL_A
  mop.rr.\n \rd, \rs1, \rs2
  bnez \rd, fail
  li   t6, VAL_B
  bne  \rs1, t6, fail
  li   t6, VAL_A
  bne  \rs2, t6, fail
.endm

/* C.MOP.n uses x\n as its only register: it must not change it */
.macro CHECK_C_MOP n
  li   x\n, VAL_A
  c.mop.\n
  li   t6, VAL_A
  bne  x\n, t6, fail
.endm

.text
.global _start
_start:
    la   t0, trap_handler
    csrw mtvec, t0

    # ---------------- 1. MOP.R.n and MOP.RR.n ----------------------
    CHECK_MOP_R 0, a0, a1
    CHECK_MOP_R 1, a2, a3
    CHECK_MOP_R 7, s2, s3
    CHECK_MOP_R 15, a4, a5
    CHECK_MOP_R 16, s4, s5
    CHECK_MOP_R 27, a6, a7
    # MOP.R.28 is SSPOPCHK with rd = x0 and SSRDP with rs1 = x0
    CHECK_MOP_R 28, t1, t2
    CHECK_MOP_R 28, ra, t0
    CHECK_MOP_R 31, s6, s7

    CHECK_MOP_RR 0, a0, a1, a2
    CHECK_MOP_RR 3, s2, s3, s4
    CHECK_MOP_RR 6, a3, a4, a5
    # MOP.RR.7 is SSPUSH with rd = x0 and rs1 = x0
    CHECK_MOP_RR 7, a6, a7, ra
    CHECK_MOP_RR 7, t1, t2, t0

    # ---------------- 2. C.MOP.n -----------------------------------
    CHECK_C_MOP 1
    CHECK_C_MOP 3
    CHECK_C_MOP 5
    CHECK_C_MOP 7
    CHECK_C_MOP 9
    CHECK_C_MOP 11
    CHECK_C_MOP 13
    CHECK_C_MOP 15

    li   a0, 0
    j    exit

fail:
    li   a0, 1
    j    exit

trap_handler:
    li   a0, 1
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
