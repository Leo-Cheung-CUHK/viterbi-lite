#!/usr/bin/env python3
# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
"""Self-checks for vl_ref.py.

1. Block traceback == an independent decoder (survivor_decode below) that maximises
   correlation metrics and keeps the survivor paths by register exchange, at every 802.11
   rate (erasures), on noisy, random, constant (tie) and erased input, for several L.
2. Path metric spread stays within the bound of the spec (102), and add-compare-select with
   8-bit modulo metrics, as the RTL does it, takes the same decisions.
3. Noise-free frames decode without error at every rate; AWGN BER of the hard output falls
   with SNR (sanity, printed).
Run: python3 model/test_vl_ref.py [--quick]
"""
import sys
import numpy as np
from vl_ref import (ViterbiLiteRef, acs, channel, encode, sym_costs, PUNCT, NS, P0, P1, U_OF_N,
                    A0, B0, A1, B1, L_DEFAULT)

QUICK = "--quick" in sys.argv
rng = np.random.default_rng(2026)
fails = 0


def check(name, ok, extra=""):
    global fails
    print(f"{'PASS' if ok else 'FAIL'}  {name} {extra}")
    fails += 0 if ok else 1


def survivor_decode(s0, s1, er, L, init_penalty=64):
    """Independent implementation: channel values Lc = 7 - 2*sym (0 when erased), metrics
    maximised without normalisation, survivor paths kept as bit histories (register
    exchange). Block b is read from the survivor of state 0 after step (b+4)*L-1."""
    n = len(s0)
    pm = np.full(NS, -init_penalty, dtype=np.int64); pm[0] = 0
    hist = np.zeros((NS, 4 * L), dtype=np.int8)        # column 0 = newest bit
    out = []
    for k in range(n):
        l0 = 0 if er[k] & 1 else 7 - 2 * int(s0[k])
        l1 = 0 if er[k] & 2 else 7 - 2 * int(s1[k])
        m0 = pm[P0] + (1 - 2 * A0) * l0 + (1 - 2 * B0) * l1
        m1 = pm[P1] + (1 - 2 * A1) * l0 + (1 - 2 * B1) * l1
        sel = m1 > m0
        pm = np.maximum(m0, m1)
        hist = np.concatenate([U_OF_N[:, None].astype(np.int8), hist[np.where(sel, P1, P0), :-1]], axis=1)
        if (k + 1) % L == 0 and k + 1 >= 4 * L:
            out.extend(int(x) for x in hist[0, 3 * L:][::-1])   # bits of steps k-4L+1 .. k-3L
    return out[:max(0, n - (5 * L + 2))]


def acs_modulo8(s0, s1, er, init_penalty=32):
    """Decisions with 8-bit wrap-around path metrics and a sign-bit compare, as the RTL."""
    pm = np.full(NS, init_penalty, dtype=np.int64); pm[0] = 0
    dec = np.zeros((len(s0), NS), dtype=np.uint8)
    for k in range(len(s0)):
        ca = sym_costs(s0[k], int(er[k]) & 1)
        cb = sym_costs(s1[k], (int(er[k]) >> 1) & 1)
        m0 = (pm[P0] + np.where(A0, ca[1], ca[0]) + np.where(B0, cb[1], cb[0])) & 255
        m1 = (pm[P1] + np.where(A1, ca[1], ca[0]) + np.where(B1, cb[1], cb[0])) & 255
        sel = ((m1 - m0) & 255) >= 128
        dec[k] = sel
        pm = np.where(sel, m1, m0)
    return dec


n = 600 if QUICK else 2400
cases = []
for rate in PUNCT:
    u = rng.integers(0, 2, n)
    cases.append((f"AWGN 3 dB rate {rate}", channel(u, 3.0, rate, rng=rng)))
cases.append(("uniform random", (rng.integers(0, 8, n), rng.integers(0, 8, n), rng.integers(0, 4, n))))
cases.append(("constant (ties)", (np.full(n, 3), np.full(n, 3), np.zeros(n, int))))
cases.append(("erased / strongest", (rng.choice([0, 7], n), rng.choice([0, 7], n),
                                     np.where(rng.random(n) < 0.5, 3, 0))))

# 1. block traceback == survivor paths by register exchange
for L in ((L_DEFAULT,) if QUICK else sorted({8, 36, L_DEFAULT, 48})):
    dec = ViterbiLiteRef(L=L)
    for name, (s0, s1, er) in cases:
        got = dec.run(s0, s1, er)
        ref = survivor_decode(s0, s1, er, L)
        check(f"L={L}: traceback == survivor paths, {name}", got == ref, f"({len(ref)} bits)")

# 2. metric spread and modulo arithmetic
worst, same = 0, True
for _, (s0, s1, er) in cases:
    d, sp = acs(s0, s1, er)
    worst = max(worst, sp)
    same &= np.array_equal(d, acs_modulo8(s0, s1, er))
check("path metric spread <= 102", worst <= 102, f"(max {worst})")
check("8-bit modulo add-compare-select takes the same decisions", same)

# 3. noise-free and AWGN
dec = ViterbiLiteRef()
for rate in PUNCT:
    u = np.concatenate([rng.integers(0, 2, 500), np.zeros(dec.LAT + 8, int)])
    a, b = encode(u)
    pa, pb = PUNCT[rate]
    ea = np.array([0 if pa[i % len(pa)] else 1 for i in range(len(u))])
    eb = np.array([0 if pb[i % len(pb)] else 1 for i in range(len(u))])
    got = np.array(dec.run(7 * a, 7 * b, ea | (eb << 1)))
    check(f"noise-free rate {rate}", len(got) > 500 and np.array_equal(got, u[:len(got)]), f"({len(got)} bits)")

ber = []
for snr in (-4.0, -2.5, -1.0):
    u = rng.integers(0, 2, 4000 if QUICK else 20000)
    got = np.array(dec.run(*channel(u, snr, "1/2", rng=rng)))
    ber.append(float(np.mean(got != u[:len(got)])))
print("AWGN rate 1/2 BER at -4/-2.5/-1 dB:", " ".join(f"{b:.2e}" for b in ber))
check("BER falls with SNR", ber[0] > ber[1] > ber[2])

print("ALL PASS" if fails == 0 else f"{fails} FAILED")
sys.exit(1 if fails else 0)
