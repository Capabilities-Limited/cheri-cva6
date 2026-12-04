#!/usr/bin/env bash
# Copyright 2026 Capabilities Limited.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
#
# Runs the basic RVY (CHERI RISC-V) tests (verif/tests/basic-rvy-tests, a submodule of
# https://github.com/arichardson/basic-rvy-tests) on the Verilator test harness.
#
# The tests are built for RV64 and RVY v0.9.10 (the version CVA6-CHERI implements). The list of
# tests, and which XLENs and versions each applies to, is read from the suite's src/meson.build.
# Each test reports a single exit code through HTIF tohost (0 = pass, otherwise the number of the
# failing case), and prints a TAP stream on the console (HTIF and the UART), which this script
# keeps in each run.log and uses to name the failing cases.
#
# The model is built with the Verilator and Spike (for fesvr) versions the repository pins, which
# verif/regress/install-verilator.sh and install-spike.sh build into tools/ the first time (this
# takes a while), as the other regression scripts do. Older Verilators, such as the 5.020 packaged
# by Ubuntu 24.04, cannot build the design.
#
# The model's fesvr headers and libraries then both come from tools/spike, whatever $RISCV holds
# (a fesvr of another Spike version in $RISCV can corrupt the heap when the simulator exits).
#
# Usage (from anywhere in the repository):
#   verif/regress/rvy-tests.sh [test-name ...]
# With no test names, every applicable test is run.
# Optional environment:
#   TARGET        configuration (default cv64a6_imafdczcheri_sv39_hpdcache_wb)
#   OUT           output directory (default build/rvy-tests)
#   RVY_CLANG     bare-metal RISC-V clang (default: clang on PATH, then Homebrew's llvm)
#   RVY_LD        linker for clang --ld-path (default: ld.lld if found, else riscv64-unknown-elf-ld)
#   RVY_TIMEOUT   simulated cycles before a test is considered hung (default 5000000)
#   RVY_WALL_TIMEOUT  seconds of wall-clock time before a simulator is killed (default 300), so
#                 that one that breaks (e.g. hangs on exit) cannot run forever
#   JOBS          tests run in parallel (default: number of CPUs)
#   SKIP_BUILD=1  reuse the model already built in $OUT/sim
#   RVY_SYSTEM_TOOLS=1  use the verilator on PATH and the fesvr in $RISCV (or MAKE_ARGS) instead
#                 of the pinned versions in tools/; RISCV must then be set
#   MAKE_ARGS     extra arguments for "make verilate", evaluated by the shell so that values
#                 can be quoted (e.g. MAKE_ARGS='sim-c-files="a.cpp b.cc"' for a local fesvr)

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SUITE=$ROOT/verif/tests/basic-rvy-tests
SRC=$SUITE/src
if [ "${RVY_SYSTEM_TOOLS:-0}" = 1 ]; then
  : "${RISCV:?RISCV must point at the install prefix of fesvr with RVY_SYSTEM_TOOLS=1}"
fi
TARGET=${TARGET:-cv64a6_imafdczcheri_sv39_hpdcache_wb}
OUT=${OUT:-$ROOT/build/rvy-tests}
TIMEOUT=${RVY_TIMEOUT:-5000000}
WALL_TIMEOUT=${RVY_WALL_TIMEOUT:-300}
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}
CHERI_VERSION=0.9.10
XLEN=64
SIM=$OUT/sim/Variane_testharness

[ -f "$SRC/meson.build" ] || {
  echo "[rvy-tests] $SUITE is empty: run git submodule update --init verif/tests/basic-rvy-tests"
  exit 1
}

# Toolchain: any clang with the RISC-V backend (the tests emit RVY instructions with .insn)
CLANG=${RVY_CLANG:-}
if [ -z "$CLANG" ]; then
  for c in clang /opt/homebrew/opt/llvm/bin/clang /usr/local/opt/llvm/bin/clang; do
    if command -v "$c" > /dev/null && "$c" --print-targets 2>/dev/null | grep -q riscv64; then
      CLANG=$c; break
    fi
  done
fi
[ -n "$CLANG" ] || { echo "[rvy-tests] no clang with RISC-V support found (set RVY_CLANG)"; exit 1; }
LD=${RVY_LD:-}
if [ -z "$LD" ]; then
  LD=$(command -v ld.lld || command -v "$(dirname "$(command -v "$CLANG")")/ld.lld" ||
       command -v riscv64-unknown-elf-ld || true)
fi
[ -n "$LD" ] || { echo "[rvy-tests] no linker found (set RVY_LD to ld.lld or riscv64-unknown-elf-ld)"; exit 1; }
READELF=$(command -v llvm-readelf || command -v "$(dirname "$(command -v "$CLANG")")/llvm-readelf" ||
          command -v riscv64-unknown-elf-readelf || true)
[ -n "$READELF" ] || { echo "[rvy-tests] no readelf found (llvm-readelf or riscv64-unknown-elf-readelf)"; exit 1; }

# Tests: those in src/meson.build that apply to this XLEN and CHERI version
ALL_TESTS=$(python3 - "$SRC/meson.build" "$XLEN" "$CHERI_VERSION" <<'EOF'
import re, sys
text = open(sys.argv[1]).read()
xlen, ver = int(sys.argv[2]), sys.argv[3]
vkey = lambda v: tuple(int(x) for x in v.split('.'))
body = text[text.index('rvy_tests = ['):]
body = body[:re.search(r"^\s*\]\s*$", body, re.M).start()]
body = re.sub(r"#[^\n]*", "", body)
for entry in body.split("{'name':")[1:]:
    name = re.match(r"\s*'([^']+)'", entry).group(1)
    opts = entry
    xl = re.search(r"'xlens':\s*\[([^\]]*)\]", opts)
    if xl and xlen not in [int(x) for x in re.findall(r'\d+', xl.group(1))]:
        continue
    cv = re.search(r"'cheri_versions':\s*\[([^\]]*)\]", opts)
    if cv and ver not in re.findall(r"'([^']+)'", cv.group(1)):
        continue
    mv = re.search(r"'min_version':\s*'([^']+)'", opts)
    if mv and vkey(ver) < vkey(mv.group(1)):
        continue
    print(name)
EOF
) || exit 1
[ -n "$ALL_TESTS" ] || { echo "[rvy-tests] could not read the test list from $SRC/meson.build"; exit 1; }
if [ $# -gt 0 ]; then TESTS="$*"; else TESTS=$ALL_TESTS; fi

# Build the test ELFs.
# Workaround: NEXT_TEST emits 8-byte .tapnames entries but nothing aligns the section, so it can
# land at an odd address. QEMU and Sail accept the misaligned loads that read it; CVA6 traps,
# which breaks the TAP report and hangs the test. Link with a copy of link.ld that aligns it.
mkdir -p "$OUT/elf"
sed 's/^\( *\.tapnames\) *: *{/\1 ALIGN(8) : {/' "$SRC/link.ld" > "$OUT/elf/link.ld"
grep -q "\.tapnames ALIGN(8)" "$OUT/elf/link.ld" || { echo "[rvy-tests] could not align .tapnames in $SRC/link.ld"; exit 1; }
echo "[rvy-tests] building $(echo $TESTS | wc -w | tr -d ' ') test(s) for RV$XLEN, RVY v$CHERI_VERSION (clang: $CLANG, linker: $LD)"
for t in $TESTS; do
  [ -f "$SRC/$t.S" ] || { echo "[rvy-tests] no test $t"; exit 1; }
  "$CLANG" --target=riscv$XLEN -march=rv${XLEN}g -mno-relax -DCHERI_0910 -nostdlib -static \
    --ld-path="$LD" -Wl,-T,"$OUT/elf/link.ld" \
    "$SRC/$t.S" "$SRC/console.S" -o "$OUT/elf/$t.elf" > "$OUT/elf/$t.log" 2>&1 ||
    { echo "[rvy-tests] failed to build $t:"; cat "$OUT/elf/$t.log"; exit 1; }
done

# Build the model
if [ "${SKIP_BUILD:-0}" != 1 ]; then
  if [ "${RVY_SYSTEM_TOOLS:-0}" != 1 ]; then
    # The install scripts put the pinned Verilator first on PATH, and Spike (with fesvr) in
    # tools/spike, where the Makefile looks for it. They are not written for `set -u`.
    echo "[rvy-tests] setting up the pinned Verilator and Spike in tools/ (log: $OUT/install-tools.log)"
    set +u
    export NUM_JOBS=${NUM_JOBS:-$JOBS}
    { source "$ROOT/verif/regress/install-verilator.sh" && source "$ROOT/verif/regress/install-spike.sh"; } \
      > "$OUT/install-tools.log" 2>&1 || { echo "[rvy-tests] tool setup FAILED"; tail -20 "$OUT/install-tools.log"; exit 1; }
    set -u
    cd "$ROOT"
    # fesvr headers and libraries from the pinned Spike only: the Makefile searches $(RISCV) first
    MAKE_RISCV=$SPIKE_INSTALL_DIR
  else
    MAKE_RISCV=$RISCV
  fi
  echo "[rvy-tests] using $(verilator --version 2>/dev/null | head -1)"
  echo "[rvy-tests] building $TARGET (log: $OUT/build.log)"
  rm -rf "$OUT/sim"
  (cd "$ROOT" && eval make verilate RISCV='"$MAKE_RISCV"' ${SPIKE_INSTALL_DIR:+SPIKE_INSTALL_DIR='"$SPIKE_INSTALL_DIR"'} \
     target='"$TARGET"' ver-library='"$OUT/sim"' \
     "${MAKE_ARGS:-}") > "$OUT/build.log" 2>&1
  [ -x "$SIM" ] || { echo "[rvy-tests] build FAILED"; grep -E "%Error|error:" "$OUT/build.log" | head -20; exit 1; }
fi
[ -x "$SIM" ] || { echo "[rvy-tests] no model at $SIM (build it without SKIP_BUILD=1)"; exit 1; }

# Run
# Each simulator runs under a wall-clock watchdog (no `timeout` on macOS). How it ended goes in
# <run dir>/status: its exit status, or "killed" / "killed-after-success" if the watchdog had to
# stop it (before or after the test reported its result). The watchdog uses SIGKILL: on SIGTERM
# the harness reports a misleading "*** SUCCESS ***" with no test result.
run() {
  local t=$1 d=$OUT/runs/$1 th pid secs=0 st
  rm -rf "$d" && mkdir -p "$d"
  th=0x$("$READELF" -Ws "$OUT/elf/$t.elf" | awk '$8=="tohost" {print $2}')
  (cd "$d" && exec "$SIM" +time_out="$TIMEOUT" -p "$OUT/elf/$t.elf" +tohost_addr="$th") \
    > "$d/run.log" 2>&1 &
  pid=$!
  while kill -0 $pid 2>/dev/null; do
    if [ $secs -ge "$WALL_TIMEOUT" ]; then
      if grep -aq "\*\*\* SUCCESS \*\*\*" "$d/run.log"; then st=killed-after-success; else st=killed; fi
      kill -KILL $pid 2>/dev/null
      wait $pid 2>/dev/null
      echo "*** [rvy-tests] killed after ${WALL_TIMEOUT}s of wall-clock time" >> "$d/run.log"
      echo $st > "$d/status"
      return
    fi
    sleep 1; secs=$((secs + 1))
  done
  wait $pid; st=$?
  echo $st > "$d/status"
}
echo "[rvy-tests] running on $JOBS job(s)"
for t in $TESTS; do
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 0.2; done
  run "$t" 2>/dev/null &   # no job-termination messages from killed simulators
done
wait

# Report
PASS=0; FAIL=0
for t in $TESTS; do
  L=$OUT/runs/$t/run.log
  res=$(grep -ao "\*\*\* [A-Z]* \*\*\* (tohost = [0-9]*)" "$L" | head -1)
  code=$(echo "$res" | sed -n 's/.*tohost = \([0-9]*\).*/\1/p')
  st=$(cat "$OUT/runs/$t/status" 2>/dev/null || echo "?")
  if echo "$res" | grep -q SUCCESS && [ "$st" = 0 ]; then
    PASS=$((PASS + 1)); printf "%-34s PASS\n" "$t"
  else
    FAIL=$((FAIL + 1))
    if echo "$res" | grep -q SUCCESS; then
      # the test passed, but the simulator did not exit cleanly (e.g. crashed or hung on exit)
      case $st in
        killed-after-success) why="test passed, but the simulator hung afterwards (killed after ${WALL_TIMEOUT}s)" ;;
        *) why="test passed, but the simulator exited with status $st" ;;
      esac
    else
      case $code in
        "") [ "$st" = killed ] && why="killed after ${WALL_TIMEOUT}s of wall-clock time" ||
              why="no result (simulator exit status $st)" ;;
        2147483647) why="timed out after $TIMEOUT cycles" ;;
        *) why="failing case $code" ;;  # the harness prints tohost >> 1
      esac
    fi
    printf "%-34s FAIL  %s\n" "$t" "$why"
    grep -a "^not ok\|^# FAIL" "$L" | sed 's/^/                                     /' | head -5
  fi
done
echo "[rvy-tests] $PASS passed, $FAIL failed (logs: $OUT/runs/<test>/run.log)"
[ $FAIL = 0 ]
