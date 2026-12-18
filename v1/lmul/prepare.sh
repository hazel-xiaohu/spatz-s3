#!/bin/bash
set -eo pipefail
source /output/spatz-klu/env.sh
root=$(cd "$(dirname "$0")/../.." && pwd)
g=$(dirname "$(realpath "$1")")
mkdir -p "$root/build/bench"
cd "$root/build/bench"
export TMPDIR=$PWD
K=${KLU_FIXTURE:-/output/spatz-gmacs-v2/build/klu-range.BO6Zv49S}
# Reuse the verified reset-only TCDM fixture loader with this RTL archive.
sed -e "s@^T=.*@T=$root/hw/ip/snitch_test/src@" -e 's/^for version in .*/for version in rtl; do/' -e "s@^    g=.*@    g=$g@" /output/spatz-gmacs-v3.1-lab/preload.sh > prepare.sh
bash prepare.sh
for b in 32 64; do for m in 1 2 4 8; do
 tag=b${b}m$m
 clang --target=riscv32-unknown-elf -march=rv32imafdv -mabi=ilp32d -mcmodel=medany -mno-relax -ffreestanding -O2 -fno-vectorize -fno-slp-vectorize -DBITS=$b -DUPDATE=__riscv_gmacs_update_f${b}m$m -I"$root/v1" -c "$root/v1/lmul/replay.c" -o "$tag.o"
 riscv64-unknown-elf-ld -melf32lriscv --no-relax -T "$P/link.ld" "$K/fp$b/start.o" "$tag.o" -o "$tag.elf"
 llvm-objdump --mattr=+v -d "$tag.elf" > "$tag.dis"
done; done
sha256sum rtl/preload/pair *.elf > binaries.sha256
