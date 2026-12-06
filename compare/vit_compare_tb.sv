// Copyright 2026 Leo Zhang
// SPDX-License-Identifier: Apache-2.0
// vit_compare_tb.sv - stimulus for the power comparison in vit_compare.tcl: drives the routed
// netlist of a `viterbi_v7_0` decoder (Xilinx Viterbi v9.1 or viterbi_lite) so that Vivado gets the
// switching activity from simulation (SAIF) instead of guessing it.
// The decoder decodes continuously, one input per clock: random data, 802.11 BCC (K = 7, 133/171),
// rate 3/4 puncturing given as erasures, BPSK + AWGN at 4 dB, 3-bit offset-binary symbols. The
// stimulus depends only on SEED, so every decoder sees the same input.
`timescale 1ns/1ps
module tb_vit_power;
  parameter int N    = 20000;   // inputs
  parameter int SEED = 1;

  logic        clk = 0, rstn = 0;
  logic [15:0] tdata = 0;
  logic [7:0]  tuser = 0;
  logic        tvalid = 0;
  wire         tready;
  wire  [7:0]  odata;
  wire         ovalid;
  int          nout = 0, nerr = 0;
  bit          sent[$];

  always #5 clk = ~clk;

  viterbi_v7_0 dut (
    .aclk(clk), .aresetn(rstn), .aclken(1'b1),
    .s_axis_data_tdata(tdata), .s_axis_data_tuser(tuser), .s_axis_data_tvalid(tvalid),
    .s_axis_data_tready(tready),
    .m_axis_data_tdata(odata), .m_axis_data_tvalid(ovalid));

  function automatic logic [2:0] quant(input bit c, inout int seed);
    real y;
    int  q;
    y = (c ? -1.0 : 1.0) + 0.446 * $dist_normal(seed, 0, 100000) / 100000.0;   // sigma at 4 dB
    q = $rtoi($floor(3.5 - 2.0 * y + 0.5));
    return 3'((q < 0) ? 0 : (q > 7) ? 7 : q);
  endfunction

  always @(posedge clk) if (rstn && ovalid) begin
    nout++;
    if (sent.size() != 0 && odata[0] != sent.pop_front()) nerr++;
  end

  initial begin
    int         seed, r;
    logic [5:0] st;
    bit         u, a, b;
    seed = SEED;
    r    = $urandom(SEED);
    st   = '0;
    repeat (40) @(posedge clk);     // reset well past the netlist's 100 ns global set/reset
    #1 rstn = 1;
    repeat (8) @(posedge clk);      // the wrapper of viterbi_lite drops inputs right after reset
    for (int i = 0; i < N; i++) begin
      u  = $urandom_range(1);
      a  = ^({u, st} & 7'o133);
      b  = ^({u, st} & 7'o171);
      st = {u, st[5:1]};
      sent.push_back(u);
      @(posedge clk); #1;
      tvalid = 1;
      tdata  = {5'b0, quant(b, seed), 5'b0, quant(a, seed)};
      tuser  = {6'b0, (i % 3) == 1, (i % 3) == 2};          // rate 3/4: A = 1 1 0, B = 1 0 1
    end
    @(posedge clk); #1 tvalid = 0;
    repeat (4) @(posedge clk);
    $display("VIT_POWER_TB inputs %0d outputs %0d bit errors %0d", N, nout, nerr);
    $finish;
  end
endmodule
