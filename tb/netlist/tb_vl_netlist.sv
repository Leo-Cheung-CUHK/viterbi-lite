// Copyright 2026 Leo Zhang
// SPDX-License-Identifier: Apache-2.0
// Bit-exact netlist check of viterbi_lite: the routed funcsim netlist of the drop-in wrapper
// viterbi_v7_0 (vit_compare.tcl, dut.v) against model/gen_vectors.py output. Same stimulus as
// tb/tb_viterbi_lite.sv (random gaps, aclken=0 cycles, reset per frame), plus:
//  - the first reset is longer than the netlist's 100 ns global set/reset;
//  - after every reset one stale input is offered on the first clock (as ofdm_decoder does);
//    the wrapper must drop it (VL_READY_DELAY = 2), so the expected output is unchanged.
// Plusargs: +VEC=<dir> +GAP=<percent> +SEED=<n>
`timescale 1ns/1ps
module tb_vl_netlist;
  logic clk = 0, rstn = 0, ce = 1;
  logic [15:0] tdata = 0;
  logic [7:0]  tuser = 0;
  logic        tvalid = 0;
  wire         tready;
  wire  [7:0]  odata;
  wire         ovalid;

  always #5 clk = ~clk;

  viterbi_v7_0 dut (
    .aclk(clk), .aresetn(rstn), .aclken(ce),
    .s_axis_data_tdata(tdata), .s_axis_data_tuser(tuser), .s_axis_data_tvalid(tvalid),
    .s_axis_data_tready(tready),
    .m_axis_data_tdata(odata), .m_axis_data_tvalid(ovalid));

  int exp_bit[$];
  int errors = 0, checked = 0, frame = 0, got_in_frame = 0, exp_in_frame = 0;
  int gap = 30;

  logic ce_d = 1;
  always @(posedge clk) begin : chk
    int b;
    ce_d <= ce;
    if (rstn && ce_d && ovalid === 1'b1) begin
      if (exp_bit.size() == 0) begin
        $display("ERROR frame %0d: unexpected output", frame); errors++;
      end else begin
        b = exp_bit.pop_front();
        if (odata[0] !== 1'(b) || odata[7:1] !== 7'd0) begin
          if (errors < 20)
            $display("ERROR frame %0d out %0d: got 0x%02h exp bit=%0d", frame, got_in_frame, odata, b);
          errors++;
        end
        checked++;
      end
      got_in_frame++;
    end else if (rstn && ce_d && ovalid !== 1'b0) begin
      $display("ERROR frame %0d: m_axis_data_tvalid is X", frame); errors++;
    end
  end

  initial begin
    string dir, tag;
    int fi, fe, n, m, x, y, e, b, r;
    if (!$value$plusargs("VEC=%s", dir)) dir = "vec";
    void'($value$plusargs("GAP=%d", gap));
    if ($value$plusargs("SEED=%d", r)) r = $urandom(r);
    fi = $fopen({dir, "/in.txt"}, "r");
    fe = $fopen({dir, "/exp.txt"}, "r");
    if (fi == 0 || fe == 0) $fatal(1, "cannot open vectors in %s", dir);
    repeat (30) @(posedge clk);                      // > 100 ns GSR of the netlist
    while ($fscanf(fi, "%s %d\n", tag, n) == 2) begin
      void'($fscanf(fe, "%s %d\n", tag, m));
      for (int i = 0; i < m; i++) begin
        void'($fscanf(fe, "%d\n", b)); exp_bit.push_back(b);
      end
      @(posedge clk); #1 rstn = 0; tvalid = 0; ce = 1;
      repeat (3) @(posedge clk); #1 rstn = 1;
      got_in_frame = 0; exp_in_frame = m;
      // stale input on the first clock after reset: must be dropped by the wrapper
      tvalid = 1; tdata = 16'h0707; tuser = 8'h00;
      @(posedge clk); #1 tvalid = 0;
      @(posedge clk); #1;
      for (int i = 0; i < n; i++) begin
        void'($fscanf(fi, "%d %d %d\n", x, y, e));
        while ($urandom_range(99) < gap) begin
          @(posedge clk); #1 tvalid = 0; ce = ($urandom_range(9) != 0);
        end
        @(posedge clk); #1;
        ce = 1; tvalid = 1;
        tdata = {5'b0, 3'(y), 5'b0, 3'(x)}; tuser = {6'b0, 2'(e)};
      end
      @(posedge clk); #1 tvalid = 0; ce = 1;
      repeat (20) @(posedge clk);
      if (got_in_frame != exp_in_frame) begin
        $display("ERROR frame %0d: %0d outputs, expected %0d", frame, got_in_frame, exp_in_frame);
        errors++;
      end
      frame++;
    end
    if (exp_bit.size() != 0) begin $display("ERROR: %0d expected outputs left", exp_bit.size()); errors++; end
    $display("%s  viterbi_lite netlist frames=%0d outputs_checked=%0d errors=%0d",
             errors == 0 ? "PASS" : "FAIL", frame, checked, errors);
    $finish;
  end
endmodule
