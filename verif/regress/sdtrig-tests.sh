#!/usr/bin/env bash
# Copyright 2026 Capabilities Limited.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# Runs the Sdtrig programs (verif/tests/custom/trigger_tests/sdtrig_*.S) on the
# Verilator test harness of a configuration with Sdtrig, by default
# cv64a6_imafdczcheri_sv39_sdtrig. Each program checks itself and writes its
# result to tohost: 1 when it passes, (N << 1) | 1 when its check N fails.
# The other programs of trigger_tests are written for RV32 and do not run here.
# The trigger module's own unit tests are in verif/tb/unit.
#
# Usage (from anywhere in the repository):
#   verif/regress/sdtrig-tests.sh [test-name ...]
# With no test names, every sdtrig_*.S program is run.
# Optional environment:
#   TARGET        configuration (default cv64a6_imafdczcheri_sv39_sdtrig)
#   OUT           output directory (default build/sdtrig-tests)
#   GCC           RISC-V gcc (default riscv64-unknown-elf-gcc, or $RISCV/bin's)
#   SDTRIG_TIMEOUT  simulated cycles before a test is considered hung (default 2000000)
#   SDTRIG_WALL_TIMEOUT  seconds before a simulator is killed (default 300)
#   JOBS          tests run in parallel (default: number of CPUs)
#   SKIP_BUILD=1  reuse the model already built in $OUT/sim
#   SDTRIG_SYSTEM_TOOLS=1  use the verilator on PATH and the fesvr in $RISCV instead of the
#                 pinned versions that install-verilator.sh and install-spike.sh put in tools/
#   MAKE_ARGS     extra arguments for "make verilate", evaluated by the shell

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=$ROOT/verif/tests/custom/trigger_tests
TARGET=${TARGET:-cv64a6_imafdczcheri_sv39_sdtrig}
OUT=${OUT:-$ROOT/build/sdtrig-tests}
TIMEOUT=${SDTRIG_TIMEOUT:-2000000}
WALL_TIMEOUT=${SDTRIG_WALL_TIMEOUT:-300}
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}
SIM=$OUT/sim/Variane_testharness
LINK=$ROOT/config/gen_from_riscv_config/linker/link.ld

if [ "${SDTRIG_SYSTEM_TOOLS:-0}" = 1 ]; then
  : "${RISCV:?RISCV must point at the install prefix of fesvr with SDTRIG_SYSTEM_TOOLS=1}"
fi
GCC=${GCC:-$(command -v riscv64-unknown-elf-gcc || echo "${RISCV:-}/bin/riscv64-unknown-elf-gcc")}
[ -x "$GCC" ] || { echo "[sdtrig-tests] no riscv64-unknown-elf-gcc found (set GCC)"; exit 1; }
READELF=${GCC%gcc}readelf

if [ $# -gt 0 ]; then TESTS="$*"; else TESTS=$(cd "$SRC" && ls sdtrig_*.S | sed 's/\.S$//'); fi

# Build the programs
mkdir -p "$OUT/elf"
echo "[sdtrig-tests] building $(echo $TESTS | wc -w | tr -d ' ') test(s)"
for t in $TESTS; do
  [ -f "$SRC/$t.S" ] || { echo "[sdtrig-tests] no test $t"; exit 1; }
  "$GCC" -march=rv64gc_zicsr -mabi=lp64d -nostdlib -nostartfiles -static -T "$LINK" \
    -I"$SRC" "$SRC/$t.S" -o "$OUT/elf/$t.elf" > "$OUT/elf/$t.log" 2>&1 ||
    { echo "[sdtrig-tests] failed to build $t:"; cat "$OUT/elf/$t.log"; exit 1; }
done

# Build the model
if [ "${SKIP_BUILD:-0}" != 1 ]; then
  if [ "${SDTRIG_SYSTEM_TOOLS:-0}" != 1 ]; then
    echo "[sdtrig-tests] setting up the pinned Verilator and Spike in tools/ (log: $OUT/install-tools.log)"
    set +u
    { source "$ROOT/verif/regress/install-verilator.sh" && source "$ROOT/verif/regress/install-spike.sh"; } \
      > "$OUT/install-tools.log" 2>&1 || { echo "[sdtrig-tests] tool setup FAILED"; tail -20 "$OUT/install-tools.log"; exit 1; }
    set -u
    MAKE_RISCV=$SPIKE_INSTALL_DIR
  else
    MAKE_RISCV=$RISCV
  fi
  echo "[sdtrig-tests] building $TARGET with $(verilator --version 2>/dev/null | head -1) (log: $OUT/build.log)"
  rm -rf "$OUT/sim"
  (cd "$ROOT" && eval make verilate RISCV='"$MAKE_RISCV"' ${SPIKE_INSTALL_DIR:+SPIKE_INSTALL_DIR='"$SPIKE_INSTALL_DIR"'} \
     target='"$TARGET"' ver-library='"$OUT/sim"' "${MAKE_ARGS:-}") > "$OUT/build.log" 2>&1
  [ -x "$SIM" ] || { echo "[sdtrig-tests] build FAILED"; grep -E "%Error|error:" "$OUT/build.log" | head -20; exit 1; }
fi
[ -x "$SIM" ] || { echo "[sdtrig-tests] no model at $SIM (build it without SKIP_BUILD=1)"; exit 1; }

# Run each program under a wall-clock watchdog (SIGKILL: on SIGTERM the harness
# reports a misleading "*** SUCCESS ***")
run() {
  local t=$1 d=$OUT/runs/$1 th pid secs=0
  rm -rf "$d" && mkdir -p "$d"
  th=0x$("$READELF" -Ws "$OUT/elf/$t.elf" | awk '$8=="tohost" {print $2}')
  (cd "$d" && exec "$SIM" +time_out="$TIMEOUT" -p "$OUT/elf/$t.elf" +tohost_addr="$th") \
    > "$d/run.log" 2>&1 &
  pid=$!
  while kill -0 $pid 2>/dev/null; do
    if [ $secs -ge "$WALL_TIMEOUT" ]; then
      kill -KILL $pid 2>/dev/null
      wait $pid 2>/dev/null
      echo "*** [sdtrig-tests] killed after ${WALL_TIMEOUT}s of wall-clock time" >> "$d/run.log"
      echo killed > "$d/status"
      return
    fi
    sleep 1; secs=$((secs + 1))
  done
  wait $pid
  echo $? > "$d/status"
}
echo "[sdtrig-tests] running on $JOBS job(s)"
for t in $TESTS; do
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 0.2; done
  run "$t" 2>/dev/null &
done
wait

# Report
PASS=0; FAIL=0
for t in $TESTS; do
  L=$OUT/runs/$t/run.log
  res=$(grep -ao "\*\*\* [A-Z]* \*\*\* (tohost = [0-9]*)" "$L" | head -1)
  st=$(cat "$OUT/runs/$t/status" 2>/dev/null || echo "?")
  if echo "$res" | grep -q SUCCESS && [ "$st" = 0 ]; then
    PASS=$((PASS + 1)); printf "%-28s PASS\n" "$t"
  else
    FAIL=$((FAIL + 1)); printf "%-28s FAIL  %s (status %s)\n" "$t" "${res:-no result}" "$st"
  fi
done
echo "[sdtrig-tests] $PASS passed, $FAIL failed (logs: $OUT/runs/<test>/run.log)"
[ $FAIL = 0 ]
