/* SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1 */
/* Standalone RV64 M-mode test: an LR and an AMO to an unmapped address get DECERR from the
 * crossbar. Each must trap with HARDWARE_ERROR, tval 0 and rd unchanged, and record a precise
 * interconnect error in the RERI bank with the physical address of the access. */
    .equ RERI_BASE, 0x19001000
    .equ UNMAPPED, RERI_BASE + 0x1000
    .equ CONTROL_NOTIFY, 0x81
    .equ CONTROL_ACK, ((3 << 48) | CONTROL_NOTIFY)
    .equ SENTINEL, 0x5a5a
    /* EC 15 (interconnect), RDIP, AIT 1 (physical), PRI 1, UEC, V; TT in bits 10:8 */
    .equ STATUS_LR, 0x0f801419   /* TT 4: explicit read */
    .equ STATUS_AMO, 0x0f801519  /* TT 5: explicit write */

    .section .text.init, "ax"
    .globl _start
_start:
    csrci mstatus, 8
    la t0, trap
    csrw mtvec, t0
    li s0, RERI_BASE
    li s1, 0                     /* step: 0 = LR, 1 = AMO */

test_lr:
    li t0, UNMAPPED
    li t1, SENTINEL
    lr.d t1, (t0)
    j fail

test_amo:
    li s1, 1
    li t0, UNMAPPED
    li t1, SENTINEL
    li t2, 1
    amoadd.d t1, t2, (t0)
    j fail

    .balign 4
trap:
    csrr t3, mcause
    li t4, 19                    /* HARDWARE_ERROR */
    bne t3, t4, fail
    csrr t3, mtval
    bnez t3, fail
    li t4, SENTINEL              /* rd is not written */
    bne t1, t4, fail
    ld t3, 72(s0)
    li t4, STATUS_LR
    beqz s1, 1f
    li t4, STATUS_AMO
1:  bne t3, t4, fail
    ld t3, 80(s0)
    li t4, UNMAPPED
    bne t3, t4, fail
    /* acknowledge the record */
    li t3, CONTROL_ACK
    sd t3, 64(s0)
    fence iorw, iorw
    lw t3, 16(s0)
    li t4, 1
    bne t3, t4, fail
    bnez s1, pass
    la t3, test_amo
    csrw mepc, t3
    mret

pass:
    li t0, 1
    j finish
fail:
    li t0, 3
finish:
    la t1, tohost
    sd t0, 0(t1)
2:  j 2b

    .section .tohost, "aw"
    .balign 8
    .globl tohost
tohost:
    .dword 0
    .globl fromhost
fromhost:
    .dword 0
