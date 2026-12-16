#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
verify() {
    sha256sum --check --quiet s3/sim.sha256
    sha256sum --check --quiet s3/synth.sha256
    echo "Verified $(wc -l <s3/sim.sha256) simulation and $(wc -l <s3/synth.sha256) synthesis inputs"
}
case "${1:-check}" in
check) verify ;;
lint)
    verify
    "${VERILATOR:-verilator}" --lint-only --timing -f s3/sim.f --top-module testharness \
        --unroll-count 1024 -Wno-BLKANDNBLK -Wno-LITENDIAN -Wno-CASEINCOMPLETE \
        -Wno-COMBDLY -Wno-CMPCONST -Wno-WIDTH -Wno-WIDTHCONCAT -Wno-UNSIGNED \
        -Wno-UNOPTFLAT -Wno-MODDUP -Wno-PINMISSING -Wno-fatal
    ;;
elaborate)
    verify
    "${YOSYS:-yosys}" -m slang -s s3/read.ys
    ;;
ppa)
    verify
    eda=$(realpath "${S3_EDA:?Set S3_EDA to the EDA directory documented in README.md}")
    y="$eda/oss-cad-suite/bin/yosys"
    sta="$eda/usr/bin/sta"
    test -x "$y" && test -x "$sta" && test -s "$eda/cells.lib" || exit 2
    mkdir -p build
    out=$(mktemp -d "$root/build/s3-XXXXXXXX")
    echo "Outputs in $out/synth/S3"
    mkdir -p "$out/synth/S3/scratch"
    ln -s "$eda" "$out/eda"
    cp s3/flow/{abc.constr,abc.scr,unitmap.v} "$out/"
    cd "$out/synth/S3"
    ln -s "$root/hw" hw
    ln -s "$root/s3" s3
    cp s3/read.ys .
    export TMPDIR="$PWD/scratch" LC_ALL=C
    "$y" -m slang -s s3/flow/logic.ys >logic.log 2>&1
    "$y" -s s3/flow/unitmap.ys >unit.log 2>&1
    "$y" -s s3/flow/map3.ys >map3.log 2>&1
    "$sta" -no_init -exit s3/flow/timing.tcl >sta2.log 2>&1
    export SLACK=$(awk '/^worst slack /{print $3}' sta2.log)
    test -n "$SLACK"
    "$sta" -no_init -exit s3/flow/sweep.tcl >sweep.log 2>&1
    if grep -q '^Error' sta2.log sweep.log; then exit 3; fi
    grep 'Chip area' area3.txt
    grep -E '^BOUND |^worst slack |^tns ' sweep.log
    ;;
*) echo "Usage: bash s3/run.sh {check|lint|elaborate|ppa}" >&2; exit 2 ;;
esac
