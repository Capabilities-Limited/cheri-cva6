# Sdtrig: triggers fire on the instruction they match, at commit, never on a
# wrong-path instruction, and a load data trigger breaks just after its load.
# M-mode, mcontrol6 with action=0 (breakpoint exception). Bare metal, HTIF exit.
#
# Each trap is logged as {mcause, mepc, mtval, tdata1 of the trigger}, then the
# handler disables the trigger and returns to mepc.
#
# The wrong-path cases put the matching instruction behind a branch that waits
# for a load missing in the data cache, so that it is decoded (and the load
# executed) before the branch resolves. On a cv64a6_imafdczcheri_sv39_sdtrig
# testharness the wrong-path execute, load address and load data matches are
# seen; the wrong-path store of case 11 does not reach the LSU before the flush.
#
# Writes 1 to tohost when it passes, (case << 1) | 1 when a check fails.
# Build: riscv64-unknown-elf-gcc -march=rv64gc_zicsr -mabi=lp64d -nostdlib
#        -nostartfiles -T<link script with .text.init at 0x80000000> sdtrig_pipeline.S

  .option norvc
#define TDATA1_MC6   (6 << 60)
#define MC6_SELECT   (1 << 21)
#define MC6_CHAIN    (1 << 11)
#define MC6_M        (1 << 6)
#define MC6_EXEC     (1 << 2)
#define MC6_STORE    (1 << 1)
#define MC6_LOAD     (1 << 0)
#define MC6_HIT0     (1 << 22)
#define MC6_HIT1     (1 << 25)

#define CAUSE_BREAKPOINT 3

  .section .text.init
  .globl _start
_start:
  la    t0, trap_handler
  csrw  mtvec, t0
  csrw  mie, zero
  li    t0, 0x8           # MIE: action=0 triggers only match in M-mode with MIE=1
  csrs  mstatus, t0
  la    s11, trap_log
  li    s10, 0            # number of traps
  li    s9, 1             # test number, reported on failure

# Program trigger \idx with tdata1 = \t1 and tdata2 = \t2
.macro TRIG idx, t1, t2
  li    t0, \idx
  csrw  tselect, t0
  li    t0, \t1
  csrw  tdata1, t0
  li    t0, \t2
  csrw  tdata2, t0
.endm

.macro TRIG_REG idx, t1, reg
  li    t0, \idx
  csrw  tselect, t0
  li    t0, \t1
  csrw  tdata1, t0
  csrw  tdata2, \reg
.endm

.macro TRIG_OFF idx
  li    t0, \idx
  csrw  tselect, t0
  csrw  tdata1, zero
.endm

# Fail unless \reg == \val
.macro EXPECT reg, val
  li    t0, \val
  bne   \reg, t0, fail
.endm

.macro EXPECT_REG reg, reg2
  bne   \reg, \reg2, fail
.endm

# Fail unless exactly \n traps happened since the last CHECK_TRAPS
.macro CHECK_TRAPS n
  li    t0, \n
  bne   s10, t0, fail
.endm

.macro NEXT_TEST
  addi  s9, s9, 1
  la    s11, trap_log
  li    s10, 0
.endm

  #------------------------------------------------------------------
  # 1. Execute address: the trap is taken before the instruction runs
  #------------------------------------------------------------------
  la    a0, t1_target
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC), a0
  li    a1, 0
  .align 3
  nop
t1_target:
  addi  a1, a1, 1         # breaks here, then runs once on return
  addi  a1, a1, 1
  CHECK_TRAPS 1
  EXPECT a1, 2
  ld    t1, 0(s11)
  EXPECT t1, CAUSE_BREAKPOINT
  ld    t1, 8(s11)
  EXPECT_REG t1, a0       # mepc = the instruction
  ld    t1, 16(s11)
  EXPECT_REG t1, a0       # mtval = its address
  ld    t1, 24(s11)
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, MC6_HIT0     # fired before the instruction
  NEXT_TEST

  #------------------------------------------------------------------
  # 2. Execute address on an instruction that issues on the second port
  #------------------------------------------------------------------
  la    a0, t2_target
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC), a0
  li    a1, 0
  li    a2, 0
  .align 3
  addi  a2, a2, 1
t2_target:
  addi  a1, a1, 1
  addi  a1, a1, 1
  CHECK_TRAPS 1
  EXPECT a1, 2
  EXPECT a2, 1
  ld    t1, 8(s11)
  EXPECT_REG t1, a0
  NEXT_TEST

  #------------------------------------------------------------------
  # 3. Execute address on a wrong-path instruction: no trap, no hit
  #------------------------------------------------------------------
  la    a0, t3_wrong_path
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC), a0
  li    a1, 0
  la    t4, slow_1
  ld    t3, 0(t4)         # misses in the cache: the branch resolves late
  bnez  t3, t3_skip       # taken, predicted not taken
t3_wrong_path:
  addi  a1, a1, 1
t3_skip:
  CHECK_TRAPS 0
  EXPECT a1, 0
  csrr  t1, tdata1
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, 0            # a wrong-path match is not a hit
  TRIG_OFF 0
  NEXT_TEST

  #------------------------------------------------------------------
  # 4. Load address: the load does not happen
  #------------------------------------------------------------------
  la    a0, data_a
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_LOAD), a0
  li    a1, 0x55
  .align 3
t4_load:
  ld    a1, 0(a0)         # breaks, the trigger is removed, the load runs on return
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  la    t2, t4_load
  EXPECT_REG t1, t2       # mepc = the load
  ld    t1, 16(s11)
  EXPECT_REG t1, a0       # mtval = the address
  ld    t1, 24(s11)
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, MC6_HIT0
  ld    t1, 32(s11)       # a1 as the handler saw it: the load had not written it
  EXPECT t1, 0x55
  li    t2, 0x1111111111111111
  EXPECT_REG a1, t2       # and the load ran after the return
  NEXT_TEST

  #------------------------------------------------------------------
  # 5. Load address on a wrong-path load: no trap, no hit
  #------------------------------------------------------------------
  la    a0, data_a
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_LOAD), a0
  la    t4, slow_2
  ld    t3, 0(t4)
  bnez  t3, t5_skip
  ld    a1, 0(a0)         # wrong path
  sd    a1, 0(a0)         # wrong path
t5_skip:
  CHECK_TRAPS 0
  csrr  t1, tdata1
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, 0
  TRIG_OFF 0
  NEXT_TEST

  #------------------------------------------------------------------
  # 6. Store address: memory is not written before the trap
  #------------------------------------------------------------------
  la    a0, data_b
  sd    zero, 0(a0)
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_STORE), a0
  li    a1, 0x77
  .align 3
t6_store:
  sd    a1, 0(a0)
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  la    t2, t6_store
  EXPECT_REG t1, t2
  ld    t1, 40(s11)       # memory as the handler saw it
  EXPECT t1, 0
  ld    t1, 0(a0)         # and the store ran after the return
  EXPECT t1, 0x77
  NEXT_TEST

  #------------------------------------------------------------------
  # 7. Store data
  #------------------------------------------------------------------
  la    a0, data_b
  sd    zero, 0(a0)
  TRIG 0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_STORE), 0x1234
  li    a1, 0x1233
  sd    a1, 0(a0)         # no match
  li    a1, 0x1234
  .align 3
t7_store:
  sd    a1, 0(a0)
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  la    t2, t7_store
  EXPECT_REG t1, t2
  ld    t1, 40(s11)
  EXPECT t1, 0x1233
  NEXT_TEST

  #------------------------------------------------------------------
  # 8. Load data: breaks just after the load, before the next one
  #------------------------------------------------------------------
  la    a0, data_a
  la    a3, data_c
  li    t1, 0x1111111111111111
  TRIG_REG 0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_LOAD), t1
  li    a1, 0
  li    a2, 0
  .align 3
t8_load:
  ld    a1, 0(a0)         # matches: a1 is written, then the break
t8_next:
  ld    a2, 0(a3)         # must not run before the break
  addi  a2, a2, 1
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  la    t2, t8_next
  EXPECT_REG t1, t2       # mepc = the next instruction
  ld    t1, 24(s11)
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, (MC6_HIT0 | MC6_HIT1)   # fired just after
  ld    t1, 32(s11)       # a1 had its value in the handler
  li    t2, 0x1111111111111111
  EXPECT_REG t1, t2
  ld    t1, 48(s11)       # a2 had not been written
  EXPECT t1, 0
  li    t2, 0x2223
  EXPECT_REG a2, t2
  NEXT_TEST

  #------------------------------------------------------------------
  # 9. Load data on a wrong-path load: no trap, no hit
  #------------------------------------------------------------------
  la    a0, data_a
  ld    t1, 0(a0)         # data_a is in the cache
  li    t1, 0x1111111111111111
  TRIG_REG 0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_LOAD), t1
  la    t4, slow_3
  ld    t3, 0(t4)
  bnez  t3, t9_skip
  ld    a1, 0(a0)         # wrong path, hits in the cache
t9_skip:
  nop
  nop
  CHECK_TRAPS 0
  csrr  t1, tdata1
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, 0
  TRIG_OFF 0
  NEXT_TEST

  #------------------------------------------------------------------
  # 10. Chain: execute address and execute data on the same instruction
  #------------------------------------------------------------------
  la    a0, t10_target
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC | MC6_CHAIN), a0
  TRIG 1, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_EXEC), 0x00158593   # addi a1, a1, 1
  li    a1, 0
  addi  a1, a1, 1         # data matches, address does not
  .align 3
t10_target:
  addi  a1, a1, 1         # both match
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  EXPECT_REG t1, a0
  EXPECT a1, 2
  li    t0, 0
  csrw  tselect, t0
  csrr  t1, tdata1
  li    t2, MC6_HIT0
  and   t1, t1, t2
  EXPECT t1, MC6_HIT0     # both triggers of the chain report the hit
  TRIG_OFF 0
  TRIG_OFF 1
  NEXT_TEST

  #------------------------------------------------------------------
  # 11. Store address on a wrong-path store: no trap, memory unchanged
  #------------------------------------------------------------------
  la    a0, data_b
  li    t1, 0x99
  sd    t1, 0(a0)
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_STORE), a0
  la    t4, slow_4
  ld    t3, 0(t4)
  bnez  t3, t11_skip
  sd    zero, 0(a0)       # wrong path
t11_skip:
  CHECK_TRAPS 0
  csrr  t1, tdata1
  li    t2, (MC6_HIT0 | MC6_HIT1)
  and   t1, t1, t2
  EXPECT t1, 0
  TRIG_OFF 0
  ld    t1, 0(a0)
  EXPECT t1, 0x99
  NEXT_TEST

  #------------------------------------------------------------------
  # 12. Store data of a sub-word store: only the bytes stored are compared
  #------------------------------------------------------------------
  la    a0, data_b
  sd    zero, 0(a0)
  TRIG 0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_STORE), 0x34
  li    a1, 0x5634
  sh    a1, 0(a0)         # no match: the halfword is 0x5634
  li    a1, 0x1234
  .align 3
t12_store:
  sb    a1, 0(a0)         # matches: the byte is 0x34
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  la    t2, t12_store
  EXPECT_REG t1, t2
  ld    t1, 40(s11)       # the byte store had not happened
  EXPECT t1, 0x5634
  NEXT_TEST

  #------------------------------------------------------------------
  # 13. Load data of a sub-word load: compared as loaded, not as
  #     sign-extended into the register
  #------------------------------------------------------------------
  la    a0, data_d
  TRIG 0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_LOAD), 0x80
  li    a1, 0
  lh    a1, 0(a0)         # no match: the halfword is 0x8080
  .align 3
t13_load:
  lb    a1, 0(a0)         # matches: the byte is 0x80
t13_next:
  nop
  CHECK_TRAPS 1
  ld    t1, 8(s11)
  la    t2, t13_next
  EXPECT_REG t1, t2       # mepc = the next instruction
  ld    t1, 32(s11)       # a1 had the sign-extended byte in the handler
  EXPECT t1, -128
  NEXT_TEST

pass:
  li    a0, 1
  j     tohost_exit
fail:
  slli  a0, s9, 1
  ori   a0, a0, 1
tohost_exit:
  la    t0, tohost
  sd    a0, 0(t0)
1:
  j     1b

  # Log the trap, remove the trigger that fired, return
  .align 6
trap_handler:
  slli  t6, s10, 6
  add   t6, t6, s11
  csrr  t5, mcause
  sd    t5, 0(t6)
  csrr  t5, mepc
  sd    t5, 8(t6)
  csrr  t5, mtval
  sd    t5, 16(t6)
  csrr  t5, tdata1
  sd    t5, 24(t6)
  sd    a1, 32(t6)
  la    t5, data_b
  ld    t5, 0(t5)
  sd    t5, 40(t6)
  sd    a2, 48(t6)
  csrw  tdata1, zero
  addi  s10, s10, 1
  li    t5, 8
  bgeu  s10, t5, fail     # runaway
  mret

  .data
  .align 6
data_a: .dword 0x1111111111111111
data_b: .dword 0
data_c: .dword 0x2222
data_d: .dword 0x8080
  .align 6
trap_log: .skip 1024
  # one cache line each, never accessed before the test that reads it
  .align 6
slow_1: .dword 1
  .align 6
slow_2: .dword 1
  .align 6
slow_3: .dword 1
  .align 6
slow_4: .dword 1

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
