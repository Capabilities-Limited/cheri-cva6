# Sdtrig with CHERI: the priority of an execute trigger breakpoint against a
# PCC fault. An execute address breakpoint comes before the faults of the
# fetch, the PCC fault included. An execute data (opcode) breakpoint, and a
# chain with an execute data trigger, come after them.
# M-mode, mcontrol6 with action=0 (breakpoint exception). Bare metal, HTIF exit.
#
# Each case calls a stub with PCC bounded to its first instruction, so that
# the second one, the marked instruction, is out of bounds.
#
# Writes 1 to tohost when it passes, (case << 1) | 1 when a check fails.
# Build: riscv64-unknown-elf-gcc -march=rv64gc_zicsr -mabi=lp64d -nostdlib
#        -nostartfiles -T<link script with .text.init at 0x80000000> sdtrig_pcc.S

  .option norvc
#define TDATA1_MC6   (6 << 60)
#define MC6_SELECT   (1 << 21)
#define MC6_CHAIN    (1 << 11)
#define MC6_M        (1 << 6)
#define MC6_EXEC     (1 << 2)
#define MC6_HIT0     (1 << 22)

#define CAUSE_BREAKPOINT        3
#define CAUSE_CAP_INSTR_ACCESS  32

#define MARKED_INSTR 0x5a500013   # addi x0, x0, 0x5a5

# RVY instructions (RVY v0.9.10 encodings)
#define RVY_OPC 0x7b
.macro YADDRW cd, cs1, rs2
  .insn r RVY_OPC, 0, 0x0b, \cd, \cs1, \rs2
.endm
.macro YBNDSW cd, cs1, rs2
  .insn r RVY_OPC, 0, 0x1b, \cd, \cs1, \rs2
.endm
.macro YMODEW cd, cs1, rs2
  .insn r RVY_OPC, 0, 0x2b, \cd, \cs1, \rs2
.endm
.macro YMODESWY
  .insn r RVY_OPC, 0, 0x2b, x0, x0, x0
.endm
.macro YTAGR rd, cs1
  .insn r RVY_OPC, 0, 0x7a, \rd, \cs1, x4
.endm

  .section .text.init
  .globl _start
_start:
  la    t0, trap_handler
  csrw  mtvec, t0
  csrw  mie, zero
  li    t0, 0x8           # MIE: action=0 triggers only match in M-mode with MIE=1
  csrs  mstatus, t0
  li    s9, 0             # case number, reported on failure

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

# Read tdata1 of trigger \idx into \reg and disable the trigger
.macro TRIG_READ_OFF idx, reg
  li    t0, \idx
  csrw  tselect, t0
  csrr  \reg, tdata1
  csrw  tdata1, zero
.endm

.macro EXPECT reg, val
  li    t0, \val
  bne   \reg, t0, fail
.endm

# Call stub with PCC bounded to \len bytes from stub. The handler logs the
# trap in s4 (mcause), s5 (mepc), s6 (mtval) and resumes at 1f, in integer
# mode, with a capability derived from mtvec.
.macro CALL_BOUNDED len
  addi  s9, s9, 1
  li    s4, -1
  li    s5, -1
  li    s6, -1
  la    s8, 1f
  YMODESWY                # capability mode: jalr takes a capability
  auipc a0, 0
  la    t0, stub
  YADDRW a0, a0, t0
  li    t1, \len
  YBNDSW a0, a0, t1
  YTAGR t2, a0
  beqz  t2, fail
  jalr  ra, a0, 0
1:
.endm

  la    s7, marked        # address of the marked instruction

  #------------------------------------------------------------------
  # 1. Execute data, within the bounds: the breakpoint is taken
  #------------------------------------------------------------------
  TRIG  0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_EXEC), MARKED_INSTR
  CALL_BOUNDED 16
  EXPECT s4, CAUSE_BREAKPOINT
  bne   s5, s7, fail
  TRIG_READ_OFF 0, t1
  li    t2, MC6_HIT0
  and   t1, t1, t2
  beqz  t1, fail

  #------------------------------------------------------------------
  # 2. Execute data, out of the bounds: the PCC fault is taken
  #------------------------------------------------------------------
  TRIG  0, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_EXEC), MARKED_INSTR
  CALL_BOUNDED 4
  EXPECT s4, CAUSE_CAP_INSTR_ACCESS
  bne   s5, s7, fail
  TRIG_READ_OFF 0, t1
  li    t2, MC6_HIT0
  and   t1, t1, t2
  bnez  t1, fail          # the trigger did not fire

  #------------------------------------------------------------------
  # 3. Execute address, out of the bounds: the breakpoint is taken
  #------------------------------------------------------------------
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC), s7
  CALL_BOUNDED 4
  EXPECT s4, CAUSE_BREAKPOINT
  bne   s5, s7, fail
  bne   s6, s7, fail      # mtval = the instruction address
  TRIG_READ_OFF 0, t1
  li    t2, MC6_HIT0
  and   t1, t1, t2
  beqz  t1, fail

  #------------------------------------------------------------------
  # 4. A chain of execute address and execute data, out of the bounds:
  #    the chain has the priority of execute data, the PCC fault is taken
  #------------------------------------------------------------------
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC | MC6_CHAIN), s7
  TRIG  1, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_EXEC), MARKED_INSTR
  CALL_BOUNDED 4
  EXPECT s4, CAUSE_CAP_INSTR_ACCESS
  bne   s5, s7, fail
  TRIG_READ_OFF 1, t1
  TRIG_READ_OFF 0, t3
  or    t1, t1, t3
  li    t2, MC6_HIT0
  and   t1, t1, t2
  bnez  t1, fail

  #------------------------------------------------------------------
  # 5. An execute address trigger with an execute data trigger, not
  #    chained, out of the bounds: the address breakpoint is taken
  #------------------------------------------------------------------
  TRIG_REG 0, (TDATA1_MC6 | MC6_M | MC6_EXEC), s7
  TRIG  1, (TDATA1_MC6 | MC6_SELECT | MC6_M | MC6_EXEC), MARKED_INSTR
  CALL_BOUNDED 4
  EXPECT s4, CAUSE_BREAKPOINT
  bne   s5, s7, fail
  TRIG_READ_OFF 0, t1
  li    t2, MC6_HIT0
  and   t1, t1, t2
  beqz  t1, fail
  TRIG_READ_OFF 1, t1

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

  # PCC is bounded to the first instruction, or to the whole stub
  .balign 16
stub:
  nop
marked:
  .word MARKED_INSTR
  ret
  nop

  # Log the trap and resume at s8, in integer mode, with a capability derived
  # from mtvec: PCC is not usable after a PCC fault.
  .balign 4
trap_handler:
  csrr  s4, mcause
  csrr  s5, mepc
  csrr  s6, mtval
  YMODESWY                # so that mepc and mtvec are read as capabilities
  csrr  t5, mtvec
  YADDRW t5, t5, s8
  li    t6, 1             # integer mode
  YMODEW t5, t5, t6
  csrw  mepc, t5
  mret

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost: .dword 0
  .align 6
  .globl fromhost
fromhost: .dword 0
