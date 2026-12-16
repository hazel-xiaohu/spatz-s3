#!/usr/bin/env bash
# Compile the mock packages only with the two isolated GMACS modules.
set -eo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
d=$(mktemp -d "$PWD/build/range-stalls.XXXXXXXX")
echo "$d"
export TMPDIR="$d"
verilator --binary -j 8 --timing --assert --Mdir "$d/obj" --top-module range_stalls v2/range_stalls.sv hw/ip/spatz_vpu/hw/src/spatz_gmacs_{range,v1}.sv > "$d/build.log" 2>&1 || { tail -30 "$d/build.log"; exit 1; }
ulimit -c 0
"$d/obj/Vrange_stalls"
"$d/obj/Vrange_stalls" +queued
