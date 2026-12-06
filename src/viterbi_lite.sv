// Copyright 2026 Leo Zhang
// SPDX-License-Identifier: Apache-2.0
// viterbi_lite: hard-output Viterbi decoder for the 802.11 BCC (K=7, generators 133/171 octal),
// with the streaming AXI-Stream interface of the Xilinx Viterbi v9.1 core as openofdm_rx
// configures it: 3-bit soft input (offset binary), external puncturing via erase.
//
// Bit-exact spec: model/vl_ref.py, ViterbiLiteRef(L, init_penalty=INIT_PEN).
//
// The whole decoder advances one step ("tick") per accepted input, so its output depends only
// on the input sequence, not on idle cycles. Per tick:
//   A : branch costs of the input (registered)
//   B : 64 add-compare-select units, 8-bit modulo path metrics (ties take the even
//       predecessor); the 64 decisions of the step are one column of the survivor memory
//   M : survivor memory, 4 banks of 64 x 64 bits (bank = column mod 4), so one read returns
//       4 consecutive columns
//   T : traceback, 4 columns per tick. Every L ticks it restarts in state 0 at the newest
//       column, walks back T = 3L columns to merge with the survivor and then decodes the
//       L bits of one block. It is always busy: 4L columns in L ticks
//   O : the L bits of a block come out of the traceback newest first; they are collected,
//       then sent in order, one per tick
// Output: one bit per input, LAT = 5L + 2 inputs after the input it belongs to; a frame of n
// inputs gives n - LAT bits. The bit appears one clock after the input that releases it.
`timescale 1ns/1ps
module viterbi_lite #(
    parameter int L         = 44,       // block length: multiple of 4, 8..48; traceback depth 3L
    parameter int INIT_PEN  = 32,       // start cost of states != 0 (the encoder starts in 0)
    parameter     RAM_STYLE = "block"   // survivor memory: "block" or "distributed"
) (
    input  logic        aclk,
    input  logic        aresetn,
    input  logic        aclken,
    input  logic [15:0] s_axis_data_tdata,   // {5'b0, sym1, 5'b0, sym0}
    input  logic [7:0]  s_axis_data_tuser,   // {6'b0, erase1, erase0}
    input  logic        s_axis_data_tvalid,
    output logic        s_axis_data_tready,
    output logic [7:0]  m_axis_data_tdata,   // {7'b0, bit}
    output logic        m_axis_data_tvalid
);
  localparam int NS  = 64;
  localparam int PMW = 8;               // path metric width; the spread stays <= 102 (see model)
  localparam int LAT = 5 * L + 2;
  localparam int CW  = $clog2(L);

  initial begin
    if (L % 4 != 0 || L < 8 || L > 48) $fatal(1, "viterbi_lite: L must be a multiple of 4 in 8..48");
    if (INIT_PEN < 0 || INIT_PEN > 32) $fatal(1, "viterbi_lite: INIT_PEN must be 0..32");
  end

  // ---------------- code tables ----------------
  function automatic logic enc_a(input int p, input int u);
    logic [6:0] r; r = 7'((u << 6) | p); return ^(r & 7'o133);
  endfunction
  function automatic logic enc_b(input int p, input int u);
    logic [6:0] r; r = 7'((u << 6) | p); return ^(r & 7'o171);
  endfunction

  assign s_axis_data_tready = 1'b1;
  wire tick = s_axis_data_tvalid & aclken;

  // ---------------- A: branch costs ----------------
  // cost of coded bit 0 = sym, of coded bit 1 = 7 - sym; 0 when erased
  wire [2:0] s0  = s_axis_data_tdata[2:0];
  wire [2:0] s1  = s_axis_data_tdata[10:8];
  wire [2:0] ca0 = s_axis_data_tuser[0] ? 3'd0 : s0;
  wire [2:0] ca1 = s_axis_data_tuser[0] ? 3'd0 : ~s0;
  wire [2:0] cb0 = s_axis_data_tuser[1] ? 3'd0 : s1;
  wire [2:0] cb1 = s_axis_data_tuser[1] ? 3'd0 : ~s1;

  logic [3:0] bm [4];                   // bm[{a,b}]: cost of the coded bits (a,b)
  logic       bm_v;                     // bm holds an input
  always_ff @(posedge aclk) begin
    if (!aresetn) bm_v <= 1'b0;
    else if (tick) bm_v <= 1'b1;
    if (tick) begin
      bm[0] <= 4'(ca0) + 4'(cb0);
      bm[1] <= 4'(ca0) + 4'(cb1);
      bm[2] <= 4'(ca1) + 4'(cb0);
      bm[3] <= 4'(ca1) + 4'(cb1);
    end
  end

  // ---------------- B: add-compare-select ----------------
  wire           acs_en = tick & bm_v;
  logic [NS-1:0] dec;                   // decisions of this step: 1 = odd predecessor
  for (genvar n = 0; n < NS; n++) begin : g_st
    localparam int U  = n >> 5;         // newest input bit of state n
    localparam int P0 = (n & 31) << 1;  // predecessors (differ in the oldest bit)
    localparam int P1 = P0 | 1;
    localparam logic [1:0] I0 = {enc_a(P0, U), enc_b(P0, U)};
    localparam logic [1:0] I1 = {enc_a(P1, U), enc_b(P1, U)};

    logic [PMW-1:0] pm;
    wire  [PMW-1:0] m0   = g_st[P0].pm + PMW'(bm[I0]);
    wire  [PMW-1:0] m1   = g_st[P1].pm + PMW'(bm[I1]);
    wire  [PMW-1:0] diff = m1 - m0;
    assign dec[n] = diff[PMW-1];        // m1 < m0 (modulo)

    always_ff @(posedge aclk) begin
      if (!aresetn)    pm <= (n == 0) ? '0 : PMW'(INIT_PEN);
      else if (acs_en) pm <= dec[n] ? m1 : m0;
    end
  end

  // ---------------- control ----------------
  // Tick x (x = 0 at the first input after reset) writes column x-1. ph = (x - 2) mod L.
  logic [7:0]    wc;                    // column written at this tick (mod 256)
  logic [CW-1:0] ph;
  logic [7:0]    oc;                    // ticks since reset, saturating at LAT
  logic [5:0]    ra;                    // read address: group of 4 columns
  wire           ph_last = (int'(ph) == L - 1);

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      wc <= '0;
      ph <= CW'(L - 2);
      oc <= '0;
      ra <= '0;
    end else if (tick) begin
      if (bm_v) wc <= wc + 1'b1;
      ph <= ph_last ? '0 : ph + 1'b1;
      if (int'(oc) != LAT) oc <= oc + 1'b1;
      // the tick with ph = L-2 writes the last column the next traceback starts from
      ra <= (int'(ph) == L - 2) ? wc[7:2] : ra - 1'b1;
    end
  end

  // ---------------- M: survivor memory ----------------
  wire [NS-1:0] col [4];                // col[k]: column 4*group + k of the group read last
  for (genvar k = 0; k < 4; k++) begin : g_bank
    (* ram_style = RAM_STYLE *) logic [NS-1:0] mem [64] = '{default: '0};
    logic [NS-1:0] rd;
    always_ff @(posedge aclk) begin
      if (tick) begin
        if (bm_v && wc[1:0] == 2'(k)) mem[wc[7:2]] <= dec;
        rd <= mem[ra];
      end
    end
    assign col[k] = rd;
  end

  // ---------------- T: traceback, 4 columns per tick ----------------
  // tn: state at the newest column of the group in col[]. One step back from state s through
  // column c: {s[4:0], c[s]}. The later steps are looked up for every value of the bits not
  // yet known and then selected, so the path does not chain four 64:1 multiplexers.
  logic [5:0] tn;
  wire        b3 = col[3][tn];
  wire [1:0]  k2;
  wire [3:0]  k1;
  wire [7:0]  k0;
  for (genvar v = 0; v < 2; v++) begin : g_k2
    assign k2[v] = col[2][{tn[4:0], 1'(v)}];
  end
  for (genvar v = 0; v < 4; v++) begin : g_k1
    assign k1[v] = col[1][{tn[3:0], 2'(v)}];
  end
  for (genvar v = 0; v < 8; v++) begin : g_k0
    assign k0[v] = col[0][{tn[2:0], 3'(v)}];
  end
  wire b2 = k2[b3];
  wire b1 = k1[{b3, b2}];
  wire b0 = k0[{b3, b2, b1}];

  // ---------------- O: block buffer and output ----------------
  // The decoded bits of the 4 columns of a group are tn[5:2] (newest first). The last L/4
  // groups of a traceback are the block; they arrive newest group first and are shifted in
  // at the bottom of dbuf, so the block ends up in order. held keeps it while it is sent.
  logic [L-1:0] dbuf, held;
  wire  [L-1:0] dbuf_n = {dbuf[L-5:0], tn[5:2]};

  always_ff @(posedge aclk) begin
    if (!aresetn) tn <= '0;
    else if (tick) tn <= ph_last ? 6'd0 : {tn[1:0], b3, b2, b1, b0};
    if (tick) begin
      if (int'(ph) >= 3 * L / 4) dbuf <= dbuf_n;
      if (ph_last) held <= dbuf_n;
    end
  end

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      m_axis_data_tvalid <= 1'b0;
      m_axis_data_tdata  <= '0;
    end else if (aclken) begin
      m_axis_data_tvalid <= tick && (int'(oc) == LAT);
      if (tick) m_axis_data_tdata <= {7'b0, held[ph]};
    end
  end
endmodule
