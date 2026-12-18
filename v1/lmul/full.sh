#!/bin/bash
# Run complete SuiteSparse KLU on the existing pinned S3 bare-metal fixtures.
set -eo pipefail
source /output/spatz-klu/env.sh
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
pair=$(realpath "$1")
A=$root/build/full
mkdir -p "$A"
export TMPDIR=$A
K=${KLU_FIXTURE:-/output/spatz-gmacs-v2/build/klu-range.BO6Zv49S}
ss=/output/ara-klu/src
for b in 32 64; do
 d=$K/fp$b
 if [[ $b == 32 ]]; then inc=(-I/output/klu-study/fp32 -DSINGLE); else inc=(-I"$ss/KLU/Include"); fi
 flags=(--target=riscv32-unknown-elf --sysroot="$LLVM_INSTALL_DIR/riscv64-unknown-elf"
        -march=rv32imafdv -mabi=ilp32d -mcmodel=medany -mno-relax -O2
        -ffp-contract=off -fno-strict-aliasing -fno-vectorize -fno-slp-vectorize
        -ffunction-sections -fdata-sections -DNDEBUG -DNTIMER -DNPRINT= -DNCHOLMOD
        -I"$ss/SuiteSparse_config" -I"$ss"/{AMD,BTF,COLAMD}/Include "${inc[@]}")
 # Generate separate copies, never edit the pinned KLU build.
 for m in 1 2 4 8; do
    t=$A/m$m/fp$b/gmacs
    mkdir -p "$t"
    sed -e 's/gmacs_range.h/gmacs_v1.h/' -e "s/gmacs_range_f${b}_unchecked/__riscv_gmacs_update_f${b}m$m/" -e '/No copy, software VL or batch loop/d' "$d/gmacs/klu_kernel.c" > "$t/klu_kernel.c"
    grep __riscv_gmacs_update "$t/klu_kernel.c"
    clang "${flags[@]}" -I"$root/v1" -c "$t/klu_kernel.c" -o "$t/kernel.o"
    for mat in west0067 demo rajat14 rajat05; do
       o=$t/$mat
       mkdir -p "$o/logs"
       driver=$d/$mat/driver.o
       if [[ $mat == rajat* ]]; then driver=/output/spatz-gmacs-v3-lab/elf/fp$b/gmacs/$mat/driver.o; fi
       riscv64-unknown-elf-ld -m elf32lriscv --no-relax --gc-sections -T "$P/link.ld" "$d/start.o" "$d/port.o" "$driver" "$t/kernel.o" "$d/common.a" -o "$o/klu.elf"
       llvm-nm -n -S "$o/klu.elf" > "$o/nm"
       llvm-objdump --mattr=+v -d "$o/klu.elf" > "$o/klu.dis"
    done
 done
done
test -x "$pair"
export pair
ulimit -c 0
printf '%s\n' "$A"/m*/fp*/gmacs/{west0067,demo,rajat14,rajat05} | xargs -P 24 -n1 bash -c 'cd "$0"; timeout 2600 "$pair" +permissive +max_tick=6000000 +permissive-off "$PWD/klu.elf" >sim.log 2>&1 && grep -Fq "[SUCCESS]" sim.log && echo "PASS $0"'
python3 -B v1/lmul/full.py
