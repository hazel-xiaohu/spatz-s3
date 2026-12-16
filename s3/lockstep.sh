#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
obj=$(mktemp -d "$PWD/build/lockstep-XXXXXXXX")
export TMPDIR="$obj"
"${VERILATOR:-verilator}" --binary --timing -j 6 --Mdir "$obj" -f s3/sim.f \
    s3/verification/ref_vsldu.sv s3/verification/lockstep.sv --top-module lockstep \
    -Wno-fatal -Wno-WIDTH -Wno-MODDUP -Wno-UNOPTFLAT -Wno-PINMISSING \
    -Wno-LITENDIAN -Wno-BLKANDNBLK --unroll-count 1024
for seed in 42 1977 12345;do
    "$obj/Vlockstep" "+verilator+seed+$seed"
done
