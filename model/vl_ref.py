#!/usr/bin/env python3
# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
"""Bit-true reference model of viterbi_lite (src/viterbi_lite.sv): the spec
the RTL must match bit-exactly.

Code: 802.11 BCC, K=7, generators 133/171 (octal), rate 1/2 mother code; 2/3, 3/4 and 5/6
by puncturing, given to the decoder as erasures.

Trellis
  state s = (u[k-1]<<5) | (u[k-2]<<4) | ... | u[k-6]
  next    = (u[k]<<5) | (s>>1)
  A (sym0) = parity(reg & 0o133), B (sym1) = parity(reg & 0o171), reg = (u[k]<<6) | s
  The two predecessors of state n are p0 = (n&31)<<1 and p1 = p0|1; the newest bit is n>>5.

Input
  sym in 0..7, offset binary (0 = strongest '0', 7 = strongest '1').
  Cost of coded bit 0 = sym, of coded bit 1 = 7 - sym; both 0 when the symbol is erased.

Add-compare-select (metrics minimised)
  bm  = cost0(a) + cost1(b)                       0..14
  pm' = min(pm[p0]+bm0, pm[p1]+bm1); tie -> p0; decision d[k][n] = 1 when p1 is taken
  start: pm[0] = 0, pm[s != 0] = init_penalty (the encoder starts in state 0)
  The RTL keeps 8-bit modulo path metrics. They select the same paths while the spread of
  the path metrics stays below 128: it is at most 6 x 14 = 84 in steady state (any state
  is reached from the best one in 6 steps) and at most init_penalty + 5 x 14 = 102 in the
  first steps. test_vl_ref.py checks both the bound and the modulo selections.

Survivor memory: block traceback from a fixed state
  The decisions are stored. The output is produced in blocks of L bits. For block b
  (bits b*L .. b*L+L-1) the traceback starts in state 0 at step (b+4)*L-1 and walks back:
  s[k-1] = (s[k] & 31) << 1 | d[k][s[k]]. The first T = 3L steps only let the path merge
  with the survivor; in the block itself the decoded bit of step k is s[k] >> 5.
  Starting from a fixed state needs no search for the best path metric; the depth T = 3L
  makes up for it.

Output (streaming)
  One bit per input, LAT = 5L + 2 inputs after the input it belongs to: a frame of n inputs
  gives max(0, n - LAT) bits.
"""
import numpy as np

NS = 64
G0, G1 = 0o133, 0o171
L_DEFAULT = 44


def _parity(x):
    return bin(x).count("1") & 1


# encoder output for (predecessor state p, input u): register = u<<6 | p
OUT_A = np.array([[_parity(((u << 6) | p) & G0) for u in (0, 1)] for p in range(NS)])
OUT_B = np.array([[_parity(((u << 6) | p) & G1) for u in (0, 1)] for p in range(NS)])

N_IDX = np.arange(NS)
U_OF_N = N_IDX >> 5
P0 = (N_IDX & 31) << 1
P1 = P0 | 1
A0, B0 = OUT_A[P0, U_OF_N], OUT_B[P0, U_OF_N]
A1, B1 = OUT_A[P1, U_OF_N], OUT_B[P1, U_OF_N]


def encode(bits, state=0):
    """802.11 BCC rate 1/2: returns the coded bit streams (A, B)."""
    a, b = [], []
    for u in bits:
        a.append(OUT_A[state, u]); b.append(OUT_B[state, u])
        state = (int(u) << 5) | (state >> 1)
    return np.array(a, dtype=np.int64), np.array(b, dtype=np.int64)


def sym_costs(sym, erase=0):
    """(cost of coded bit 0, cost of coded bit 1) for one 3-bit symbol."""
    return (0, 0) if erase else (int(sym), 7 - int(sym))


def acs(s0, s1, er, init_penalty=32):
    """Add-compare-select over one frame from reset. Returns the decisions, shape (n, 64),
    and the largest path metric spread seen."""
    n = len(s0)
    pm = np.full(NS, init_penalty, dtype=np.int64); pm[0] = 0
    dec = np.zeros((n, NS), dtype=np.uint8)
    spread = int(pm.max() - pm.min())
    for k in range(n):
        ca = sym_costs(s0[k], int(er[k]) & 1)
        cb = sym_costs(s1[k], (int(er[k]) >> 1) & 1)
        m0 = pm[P0] + np.where(A0, ca[1], ca[0]) + np.where(B0, cb[1], cb[0])
        m1 = pm[P1] + np.where(A1, ca[1], ca[0]) + np.where(B1, cb[1], cb[0])
        sel = m1 < m0
        dec[k] = sel
        pm = np.where(sel, m1, m0)
        pm -= pm.min()                    # normalisation (model only; selections unchanged)
        spread = max(spread, int(pm.max()))
    return dec, spread


class ViterbiLiteRef:
    """Hard-output Viterbi decoder with block traceback from state 0, as the RTL."""

    def __init__(self, L=L_DEFAULT, init_penalty=32):
        assert L % 4 == 0 and 8 <= L <= 48
        self.L, self.T, self.init_penalty = L, 3 * L, init_penalty
        self.LAT = 5 * L + 2

    def run(self, s0, s1, er):
        """Decode one frame from reset; returns the list of output bits."""
        L = self.L
        nout = max(0, len(s0) - self.LAT)
        if nout == 0:
            return []
        dec, _ = acs(s0, s1, er, self.init_penalty)
        out = np.zeros(-(-nout // L) * L, dtype=np.int64)
        for b in range(len(out) // L):
            s = 0
            for k in range((b + 4) * L - 1, b * L - 1, -1):
                if k < (b + 1) * L:
                    out[k] = s >> 5
                s = ((s & 31) << 1) | int(dec[k][s])
        return [int(x) for x in out[:nout]]


# ---------- channel helpers ----------
PUNCT = {"1/2": ([1], [1]), "2/3": ([1, 1], [1, 0]), "3/4": ([1, 1, 0], [1, 0, 1]),
         "5/6": ([1, 1, 0, 1, 0], [1, 0, 1, 0, 1])}


def channel(u, snr_db, rate="1/2", scale=2.0, rng=None):
    """BPSK + AWGN, 3-bit offset-binary quantisation, puncturing as erasures.
    Returns (sym0, sym1, erase)."""
    rng = rng or np.random.default_rng()
    a, b = encode(u)
    pa, pb = PUNCT[rate]
    ea = np.array([0 if pa[i % len(pa)] else 1 for i in range(len(u))])
    eb = np.array([0 if pb[i % len(pb)] else 1 for i in range(len(u))])
    sigma = np.sqrt(1 / (2 * 10 ** (snr_db / 10)))

    def q(c):
        y = (1 - 2 * c) + sigma * rng.standard_normal(len(c))   # + = bit 0
        return np.clip(np.round(3.5 - y * scale), 0, 7).astype(int)
    return q(a), q(b), ea | (eb << 1)
