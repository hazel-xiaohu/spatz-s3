#!/usr/bin/env bash
# From a configured Snitch simulation environment, or supply an existing V1
# testharness executable as the first argument. Always rebuild all test ELFs.
set -eo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
if [ -n "${V1_ENV:-}" ]; then source "$V1_ENV"; cd "$root"; fi
mkdir -p build
D=$(mktemp -d "$root/build/gmacs-v1.XXXXXXXX")
echo "V1 work directory: $D"
export TMPDIR="$D"
bash s3/run.sh check
if [ "$#" -eq 0 ]; then
  # Only the generic Snitch C++ harness objects and FESVR come from work-vlt.
  # Generate the complete design (including the monitor) from this revision.
  W=${V1_WORK_VLT:-${C:?set C or V1_WORK_VLT}/work-vlt}
  T=$root/hw/ip/snitch_test/src
  V=${VERILATOR_ROOT:?set VERILATOR_ROOT}/include
  mkdir -p "$D/vlt"
  build_pair() {
    verilator --Mdir "$D/vlt" -f s3/sim.f -DSNITCH_ENABLE_PERF s3/verification/clock.sv s3/verification/monitor.sv \
  -Wno-BLKANDNBLK -Wno-LITENDIAN -Wno-CASEINCOMPLETE -Wno-COMBDLY -Wno-CMPCONST -Wno-WIDTH -Wno-WIDTHCONCAT -Wno-UNSIGNED -Wno-UNOPTFLAT -Wno-MODDUP -Wno-PINMISSING -Wno-fatal --unroll-count 1024 --timing -CFLAGS "-std=c++17 -fcoroutines" -j "${JOBS:-14}" --cc --build --top-module testharness
    cd "$D"
    g++ -O2 -std=c++17 -fcoroutines -I$W/riscv-isa-sim -I$D/vlt -I$V -I$V/vltstd -I$T -c "$T/verilator_lib.cc" -o tb.o
    g++ -L $W/lib -o pair $W/tb/common_lib.o tb.o $W/tb/tb_bin.o $W/test/uartdpi/uartdpi.o $W/test/bootdata.o $W/vlt/{verilated,verilated_timing,verilated_threads,verilated_dpi,verilated_vcd_c}.o vlt/Vtestharness__ALL.a -lpthread -lfesvr -lutil -latomic
  }
  (build_pair) > "$D/build.log" 2>&1
  pair="$D/pair"
else
  pair=$(realpath "$1")
fi
python3 v1/build_tests.py "$D/elf"
python3 v1/integration.py "$D/elf"
python3 v1/check_traces.py "$D" "$pair"
echo "Results: $D/v1_custom.csv"
