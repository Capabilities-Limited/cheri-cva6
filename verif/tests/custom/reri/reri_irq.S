/* SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1 */
/* Standalone RV64 M-mode smoke test for the simulation and Xilinx MMIO map. */
    .equ RERI_BASE, 0x19001000
    .equ MIE_RAS, (1 << 43)
    .equ STATUS_UEC, 0x8
    .equ STATUS_VALID, 0x1
    .equ CONTROL_NOTIFY, 0x81
    .equ CONTROL_ACK, ((3 << 48) | CONTROL_NOTIFY)

    .section .text.init, "ax"
    .globl _start
_start:
    csrci mstatus, 8
    la t0, trap
    csrw mtvec, t0
    li t0, MIE_RAS
    csrs mie, t0
    csrs mideleg, t0
    csrr t1, mideleg
    and t1, t1, t0
    bnez t1, fail
    li s1, 0
    li s0, RERI_BASE
    ld t1, 8(s0)
    li t2, 0x0100000000010000
    bne t1, t2, fail

    li t1, CONTROL_NOTIFY
    sw t1, 64(s0)
    li t1, STATUS_UEC | STATUS_VALID
    sw t1, 72(s0)
    fence iorw, iorw
    /* Pending and locally enabled wakes WFI even while mstatus.MIE is clear. */
    wfi
    csrr t1, mip
    and t1, t1, t0
    beqz t1, fail
    csrsi mstatus, 8
1:  j 1b

    .balign 4
trap:
    li t1, 2
    beq s1, t1, check_read_error
    csrr t0, mcause
    li t1, (1 << 63) | 43
    bne t0, t1, fail
    lw t0, 72(s0)
    andi t0, t0, STATUS_UEC | STATUS_VALID
    li t1, STATUS_UEC | STATUS_VALID
    bne t0, t1, fail
    beqz s1, acknowledge
    ld t0, 72(s0)
    li t1, 0x0f801509
    bne t0, t1, fail
    ld t0, 80(s0)
    li t1, RERI_BASE + 0x1000
    bne t0, t1, fail

acknowledge:
    li t0, CONTROL_ACK
    sd t0, 64(s0)
    fence iorw, iorw
    lw t0, 16(s0)
    li t1, 1
    bne t0, t1, fail
    bnez s1, resume_read_error
    li s1, 1
    la t0, test_write_error
    csrw mepc, t0
    mret

test_write_error:
    li t0, RERI_BASE + 0x1000  /* Unmapped, so the crossbar returns DECERR. */
    sd zero, 0(t0)
    fence iorw, iorw
1:  j 1b

resume_read_error:
    li s1, 2
    la t0, test_read_error
    csrw mepc, t0
    mret

test_read_error:
    li t0, RERI_BASE + 0x1000
    ld t1, 0(t0)
    j fail

check_read_error:
    csrr t0, mcause
    li t1, 19
    bne t0, t1, fail
    ld t0, 72(s0)
    li t1, 0x0f803419  /* Interconnect, explicit read, VA, precise priority. */
    bne t0, t1, fail
    ld t0, 80(s0)
    li t1, RERI_BASE + 0x1000
    bne t0, t1, fail
    csrr t0, mip
    li t1, MIE_RAS
    and t0, t0, t1
    bnez t0, fail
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
