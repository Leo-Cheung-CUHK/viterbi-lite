# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
# vit_compare.tcl - area, timing and power of the two drop-in `viterbi_v7_0` decoders for openofdm_rx:
# the Xilinx Viterbi v9.1 IP (the viterbi_v7_0.xci that openofdm_rx ships for each family, as
# openofdm_rx configures it) and viterbi_lite (src/viterbi_lite.sv + its wrapper viterbi_v7_0_lite.sv).
#   vivado -mode batch -source compare/vit_compare.tcl -tclargs <out_dir> ["part ..."] ["decoder ..."]
# The Xilinx decoder needs the .xci from an openwifi-hw checkout, which is not part of this
# repository: set VIT_XCI_DIR to the directory that holds <family>/viterbi/viterbi_v7_0.xci
# (openwifi-hw: ip/openofdm_rx/verilog/Xilinx), or compare "lite lite_lutram" only.
# parts default to xc7z020clg400-1 (Zynq-7020, zynq IP variant) and xczu9eg-ffvb1156-2-e (ZU9EG,
# zynquplus). Decoders default to "xilinx lite"; lite_lutram is viterbi_lite with its survivor memory
# in distributed RAM (no BRAM). Needs a Viterbi licence (an evaluation licence is enough) for the
# Xilinx IP.
# Same flow for both, out of context: synth_design, 100 MHz clock on aclk (openofdm_rx's clock),
# opt_design, place_design, route_design; utilization, timing and power of the routed design.
# Power: the routed netlist of each decoder is simulated with xsim (vit_compare_tb.sv: decoding
# continuously, one input per clock, the same noisy rate-3/4 stream for every decoder) and the
# switching activity (SAIF) is read back for report_power, in two ways:
#   ports : only the activity of the decoder's ports comes from the simulation, Vivado estimates the
#           internal nodes. The netlist of the Xilinx IP is encrypted, so this is all that can be had
#           for it; it is the like-for-like figure.
#   all   : the activity of every net comes from the simulation (not possible for the Xilinx IP).
# Only the dynamic power compares the designs (device static power is the same for all).
# Writes <out_dir>/<part>_<dec>_{util,timing,power_ports,power_all}.rpt, <out_dir>/sim_<part>_<dec>/
# and <out_dir>/vit_compare.md.
set out   [file normalize [lindex $argv 0]]
set parts [expr {[llength $argv] > 1 ? [lindex $argv 1] : "xc7z020clg400-1 xczu9eg-ffvb1156-2-e"}]
set decs  [expr {[llength $argv] > 2 ? [lindex $argv 2] : "xilinx lite"}]
set here  [file dirname [file normalize [info script]]]
set src   [file normalize "$here/../src"]
file mkdir $out
set md [open "$out/vit_compare.md" w]
puts $md "| part | decoder | LUT | LUTRAM | SRL | FF | BRAM | DSP | WNS @ 100 MHz (ns) | est. Fmax (MHz) | dynamic power, port activity simulated (mW) | dynamic power, all activity simulated (mW) | power TB |"
puts $md "|---|---|---|---|---|---|---|---|---|---|---|---|---|"

proc util_val {ut pat} {
  if {[regexp "\\|\\s*$pat\\s*\\|\\s*(\[\\d.\]+)" $ut -> v]} { return $v }
  return 0
}

# simulate the routed design in memory; writes <dir>/ports.saif (the decoder's ports only) and
# <dir>/all.saif (every net); returns the TB's result line
proc sim_saif {dir here} {
  set ext [expr {$::tcl_platform(platform) eq "windows" ? ".bat" : ""}]
  set bin "$::env(XILINX_VIVADO)/bin"
  file delete -force $dir; file mkdir $dir
  write_verilog -mode funcsim -force "$dir/dut.v"
  foreach {name objs} {ports {[get_objects /tb_vit_power/dut/*]} all {[get_objects -r /tb_vit_power/dut/*]}} {
    set f [open "$dir/$name.tcl" w]
    puts $f "open_saif $name.saif"
    puts $f "log_saif $objs"
    puts $f {run all}
    puts $f {close_saif}
    puts $f {quit}
    close $f
  }
  set here [pwd]; cd $dir
  set log ""
  if {[catch {
    exec "$bin/xvlog$ext" dut.v "$::env(XILINX_VIVADO)/data/verilog/src/glbl.v" -log xvlog.log 2>@1
    exec "$bin/xvlog$ext" -sv "$here/vit_compare_tb.sv" -log xvlog_tb.log 2>@1
    exec "$bin/xelab$ext" tb_vit_power glbl -L unisims_ver -L secureip -s pw -debug typical -timescale 1ns/1ps -log xelab.log 2>@1
    exec "$bin/xsim$ext" pw -tclbatch ports.tcl -log xsim_ports.log 2>@1
    set log [exec "$bin/xsim$ext" pw -tclbatch all.tcl -log xsim_all.log 2>@1]
  } err]} { cd $here; error "power simulation failed in $dir: $err" }
  cd $here
  if {![regexp -line {VIT_POWER_TB (.*)$} $log -> res]} { error "no result line from the power TB in $dir" }
  return $res
}

# dynamic power in mW with the activity of one SAIF file
proc dyn_power {saif rpt} {
  reset_switching_activity -all
  read_saif -strip_path tb_vit_power/dut $saif
  report_power -file $rpt
  regexp {[|][ ]*Dynamic [(]W[)][ ]*[|][ ]*([0-9.]+)} [report_power -return_string] -> dyn
  return [format %.1f [expr {$dyn * 1000}]]
}

foreach part $parts {
  set fam [expr {[string match "xc7z*" $part] ? "zynq" : "zynquplus"}]
  foreach dec $decs {
    set tag "${part}_$dec"
    set t0 [clock seconds]
    create_project -in_memory -part $part
    if {$dec eq "xilinx"} {
      # a copy of the .xci in the output tree: generate_target writes next to it
      set d "$out/xip_$part/viterbi_v7_0"
      file delete -force $d; file mkdir $d
      if {![info exists ::env(VIT_XCI_DIR)]} { error "decoder xilinx: set VIT_XCI_DIR (see the header)" }
      file copy "$::env(VIT_XCI_DIR)/$fam/viterbi/viterbi_v7_0.xci" $d
      read_ip "$d/viterbi_v7_0.xci"
      if {[get_property IS_LOCKED [get_ips viterbi_v7_0]]} { upgrade_ip [get_ips viterbi_v7_0] }
      set_property generate_synth_checkpoint false [get_files "$d/viterbi_v7_0.xci"]
      generate_target all [get_files "$d/viterbi_v7_0.xci"]
    } else {
      read_verilog -sv "$src/viterbi_lite.sv" "$src/viterbi_v7_0_lite.sv"
    }
    if {$dec eq "lite_lutram"} {
      synth_design -top viterbi_v7_0 -part $part -mode out_of_context -verilog_define VL_LUTRAM
    } else {
      synth_design -top viterbi_v7_0 -part $part -mode out_of_context
    }
    create_clock -name aclk -period 10.0 [get_ports aclk]
    opt_design
    place_design
    route_design
    report_utilization -file "$out/${tag}_util.rpt"
    report_timing_summary -file "$out/${tag}_timing.rpt"
    set tbres [sim_saif "$out/sim_$tag" $here]
    set dyn_p [dyn_power "$out/sim_$tag/ports.saif" "$out/${tag}_power_ports.rpt"]
    set dyn_a [expr {$dec eq "xilinx" ? "n/a (encrypted netlist)" : [dyn_power "$out/sim_$tag/all.saif" "$out/${tag}_power_all.rpt"]}]
    set ut [report_utilization -return_string]
    set lut  [util_val $ut {(?:CLB|Slice) LUTs\*?}]
    set lram [util_val $ut {LUT as Memory}]
    set srl  [util_val $ut {using Shift Register\*?}]
    set ff   [util_val $ut {(?:CLB|Slice) Registers}]
    set bram [util_val $ut {Block RAM Tile}]
    set dsp  [util_val $ut {DSPs}]
    set wns  [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
    set fmax [format %.0f [expr {1000.0 / (10.0 - $wns)}]]
    puts $md "| $part | $dec | $lut | $lram | $srl | $ff | $bram | $dsp | $wns | $fmax | $dyn_p | $dyn_a | $tbres |"
    flush $md
    puts "VIT_COMPARE $tag LUT $lut FF $ff BRAM $bram DSP $dsp WNS $wns dyn $dyn_p / $dyn_a mW ([expr {([clock seconds] - $t0) / 60}] min)"
    close_project
  }
}
close $md
