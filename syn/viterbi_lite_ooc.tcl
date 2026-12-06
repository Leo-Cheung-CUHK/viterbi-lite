# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
# viterbi_lite_ooc.tcl - out-of-context synthesis of viterbi_lite for one or more parts.
#   vivado -mode batch -source syn/viterbi_lite_ooc.tcl -tclargs <out_dir> ["part ..."]
# parts default to xc7z020clg400-1 (Zynq-7020) and xczu9eg-ffvb1156-2-e (ZU9EG).
# Writes <out_dir>/<part>.rpt and <part>_opt.rpt (after opt_design) and <out_dir>/viterbi_lite_ooc.md.
# Synthesis leaves many LUT1 (inverters / buffers) that opt_design absorbs; the "after opt_design"
# count is the one to compare with a placed design.
set out   [lindex $argv 0]
set parts [expr {[llength $argv] > 1 ? [lindex $argv 1] : "xc7z020clg400-1 xczu9eg-ffvb1156-2-e"}]
set here  [file dirname [file normalize [info script]]]
set src   [file normalize "$here/../src/viterbi_lite.sv"]
file mkdir $out
set md [open "$out/viterbi_lite_ooc.md" w]
puts $md "| part | LUTs (synth) | LUTs after opt_design | FFs | DSP | BRAM | WNS @ 100 MHz (ns) | synth min |"
puts $md "|---|---|---|---|---|---|---|---|"
foreach part $parts {
  set t0 [clock seconds]
  create_project -in_memory -part $part
  read_verilog -sv $src
  synth_design -mode out_of_context -top viterbi_lite -part $part -flatten_hierarchy rebuilt
  create_clock -name aclk -period 10.0 [get_ports aclk]
  report_utilization -file "$out/$part.rpt"
  set ut [report_utilization -return_string]
  # UltraScale reports "CLB LUTs" / "CLB Registers", 7-series "Slice LUTs" / "Slice Registers"
  regexp {\| (?:CLB|Slice) LUTs\*?\s*\|\s*(\d+)} $ut -> luts
  regexp {\| (?:CLB|Slice) Registers\s*\|\s*(\d+)} $ut -> ffs
  regexp {\| DSPs\s*\|\s*(\d+)} $ut -> dsp
  regexp {\| Block RAM Tile\s*\|\s*([\d.]+)} $ut -> bram
  set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
  opt_design -quiet
  report_utilization -file "$out/${part}_opt.rpt"
  regexp {\| (?:CLB|Slice) LUTs\*?\s*\|\s*(\d+)} [report_utilization -return_string] -> luts_opt
  set mins [expr {([clock seconds] - $t0) / 60}]
  puts $md "| $part | $luts | $luts_opt | $ffs | $dsp | $bram | $wns | $mins |"
  flush $md
  puts "VITERBI_LITE_OOC $part LUT $luts (after opt_design $luts_opt) FF $ffs WNS $wns ($mins min)"
  close_project
}
close $md
