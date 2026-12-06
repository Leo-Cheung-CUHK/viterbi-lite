#!/usr/bin/env python3
# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
"""Generate viterbi_lite RTL test vectors from the bit-true model (vl_ref.py).

<outdir>/in.txt  : "F <n>" per frame, then n lines "<sym0> <sym1> <erase>"
<outdir>/exp.txt : "F <m>" per frame, then m lines "<bit>", m = max(0, n - LAT), LAT = 5L + 2
Frame mix: noisy AWGN frames at every 802.11 rate, uniform-random symbols, constant symbols
(maximal metric ties), all-erased / strongest mix, and short frames (<= LAT inputs: no output).
Usage: gen_vectors.py <outdir> [--frames N] [--seed S] [--L 44]
"""
import argparse
import os
import numpy as np
from vl_ref import ViterbiLiteRef, channel, PUNCT, L_DEFAULT

ap = argparse.ArgumentParser()
ap.add_argument("outdir")
ap.add_argument("--frames", type=int, default=40)
ap.add_argument("--seed", type=int, default=1)
ap.add_argument("--L", type=int, default=L_DEFAULT)
a = ap.parse_args()
rng = np.random.default_rng(a.seed)
dec = ViterbiLiteRef(L=a.L)
os.makedirs(a.outdir, exist_ok=True)

frames = []
rates = list(PUNCT)
for f in range(a.frames):
    kind = f % 8
    n = int(rng.integers(dec.LAT + 1, 2400))
    if kind <= 3:          # noisy coded frames
        u = rng.integers(0, 2, n)
        s0, s1, er = channel(u, float(rng.uniform(-2, 6)), rates[f % 4], rng=rng)
    elif kind == 4:        # garbage
        s0, s1 = rng.integers(0, 8, n), rng.integers(0, 8, n)
        er = rng.integers(0, 4, n)
    elif kind == 5:        # constant -> many metric ties
        c = int(rng.integers(0, 8))
        s0 = np.full(n, c); s1 = np.full(n, c); er = np.zeros(n, int)
    elif kind == 6:        # all erased / strongest mix
        s0 = rng.choice([0, 7], n); s1 = rng.choice([0, 7], n)
        er = np.where(rng.random(n) < 0.5, 3, 0)
    else:                  # short frame, no output expected
        n = int(rng.integers(1, dec.LAT + 1))
        s0, s1 = rng.integers(0, 8, n), rng.integers(0, 8, n); er = rng.integers(0, 4, n)
    frames.append((np.asarray(s0), np.asarray(s1), np.asarray(er)))

nout = 0
with open(f"{a.outdir}/in.txt", "w") as fi, open(f"{a.outdir}/exp.txt", "w") as fe:
    for s0, s1, er in frames:
        outs = dec.run(s0, s1, er)
        fi.write(f"F {len(s0)}\n")
        fi.writelines(f"{x} {y} {e}\n" for x, y, e in zip(s0, s1, er))
        fe.write(f"F {len(outs)}\n")
        fe.writelines(f"{b}\n" for b in outs)
        nout += len(outs)
print(f"{len(frames)} frames, {sum(len(f[0]) for f in frames)} inputs, {nout} outputs -> {a.outdir}")
