#!/usr/bin/env bash
# Copyright 2026 Capabilities Limited.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# ECC fault-injection regression for the caches and their error outputs (see
# docs/03_cva6_design/ecc.md).
#
# Builds the Verilator test harness for the CHERI ECC configuration with the HPDcache SRAM fault
# injector (HPDCACHE_FAULT_INJ) and the ECC pulse monitor (corev_apu/tb/ecc_pulse_mon.sv), then
# runs a benchmark from riscv-tests (qsort by default):
#   none       no faults                      passes, no error pulses
#   single     single-bit faults, all caches  passes, correctable pulses from the I$, the D$ and
#                                             the tag controller, no uncorrectable pulses
#   dc_double  double-bit faults, D$ only     uncorrectable D$ pulses; a trap is HARDWARE_ERROR
#   tc_double  double-bit faults, tag caches  uncorrectable tag-controller pulses; a trap is
#                                             HARDWARE_ERROR (load) or an instruction access fault
#   ic_double  double-bit faults, I$ only     passes, correctable I$ pulses only (the read-only
#                                             I$ recovers every error by refetching)
# In every run, the monitor checks that the D$ pulses match the CSR_DCACHE events cycle by cycle,
# and that the CSR_DCACHE counters hold the event counts (saturated at 15).
#
# Usage (from anywhere in the repository):
#   RISCV=<toolchain/fesvr install prefix> verif/regress/ecc-fault-inj.sh
# Optional environment:
#   TARGET          configuration (default cv64a6_imafdczcheri_sv39_hpdcache_wb_ecc)
#   OUT             output directory (default build/ecc-fault-inj)
#   RISCV_GCC       RISC-V compiler (default riscv64-unknown-elf-gcc)
#   ECC_FI_RATE     one fault per N idle cycles per ECC SRAM (default 20000)
#   ECC_FI_SEED     Verilator random seed (default 1)
#   ECC_BENCH       riscv-tests benchmark to run (default qsort)
#   SKIP_BUILD=1    reuse the model already built in $OUT/sim
#   MAKE_ARGS       extra arguments for "make verilate", evaluated by the shell so that values
#                   can be quoted (e.g. MAKE_ARGS='sim-c-files="a.cpp b.cc"' for a local fesvr)

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
: "${RISCV:?RISCV must point at the RISC-V toolchain/fesvr install prefix}"
TARGET=${TARGET:-cv64a6_imafdczcheri_sv39_hpdcache_wb_ecc}
OUT=${OUT:-$ROOT/build/ecc-fault-inj}
RISCV_GCC=${RISCV_GCC:-riscv64-unknown-elf-gcc}
RATE=${ECC_FI_RATE:-20000}
SEED=${ECC_FI_SEED:-1}
SIM=$OUT/sim/Variane_testharness
mkdir -p "$OUT"

# Program: a benchmark from riscv-tests (installed by verif/regress/install-riscv-tests.sh if missing).
# - The test harness only watches tohost for the exit code and never answers HTIF syscalls, so
#   the runtime is copied with its write syscalls removed (printing is discarded).
# - -fno-tree-loop-distribute-patterns stops GCC from turning the loop in the runtime's own memset
#   into a call to memset (infinite recursion).
B=$ROOT/verif/tests/riscv-tests/benchmarks
C=$OUT/common
BENCH=${ECC_BENCH:-qsort}
ELF=$OUT/$BENCH.elf
if [ ! -d "$B/$BENCH" ]; then
  (cd "$ROOT" && source verif/regress/install-riscv-tests.sh) > "$OUT/install-riscv-tests.log" 2>&1
  [ -d "$B/$BENCH" ] || { echo "[ecc-fault-inj] no benchmark $BENCH (see $OUT/install-riscv-tests.log)"; exit 1; }
fi
echo "[ecc-fault-inj] compiling $BENCH"
rm -rf "$C" && cp -R "$B/common" "$C" || exit 1
sed -i.orig 's/syscall(SYS_write,[^;]*)/0/' "$C/syscalls.c" || exit 1
if grep -q "syscall(SYS_write" "$C/syscalls.c" || cmp -s "$C/syscalls.c" "$C/syscalls.c.orig"; then
  echo "[ecc-fault-inj] could not remove the write syscalls from $B/common/syscalls.c"; exit 1
fi
"$RISCV_GCC" -I"$B/../env" -I"$C" -I"$B/$BENCH" -DPREALLOCATE=1 -mcmodel=medany \
  -static -std=gnu99 -O2 -ffast-math -fno-common -fno-builtin-printf \
  -fno-tree-loop-distribute-patterns -w \
  -march=rv64gc_zicsr_zifencei -mabi=lp64d -o "$ELF" "$B"/$BENCH/*.c "$C"/*.c "$C"/*.S \
  -static -nostdlib -nostartfiles -lm -lgcc -T "$C/test.ld" || exit 1
TOHOST=0x$("${RISCV_GCC%gcc}readelf" -Ws "$ELF" | awk '$8=="tohost" {print $2}')

# Model: the monitor is added to the Verilator command line through the "verilator" variable
if [ "${SKIP_BUILD:-0}" != 1 ]; then
  echo "[ecc-fault-inj] building $TARGET with fault injection (log: $OUT/build.log)"
  rm -rf "$OUT/sim"
  (cd "$ROOT" && eval make verilate RISCV='"$RISCV"' target='"$TARGET"' ver-library='"$OUT/sim"' \
     defines=HPDCACHE_FAULT_INJ verilator='"verilator $ROOT/corev_apu/tb/ecc_pulse_mon.sv"' \
     "${MAKE_ARGS:-}") > "$OUT/build.log" 2>&1
  if [ ! -x "$SIM" ]; then
    echo "[ecc-fault-inj] build FAILED"; grep -E "%Error|error:" "$OUT/build.log" | head -20
    exit 1
  fi
fi

[ -x "$SIM" ] || { echo "[ecc-fault-inj] no model at $SIM (build it without SKIP_BUILD=1)"; exit 1; }

run() {  # run <name> [plusargs...]
  local n=$1; shift
  mkdir -p "$OUT/runs/$n"
  (cd "$OUT/runs/$n" && "$SIM" +verilator+seed+"$SEED" +hpdcache_fi_report "$@" \
     +time_out=4000000 -p "$ELF" +tohost_addr="$TOHOST" > run.log 2>&1)
}

echo "[ecc-fault-inj] running (fault rate 1/$RATE cycles, seed $SEED)"
rm -rf "$OUT/runs"
FI="+hpdcache_fi_rate=$RATE"
run none &
run single    "$FI" &
run dc_double "$FI" +hpdcache_fi_double=1 +hpdcache_fi_scope=i_dcache &
run tc_double "$FI" +hpdcache_fi_double=1 +hpdcache_fi_scope=i_axi_tagctrl_top &
run ic_double "$FI" +hpdcache_fi_double=1 +hpdcache_fi_scope=icache &
wait

FAILS=0
# field <line prefix> <key> <log>: prints the value of key=value on the ECCMON line
field() { grep "^ECCMON $1" "$3" | head -1 | tr ' ' '\n' | sed -n "s/^$2=//p"; }

check() {  # check <name> <expected result: pass|trap|any> <conditions...>
  local n=$1 want=$2; shift 2
  local L=$OUT/runs/$n/run.log res ok=1 why=""
  res=$(grep -o "\*\*\* [A-Z]* \*\*\*" "$L" | head -1 | tr -d '* ')
  local ic_cor dc_cor dc_unc tc_cor tc_unc mcause
  ic_cor=$(field pulses: icache_cor "$L"); dc_cor=$(field pulses: dcache_cor "$L")
  dc_unc=$(field pulses: dcache_unc "$L"); tc_cor=$(field pulses: tagctrl_cor "$L")
  tc_unc=$(field pulses: tagctrl_unc "$L"); mcause=$(grep -o "^ECCMON mcause=[0-9]*" "$L" | cut -d= -f2)
  if [ -z "$ic_cor" ]; then
    ok=0; why="no monitor output"
  else
    grep -q "^ECCMON check: *OK" "$L" || { ok=0; why="$why; $(grep '^ECCMON check' "$L")"; }
    case $want in
      pass) [ "$res" = SUCCESS ] || { ok=0; why="$why; result ${res:-NONE}, expected SUCCESS"; } ;;
      trap) # either it passed (the error hit only data that was never loaded) or it trapped with
            # tohost=1337 (riscv-tests handle_trap) and an expected cause
            if [ "$res" != SUCCESS ]; then
              grep -q "tohost = 1337" "$L" || { ok=0; why="$why; result ${res:-NONE} without a trap"; }
              case " $TRAP_CAUSES " in *" $mcause "*) ;; *) ok=0; why="$why; mcause=$mcause, expected one of $TRAP_CAUSES";; esac
            fi ;;
    esac
    local c
    for c in "$@"; do
      (( $c )) || { ok=0; why="$why; not ($c)"; }
    done
  fi
  printf "%-10s %-4s result=%-8s icache_cor=%-4s dcache_cor=%-4s dcache_unc=%-4s tagctrl_cor=%-4s tagctrl_unc=%-4s mcause=%s\n" \
    "$n" "$([ $ok = 1 ] && echo PASS || echo FAIL)" "${res:-NONE}" "$ic_cor" "$dc_cor" "$dc_unc" "$tc_cor" "$tc_unc" "$mcause"
  [ $ok = 1 ] || { echo "           ${why#; }   (log: $L)"; FAILS=$((FAILS + 1)); }
}

TRAP_CAUSES="19"       # HARDWARE_ERROR
check none      pass "ic_cor == 0" "dc_cor == 0" "dc_unc == 0" "tc_cor == 0" "tc_unc == 0"
check single    pass "ic_cor > 0" "dc_cor > 0" "tc_cor > 0" "dc_unc == 0" "tc_unc == 0"
check dc_double trap "dc_unc > 0" "ic_cor == 0" "tc_cor == 0" "tc_unc == 0"
TRAP_CAUSES="19 1"     # HARDWARE_ERROR (D$ refill) or instruction access fault (I$ refill)
check tc_double trap "tc_unc > 0" "ic_cor == 0" "dc_cor == 0" "dc_unc == 0"
check ic_double pass "ic_cor > 0" "dc_cor == 0" "dc_unc == 0" "tc_cor == 0" "tc_unc == 0"

if [ $FAILS = 0 ]; then echo "[ecc-fault-inj] PASSED"; else echo "[ecc-fault-inj] FAILED ($FAILS run(s))"; fi
[ $FAILS = 0 ]
