#!/usr/bin/env python3
# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
"""Why L = 44: bit and frame error rate of the block traceback from state 0 for several block
lengths L (depth T = 3L), against a decoder that traces back 84 steps from the best state at
every step (the usual configuration, and what a register-exchange decoder of depth 84 gives).
All decoders share the same add-compare-select decisions, so only the survivor handling differs.
Independent frames, vectorised over the frames; a frame is in error if any of its bits is.
Run: python3 model/depth_sweep.py [--rounds 10] [--L 36 40 44 48]
"""
import argparse
import numpy as np
from vl_ref import OUT_A, OUT_B, P0, P1, A0, B0, A1, B1, PUNCT, NS

ap = argparse.ArgumentParser()
ap.add_argument("--rounds", type=int, default=10, help="x 400 frames per point")
ap.add_argument("--L", type=int, nargs="+", default=[36, 40, 44, 48])
ap.add_argument("--bits", type=int, default=2000, help="bits per frame")
a = ap.parse_args()
POINTS = [("1/2", 0.5), ("1/2", 1.5), ("2/3", 2.5), ("2/3", 3.5), ("3/4", 3.5), ("3/4", 4.5), ("5/6", 5.0), ("5/6", 6.0)]
B, SKIP = 400, 200
N = SKIP + a.bits + 5 * max(a.L + [17])


def run(rate, snr, rng):
    u = rng.integers(0, 2, (B, N))
    reg = np.zeros(B, dtype=np.int64)
    ca = np.empty((B, N), np.int64); cb = np.empty((B, N), np.int64)
    for k in range(N):
        ca[:, k] = OUT_A[reg, u[:, k]]; cb[:, k] = OUT_B[reg, u[:, k]]
        reg = (u[:, k] << 5) | (reg >> 1)
    pa, pb = PUNCT[rate]
    ea = np.array([pa[i % len(pa)] == 0 for i in range(N)]); eb = np.array([pb[i % len(pb)] == 0 for i in range(N)])
    sigma = np.sqrt(1 / (2 * 10 ** (snr / 10)))
    q = lambda c: np.clip(np.round(3.5 - ((1 - 2 * c) + sigma * rng.standard_normal(c.shape)) * 2.0), 0, 7).astype(np.int64)
    s0, s1 = q(ca), q(cb)
    pm = np.full((B, NS), 32, np.int64); pm[:, 0] = 0
    dec = np.empty((N, B, NS), np.uint8)
    best = np.empty((N, B), np.int64)
    for k in range(N):
        a0 = np.where(ea[k], 0, s0[:, k])[:, None]; a1 = np.where(ea[k], 0, 7 - s0[:, k])[:, None]
        b0 = np.where(eb[k], 0, s1[:, k])[:, None]; b1 = np.where(eb[k], 0, 7 - s1[:, k])[:, None]
        m0 = pm[:, P0] + np.where(A0, a1, a0) + np.where(B0, b1, b0)
        m1 = pm[:, P1] + np.where(A1, a1, a0) + np.where(B1, b1, b0)
        sel = m1 < m0
        dec[k] = sel
        pm = np.where(sel, m1, m0); pm -= pm.min(axis=1, keepdims=True)
        best[k] = np.argmin(pm, axis=1)
    bidx = np.arange(B)
    win = slice(SKIP, SKIP + a.bits)
    res = {}
    # reference: 84 steps back from the best state, at every step
    D = 84
    s = best[D - 1:].copy()
    for j in range(D - 1):
        t = np.arange(D - 1 - j, N - j)
        s = ((s & 31) << 1) | dec[t[:, None], bidx[None, :], s]
    e = ((s >> 5).T != u[:, :N - D + 1])[:, win]
    res["best84"] = (int(e.sum()), int(e.any(axis=1).sum()))
    for L in a.L:
        nb = (N - 3 * L) // L
        ends = (np.arange(nb) + 4) * L - 1
        s = np.zeros((nb, B), np.int64)
        out = np.empty((B, nb * L), np.int64)
        for j in range(4 * L):
            if j >= 3 * L:
                out[:, np.arange(nb) * L + (4 * L - 1 - j)] = (s >> 5).T
            s = ((s & 31) << 1) | dec[(ends - j)[:, None], bidx[None, :], s]
        e = (out != u[:, :nb * L])[:, win]
        res[L] = (int(e.sum()), int(e.any(axis=1).sum()))
    return res


rng = np.random.default_rng(5)
cols = ["best84"] + a.L
print(f"{a.rounds * B} frames of {a.bits} bits per point; per decoder: bit errors / frame errors")
print("rate  dB    " + "  ".join(f"{('L=' + str(c)) if c != 'best84' else c:>12}" for c in cols))
for rate, snr in POINTS:
    tot = {c: [0, 0] for c in cols}
    for _ in range(a.rounds):
        r = run(rate, snr, rng)
        for c in cols:
            tot[c][0] += r[c][0]; tot[c][1] += r[c][1]
    print(f"{rate}  {snr:4.1f}  " + "  ".join(f"{tot[c][0]:6d} /{tot[c][1]:4d}" for c in cols), flush=True)
