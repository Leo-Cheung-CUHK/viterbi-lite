// Copyright 2026 Leo Zhang
// SPDX-License-Identifier: Apache-2.0
// viterbi_v7_0_lite.sv: drop-in replacement for the Xilinx Viterbi v9.1 instance `viterbi_v7_0`
// in openofdm_rx (ofdm_decoder.v): same module name and ports, built on viterbi_lite. Compile it
// instead of the Xilinx IP (simulation model or .xci); no Viterbi licence is needed.
//
// TREADY after reset: s_axis_data_tready is held low for VL_READY_DELAY clocks after aresetn
// is released, and inputs offered meanwhile are dropped. ofdm_decoder ignores TREADY and offers
// one stale input right after its decoder reset; taking it shifts the SIGNAL field by one bit.
// The Xilinx core keeps TREADY high and still decodes these frames; dropping the stale input
// here gives the same frames.
//
// Output latency: openofdm_rx's receive state machine needs the decoder to be about as late as
// the Xilinx core (about 180 inputs from an input to its bit) or later; with a much earlier
// output HT-SIG finishes one symbol early and the HT data are equalized on the wrong symbol.
// viterbi_lite with block length VL_L outputs a bit 5*VL_L + 2 inputs after the input (222 for
// VL_L = 44); the openofdm_rx regression passes with 222 and was also run with 244.
// VL_EXTRA_LAT (default 0) holds back that many more outputs, in a shift register advanced once
// per output.
//
// openofdm_rx builds that read per-bit LLRs from the decoder (OPENOFDM_RX_LLR) need a
// soft-output decoder: this one has no LLR port.
`timescale 1ns/1ps
module viterbi_v7_0 (
    input  wire        aclk,
    input  wire        aresetn,
    input  wire        aclken,
    input  wire [15:0] s_axis_data_tdata,
    input  wire [7:0]  s_axis_data_tuser,
    input  wire        s_axis_data_tvalid,
    output wire        s_axis_data_tready,
    output wire [7:0]  m_axis_data_tdata,
    output wire        m_axis_data_tvalid
);
`ifndef VL_READY_DELAY
  `define VL_READY_DELAY 2
`endif
`ifndef VL_L
  `define VL_L 44
`endif
`ifndef VL_EXTRA_LAT
  `define VL_EXTRA_LAT 0
`endif
`ifdef VL_LUTRAM
  localparam VL_RAM = "distributed";   // survivor memory in LUT RAM: no BRAM
`else
  localparam VL_RAM = "block";
`endif
  localparam int RD = `VL_READY_DELAY;
  localparam int XL = `VL_EXTRA_LAT;

  logic [3:0] hold;
  wire        core_tready;
  always_ff @(posedge aclk)
    if (!aresetn)                 hold <= 4'(RD);
    else if (aclken && hold != 0) hold <= hold - 1'b1;
  assign s_axis_data_tready = core_tready && (hold == 0);

  wire       core_v;
  wire [7:0] core_d;
  viterbi_lite #(.L(`VL_L), .RAM_STYLE(VL_RAM)) u_vit (
    .aclk(aclk), .aresetn(aresetn), .aclken(aclken),
    .s_axis_data_tdata(s_axis_data_tdata), .s_axis_data_tuser(s_axis_data_tuser),
    .s_axis_data_tvalid(s_axis_data_tvalid && (hold == 0)), .s_axis_data_tready(core_tready),
    .m_axis_data_tdata(core_d), .m_axis_data_tvalid(core_v));

  generate
    if (XL == 0) begin : g_nolat
      assign m_axis_data_tvalid = core_v;
      assign m_axis_data_tdata  = core_d;
    end else begin : g_lat
      logic [XL-1:0] sr;               // sr[i]: bit held for i+1 outputs
      logic [$clog2(XL+1)-1:0] fill;
      logic ov, oq;
      always_ff @(posedge aclk) begin
        if (!aresetn) begin
          fill <= '0; ov <= 1'b0; oq <= 1'b0;
        end else if (aclken) begin
          ov <= 1'b0;
          if (core_v) begin
            sr <= (sr << 1) | XL'(core_d[0]);
            if (fill == XL) begin ov <= 1'b1; oq <= sr[XL-1]; end
            else fill <= fill + 1'b1;
          end
        end
      end
      assign m_axis_data_tvalid = ov;
      assign m_axis_data_tdata  = {7'b0, oq};
    end
  endgenerate
endmodule
