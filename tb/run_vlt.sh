#!/usr/bin/env bash
# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
# viterbi_lite: model self-check, then RTL bit-exact against the model (Verilator >= 5, numpy).
# Usage: tb/run_vlt.sh [frames=60] [seeds="11 12 13"]
#   VL_BUILD (default build/vlt) holds the build and the vectors; VL_L (default 44) is the block length.
set -euo pipefail
IP=$(cd "$(dirname "$0")/.." && pwd)
B=${VL_BUILD:-$IP/build/vlt}; mkdir -p "$B"
FR=${1:-60}; SEEDS=${2:-"11 12 13"}
PY=${PYTHON:-python3}
VL_L=${VL_L:-44}
"$PY" "$IP/model/test_vl_ref.py" --quick
verilator --binary --timing -j 0 -Wno-fatal -Wno-WIDTH --top-module tb_viterbi_lite -GL=$VL_L \
  -Mdir "$B/obj" -o sim "$IP/src/viterbi_lite.sv" "$IP/tb/tb_viterbi_lite.sv" >"$B/build.log"
fail=0
for s in $SEEDS; do
  "$PY" "$IP/model/gen_vectors.py" "$B/vec_$s" --frames "$FR" --seed "$s" --L "$VL_L" >/dev/null
  for g in 0 50 90; do
    r=$("$B/obj/sim" +VEC="$B/vec_$s" +GAP=$g +SEED=$s | grep -E "^(PASS|FAIL)")
    echo "seed=$s gap=$g: $r"; [[ $r == PASS* ]] || fail=1
  done
done
exit $fail
