/* SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1 */
/*
 * RV64 ECC SoC test. After the store to 0x80004000, force bit 0 of the
 * corresponding D-cache data SRAM word low on every cycle, including after
 * ECC repair writes. Keep the fault active until tohost is written.
 */
    .equ CSR_DCACHE, 0x7c1
    .equ RERI_STATUS, 0x19001048
    .equ TEST_ADDR, 0x80004000
    .equ TEST_DATA, 0x2468ace5

    .section .text.init, "ax"
    .globl _start
_start:
    csrci mstatus, 8
    la t0, trap
    csrw mtvec, t0
    li s0, TEST_ADDR
    li s1, TEST_DATA
    li s2, 0
    sd s1, 0(s0)
    /* A second dirty line must also survive the transition to uncached. */
    li s3, 0x13579bdf
    sd s3, 64(s0)
faulting_load:
    ld t0, 0(s0)
    bne t0, s1, fail
    beqz s2, fail
    ld t0, 64(s0)
    bne t0, s3, fail
    li t0, 1
    j finish

    .balign 4
trap:
    bnez s2, fail
    csrr t0, mcause
    li t1, 19
    bne t0, t1, fail
    csrr t0, mtval
    bne t0, s0, fail
    csrr t0, mepc
    la t1, faulting_load
    bne t0, t1, fail
    li t0, RERI_STATUS
    lw t0, 0(t0)
    li t1, 0xff000009
    and t0, t0, t1
    li t1, 0x03000009   /* Valid UEC, standard cache-data error code. */
    bne t0, t1, fail

    /* The injected error is correctable on writeback. This configuration
       flushes the D-cache on FENCE. Leave the D-cache disabled after retry. */
    fence iorw, iorw
    csrci CSR_DCACHE, 1
    li s2, 1
    mret

fail:
    li t0, 3
finish:
    la t1, tohost
    sd t0, 0(t1)
1:  j 1b

    .section .tohost, "aw"
    .balign 8
    .globl tohost
tohost:
    .dword 0
    .globl fromhost
fromhost:
    .dword 0
