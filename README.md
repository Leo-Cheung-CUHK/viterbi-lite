# viterbi-lite — hard-output Viterbi decoder for openwifi (openofdm_rx)

Copyright 2026 Leo Zhang. Licensed under the Apache License, Version 2.0 (see `LICENSE`).

A replacement for the Xilinx Viterbi v9.1 core (`viterbi_v7_0`) that openofdm_rx's
`ofdm_decoder.v` instantiates, needing no Xilinx licence. The Xilinx core needs a licence; with
an evaluation licence it stops decoding after a time limit. `viterbi_lite` has the same
interface and throughput. In openofdm_rx simulation it loses slightly fewer frames than the
Xilinx core, and over the air on a ZCU102 its frame error rate is equal to the Xilinx core's
(comparisons below). It is smaller: on a Zynq-7020 1,489 LUTs and 653 flip-flops against 2,085
and 1,697, both with 4 BRAM36. Dynamic power (Vivado estimate): 68 against 118 mW on the
Zynq-7020, 77 against 84 mW on the ZU9EG.

The repository is self-contained: RTL, drop-in wrapper, bit-true Python model, vector generator,
unit and netlist testbenches (Verilator and Vivado xsim), synthesis and comparison scripts, CI.
It contains no openwifi code; [Using it in openwifi](#using-it-in-openwifi) says how to swap it
in.

## Interface

| item | value |
|---|---|
| code | 802.11 BCC, K = 7, generators 133/171 (octal), rate 1/2 mother code; 2/3, 3/4, 5/6 via erasures |
| input | `s_axis_data_tdata = {5'b0, sym1, 5'b0, sym0}`: 3-bit soft symbols, offset binary (0 = strongest '0', 7 = strongest '1'); `s_axis_data_tuser[1:0]` = erase (bit 0 → sym0, bit 1 → sym1); `s_axis_data_tvalid`; `s_axis_data_tready` is always 1 in the core |
| output | `m_axis_data_tdata = {7'b0, bit}`, `m_axis_data_tvalid` (no back-pressure, like the Xilinx core) |
| control | `aclk`, `aresetn` (synchronous, active low; reset per frame, as openofdm_rx does), `aclken` |
| survivor memory | block traceback from state 0: blocks of L = 44 bits, traceback depth 3L = 132 |
| parameters | `L` = 44 (block length, multiple of 4, 8…48), `INIT_PEN` = 32 (start cost of the states other than 0), `RAM_STYLE` = "block" or "distributed" (survivor memory in BRAM or in LUT RAM) |

## Timing

* One input per clock (back-to-back inputs, idle cycles and `aclken` = 0 cycles all allowed).
* The decoder advances one step per accepted input, so the output depends only on the input
  sequence, not on the idle cycles between inputs.
* One output bit per input, 5L + 2 = 222 inputs after the input it belongs to: a frame of n
  inputs gives n − 222 bits (none if n ≤ 222). The frame has to be followed by that many
  flush inputs; ofdm_decoder does this (it keeps feeding dummy inputs until its bits are out).
* The bit appears one clock after the input that releases it.
* The wrapper `viterbi_v7_0` holds TREADY low for 2 clocks after reset (`VL_READY_DELAY`; drops
  the stale input ofdm_decoder offers right after its decoder reset). `VL_L` sets L and
  `VL_EXTRA_LAT` (default 0) adds output latency; `VL_LUTRAM` selects the LUT RAM survivor
  memory. All are `` `define``s.
* Latency against the Xilinx core: the Xilinx core outputs a bit about 180 inputs after its
  input, `viterbi_lite` 222. openofdm_rx's receive state machine needs the decoder to be at
  least about as late as the Xilinx core around the HT-SIG field (an output after 84 inputs is
  too early); its regression passes unchanged with 222 and was also run with 244.

## Architecture

Per accepted input:

1. **Branch costs** — cost of coded bit 0 = sym, of coded bit 1 = 7 − sym, 0 when erased; the
   four sums are registered.
2. **Add-compare-select** — 64 units, 8-bit modulo path metrics, ties take the even
   predecessor. The 64 decisions of a step are one column of the survivor memory.
3. **Survivor memory** — 4 banks of 64 × 64 bits (bank = column mod 4), so one read returns
   4 consecutive columns. 4 BRAM36, or LUT RAM with `RAM_STYLE` = "distributed".
4. **Traceback** — 4 columns per step. Every L steps it restarts in state 0 at the newest
   column, walks back 3L columns so that its path merges with the survivor, then decodes the
   L bits of one block. 4L columns in L steps: it is always busy and keeps up with the input.
5. **Output** — the bits of a block leave the traceback newest first; they are collected in a
   shift register and then sent in order, one per step.

Starting every traceback in state 0 saves the search for the best path metric (63 compare-
select nodes); the deeper traceback (132 against the usual 84) makes up for it. In the model
(`model/depth_sweep.py`, 4,000 frames of 2,000 bits per point) L = 44 has the same or fewer
frame errors than a traceback of 84 from the best state at every 802.11 rate:

| rate | SNR per coded bit (dB) | best state, depth 84 | L = 36 | L = 40 | L = 44 | L = 48 |
|---|---|---|---|---|---|---|
| 1/2 | 0.5 | 238 | 238 | 238 | 238 | 238 |
| 1/2 | 1.5 | 12 | 12 | 12 | 12 | 12 |
| 2/3 | 2.5 | 100 | 100 | 99 | 99 | 99 |
| 2/3 | 3.5 | 8 | 8 | 8 | 8 | 8 |
| 3/4 | 3.5 | 108 | 104 | 103 | 103 | 102 |
| 3/4 | 4.5 | 6 | 6 | 6 | 6 | 6 |
| 5/6 | 5.0 | 61 | 75 | 56 | 54 | 49 |
| 5/6 | 6.0 | 3 | 4 | 2 | 2 | 2 |

(frame errors of 4,000 frames; the SNR is the model channel's, `vl_ref.channel`). L = 36 loses
at rate 5/6; L = 44 is the smallest block length with margin at every rate and keeps the
latency at 222.

The path metrics need no normalisation: their spread is at most 102 (6 × 14 in steady state,
the start cost 32 plus 5 × 14 in the first steps), so 8-bit wrap-around metrics compared by
the sign of their difference select the same paths (`model/test_vl_ref.py` checks this).

## Against the Xilinx Viterbi v9.1 IP

Both as the drop-in `viterbi_v7_0` of openofdm_rx (the Xilinx IP as openofdm_rx configures it:
parallel, reduced latency, traceback 84, 3-bit soft input, erasures; `viterbi_lite` with its
wrapper). Same flow for both, out of context, Vivado 2022.2: synthesis, `opt_design`, placement
and routing at 100 MHz (`compare/vit_compare.tcl`).

Power: the routed netlist of each decoder is simulated (`compare/vit_compare_tb.sv`: decoding
continuously, one input per clock, the same noisy rate-3/4 stream for both; both decode it
without a bit error) and the switching activity is read back into `report_power`. The Xilinx
netlist is encrypted, so for it only the activity of the ports comes from the simulation and
Vivado estimates the internal nodes; the like-for-like column does the same for `viterbi_lite`.
For `viterbi_lite` the power with the simulated activity of every net is given as well. Dynamic
power only; the device's static power is the same for both.

| part | decoder | LUT | LUTRAM | FF | BRAM (36k) | DSP | WNS @ 100 MHz | est. Fmax | dynamic power, port activity simulated (like for like) | dynamic power, all activity simulated |
|---|---|---|---|---|---|---|---|---|---|---|
| Zynq-7020 (xc7z020clg400-1) | Xilinx v9.1 | 2,085 | 13 | 1,697 | 4 | 0 | +1.82 ns | 122 MHz | 118 mW | n/a (encrypted) |
| Zynq-7020 (xc7z020clg400-1) | viterbi_lite | 1,489 | 0 | 653 | 4 | 0 | +1.77 ns | 121 MHz | 68 mW | 65 mW |
| Zynq-7020 (xc7z020clg400-1) | viterbi_lite, LUT RAM | 1,842 | 344 | 923 | 0 | 0 | +1.99 ns | 125 MHz | 58 mW | 54 mW |
| ZU9EG (xczu9eg-ffvb1156-2-e) | Xilinx v9.1 | 2,087 | 13 | 1,698 | 4 | 0 | +5.68 ns | 232 MHz | 84 mW | n/a (encrypted) |
| ZU9EG (xczu9eg-ffvb1156-2-e) | viterbi_lite | 1,818 | 0 | 653 | 4 | 0 | +5.42 ns | 218 MHz | 77 mW | 56 mW |
| ZU9EG (xczu9eg-ffvb1156-2-e) | viterbi_lite, LUT RAM | 2,054 | 296 | 927 | 0 | 0 | +6.10 ns | 256 MHz | 70 mW | 48 mW |

`viterbi_lite` uses 29 % fewer LUTs and 62 % fewer flip-flops than the Xilinx core on the
Zynq-7020 (13 % and 62 % on the ZU9EG), the same 4 BRAM36, and reaches about the same clock
(both far above openofdm_rx's 100 MHz). Dynamic power, like for like: 68 against 118 mW on the
Zynq-7020, 77 against 84 mW on the ZU9EG. With `VL_LUTRAM` the survivor memory moves into LUT
RAM: no BRAM, about 350 more LUTs, and the lowest power. These are out-of-context estimates;
the power of the Xilinx core rests partly on Vivado's estimate of its internal activity.

Frame errors in openofdm_rx simulation, the same frames and the same noise for both decoders
(xsim, openwifi-hw's openofdm_rx testbench, test `orx_snr_sweep_test`, seeds 200–207, 480 frames
per point: 7 legacy rates (6–54 Mbps) and 8 HT MCS/GI settings (MCS0–7), AWGN at an offset from
each rate's SNR table entry):

| offset from the SNR table entry | frames | frame errors viterbi_lite | frame errors Xilinx | only viterbi_lite decodes | only Xilinx decodes |
|---|---|---|---|---|---|
| -9 dB | 480 | 479 | 480 | 1 | 0 |
| -8 dB | 480 | 414 | 423 | 10 | 1 |
| -7 dB | 480 | 248 | 258 | 10 | 0 |
| -6 dB | 480 | 103 | 123 | 20 | 0 |
| -5 dB | 480 | 24 | 30 | 7 | 1 |
| -4 dB | 480 | 4 | 8 | 4 | 0 |
| -3 dB | 480 | 1 | 3 | 2 | 0 |
| -2 dB | 480 | 0 | 0 | 0 | 0 |
| total | 3840 | 1273 | 1325 | 54 | 2 |

Frames only one decoder gets right: 54 only `viterbi_lite`, 2 only the Xilinx core (sign test
p < 0.001). The SNR offsets are from before a later fix of openwifi-hw's test vectors: the clean
vectors then had the L-STF 6.4 dB too strong and the TB's AWGN is set from the whole frame's
power, so the DATA field's SNR was somewhat below the label. The comparison stands (same frames, same noise for both); the
absolute SNR does not.

`viterbi_lite` loses 2 frames the Xilinx core decodes and decodes 54 the core loses. The gain
is in both frame types: legacy 598 against 609 frame errors, HT 675 against 716. The cause is
not established. Two candidates: `viterbi_lite` traces back 132 steps against the core's 84;
and its later output (222 inputs against about 180) meets openofdm_rx's HT path differently.
In the decoder model `viterbi_lite` equals an exact best-state traceback of depth 84 (table
above). On hardware the two are equal (below).

### Routed netlist

The routed funcsim netlists of the wrapper `viterbi_v7_0` from `compare/vit_compare.tcl` (BRAM and LUT
RAM survivor memory on the ZU9EG, BRAM on the Zynq-7020; real BRAM / LUT-RAM primitives) are
bit-exact to the model: vectors from `model/gen_vectors.py` (seeds 21 and 22, 40 frames each,
all rates, noise, random and constant symbols, erasures), gaps 0/30/90 %, `aclken` = 0 cycles,
reset per frame, and after every reset a stale input on the first clock that the wrapper must
drop. 18 runs, 0 errors (31,943 / 40,086 outputs per run); a flipped expected bit is caught.
`tb/run_xsim.py --netlist <dut.v>` runs this check.

### Whole openwifi design

Single-link openwifi built with each decoder (openwifi-hw build flow, the Viterbi IP swapped as
in [Using it in openwifi](#using-it-in-openwifi); synthesis, implementation, bitstream;
Vivado 2022.2):

| board (part) | decoder | LUT | FF | BRAM tiles | DSP | WNS / WHS (ns) | gate |
|---|---|---|---|---|---|---|---|
| ZCU102 (xczu9eg-2) | Xilinx v9.1 | 44,028 | 59,340 | 134 | 154 | +0.312 / +0.009 | timing PASS |
| ZCU102 (xczu9eg-2) | viterbi_lite | 43,762 | 58,285 | 134 | 154 | +0.312 / +0.010 | PASS |
| ZedBoard (xc7z020-1) | Xilinx v9.1 | 45,030 (84.6 %) | 59,479 | 109.5 | 164 | +0.004 / +0.010 | PASS |
| ZedBoard (xc7z020-1) | viterbi_lite | 44,689 (84.0 %) | 57,541 | 109.5 | 164 | −1.082 / +0.010 | timing FAIL |
| ZedBoard (xc7z020-1) | viterbi_lite, second placement | 45,259 | 57,482 | 109.5 | 164 | +0.054 / +0.012 | timing met |

The builds are of our openwifi-hw tree (ZCU102 Xilinx `ded9bea`, lite `50b55b4`; both ZedBoard
builds `bd77e3e`). The worst paths are in the AD9361 interface on every row, not in the decoder. On the
Zynq-7020 the design is 84–85 % full with either decoder and timing is marginal: the standard
run of the lite build missed by 1.08 ns on 10 `rx_clk` endpoints of the ADI `axi_ad9361`, while
the decoder's 100 MHz domain met timing. A second implementation from the same optimised
netlist (place `ExtraTimingOpt`, physical optimisation `AggressiveExplore`, route `Explore`;
outside the standard build flow) met all timing. Its post-route optimisation replicates logic, so
compare areas on the standard runs.

### On hardware

ZCU102 + AD9361 (FMCOMMS3), openwifi single link, channel 44 (5 GHz). A second openwifi board
injects 10,000 frames per rate (1028-byte MPDU) and the board under test counts them; the
bitstreams alternate, one boot each: `viterbi_lite` (`50b55b4`), Xilinx (`ded9bea`), lite,
Xilinx. 12 rates (legacy 6/12/24/54 Mbit/s, HT MCS0–7), about 445,000 received frames.

| decoder | boot | received | bad FCS | bad FCS / received |
|---|---|---|---|---|
| viterbi_lite | 1 | 112,622 | 524 | 0.47 % |
| viterbi_lite | 2 | 114,595 | 153 | 0.13 % |
| Xilinx v9.1 | 1 | 110,576 | 169 | 0.15 % |
| Xilinx v9.1 | 2 | 107,809 | 681 | 0.63 % |
| viterbi_lite | both | 227,217 | 677 | 0.30 % |
| Xilinx v9.1 | both | 218,385 | 850 | 0.39 % |

The decoding error rates are equal within the variation between boots (each decoder had one
good and one bad boot; RSSI −47 to −50 dBm). Frames that were not received at all (3–12 %, the
same for both, independent of the rate) follow the other traffic on the channel.

ACK response time (end of the received frame to the start of the ACK, from the board's own
baseband capture, default driver setting): `viterbi_lite` 16.36–16.48 µs (standard deviation
about 0.05 µs), Xilinx core 15.81–15.92 µs; the two boots of each bitstream agree within
0.03 µs. Of the 0.55–0.58 µs difference about 0.35 µs is the decoder latency (whole-chip
simulation in openwifi-hw: +0.35–0.40 µs); the rest is not explained yet. Both are within the SIFS
tolerance of 802.11 (16 µs ± 10 % of the 9 µs slot time, as measured on the medium; this
measurement is at baseband).

The driver's ACK delay takes the difference back. xpu register 18 (`SEND_ACK_WAIT_TOP`, 0.1 µs
units, default 51 = `0x00330033`) set lower on the `viterbi_lite` bitstream, no RTL change, 300
ACKs per rate and setting, the same two boards:

| register 18 | legacy 6 | legacy 24 | HT MCS0 | HT MCS7 | all ACKs (min–max) |
|---|---|---|---|---|---|
| 51 (default) | 16.36 µs | 16.39 µs | 16.39 µs | 16.45 µs | 16.10–16.60 µs |
| 47 (−0.4 µs) | 15.95 µs | 15.99 µs | 15.99 µs | 16.05 µs | 15.70–16.15 µs |
| 46 (−0.5 µs) | 15.85 µs | 15.89 µs | 15.89 µs | 15.95 µs | 15.60–16.10 µs |
| 45 (−0.6 µs) | 15.75 µs | 15.79 µs | 15.78 µs | 15.85 µs | 15.45–16.00 µs |
| Xilinx core, 51 | 15.80–15.82 µs | 15.82–15.84 µs | 15.86–15.87 µs | 15.92 µs | |

(means; standard deviation 0.06–0.10 µs.) A second boot at 46 measured 15.70 / 15.70 / 15.72 /
15.73 µs (15.55–15.90 µs), about 0.15 µs lower than the first, with the same decoding latency.
Over both boots the 46 setting is −0.19 to +0.07 µs from the Xilinx core (measured on another
boot) depending on rate, and every ACK at 46 is between 15.55 and 16.10 µs, inside the SIFS
tolerance. The decoding latency does not change with the setting.

In the runs above the sending board's TX status showed no ACK received: its injected frames
carried a transmitter address that is not its own MAC, so the ACK went to that address and the
sender's hardware does not count it. In the second boot at 46 the sender used its own MAC: its
hardware counted the ACK for 87 % (legacy 6), 92 % (legacy 24), 94 % (MCS0) and 92 % (MCS7) of
300 frames each, single attempt, no retries, other traffic on the channel. The default setting
was not run with the sender's own MAC, so whether the 6–13 % missing ACKs are due to the timing
or to the channel is not known.

Continuous run, `viterbi_lite` (`50b55b4`), 4 hours (2026-12-06 09:31–13:31 UTC), the same
link (other board injecting, channel 44): 48 five-minute records without a gap (spacing
299–301 s), the receiver never stopped, no driver receive failures. 3,575,233 frames received,
3,570,327 good, 4,906 bad FCS (0.137 %).

| hour | good frames / s | bad FCS / received |
|---|---|---|
| 1 | 256.8 | 0.157 % |
| 2 | 250.4 | 0.135 % |
| 3 | 236.8 | 0.130 % |
| 4 | 247.8 | 0.126 % |

Good frames per 5-minute record: 214–278 per second. The lowest hour (3) is the hour with the
most other traffic on the channel (about 263 frames/s from other stations, peak 311/s).

## Files

| file | what |
|---|---|
| `src/viterbi_lite.sv` | the decoder |
| `src/viterbi_v7_0_lite.sv` | drop-in module `viterbi_v7_0` for openofdm_rx (same ports as the Xilinx instance) |
| `model/vl_ref.py` | bit-true reference model = the specification; encoder, puncturing, AWGN channel |
| `model/test_vl_ref.py` | model self-check: block traceback == an independent decoder with correlation metrics and register-exchange survivor paths (all rates, ties, erasures, several L), path-metric spread, 8-bit modulo decisions, noise-free decoding, BER trend |
| `model/depth_sweep.py` | bit and frame error rate against L, with a best-state traceback of 84 as reference |
| `model/gen_vectors.py` | RTL test vectors from the model |
| `tb/tb_viterbi_lite.sv` | bit-exact unit TB: random gaps, `aclken` = 0 cycles, reset per frame, output count |
| `tb/run_vlt.sh` | model self-check + Verilator (≥ 5) build + vectors + TB at gaps 0/50/90 (`VL_L` sets L) |
| `tb/run_xsim.py` | the same bit-exact check on Vivado xsim (Windows or Linux); `--netlist <dut.v>` for a routed netlist |
| `tb/netlist/tb_vl_netlist.sv` | bit-exact TB for the routed netlist of the wrapper, with the stale input after reset |
| `syn/viterbi_lite_ooc.tcl` | out-of-context synthesis report of the core alone |
| `compare/vit_compare.tcl`, `compare/vit_compare_tb.sv` | place and route, timing and power against the Xilinx core (the Xilinx `.xci` comes from an openwifi-hw checkout, `VIT_XCI_DIR`) |
| `.github/workflows/ci.yml` | CI: model self-check and Verilator bit-exact runs (L = 44, 8, 36, 48) |

## Running

Python 3 with numpy; Verilator ≥ 5 or Vivado (tested with 2022.2).

```
python3 model/test_vl_ref.py [--quick]           # model self-check
tb/run_vlt.sh [frames=60] ["seeds"]              # RTL == model (Verilator)
python tb/run_xsim.py                            # RTL == model (Vivado xsim, XILINX_VIVADO set)
python tb/run_xsim.py --netlist <out>/sim_<part>_lite/dut.v   # routed netlist == model
vivado -mode batch -source syn/viterbi_lite_ooc.tcl -tclargs <out_dir> ["part ..."]
VIT_XCI_DIR=<openwifi-hw>/ip/openofdm_rx/verilog/Xilinx \
  vivado -mode batch -source compare/vit_compare.tcl -tclargs <out_dir> ["part ..."] ["xilinx lite"]
```
`compare/vit_compare.tcl` needs a Viterbi licence (an evaluation licence is enough) only for the
Xilinx decoder; `"lite lite_lutram"` runs without one.

## Using it in openwifi

`viterbi_lite` replaces the Xilinx core inside openwifi-hw's openofdm_rx; nothing else changes.

1. **Build.** Copy `src/viterbi_lite.sv` and `src/viterbi_v7_0_lite.sv` into
   `ip/openofdm_rx/verilog/` of openwifi-hw. openofdm_rx's IP packaging script
   (`ip/openofdm_rx/openofdm_rx.tcl`) lists the Xilinx core as
   `"[file normalize "$origin_dir/ip_repo/viterbi/viterbi_v7_0.xci"]"`; replace that entry with
   the two files (`$origin_dir/verilog/viterbi_lite.sv`, `$origin_dir/verilog/viterbi_v7_0_lite.sv`),
   then package openofdm_rx and build as usual. No Viterbi licence
   is needed. Build options are `` `define``s: `VL_L` (block length, default 44),
   `VL_EXTRA_LAT`, `VL_LUTRAM` (survivor memory in LUT RAM), `VL_READY_DELAY`.
2. **Simulation.** Compile the two files of `src/` in place of the Xilinx Viterbi simulation
   model.
3. **ACK delay.** The decoder outputs about 0.5 µs later than the Xilinx core, so with the
   default driver setting the ACK goes out about 0.5 µs later (inside the SIFS tolerance).
   Setting the driver's ACK-delay register (xpu register 18, `SEND_ACK_WAIT_TOP`, 0.1 µs units)
   from 51 to 46 in both halves (`0x002e002e`) after the interface and channel are up brings it
   back near the Xilinx core (On hardware, above). The openwifi driver writes register 18 only
   when the interface comes up.
4. **Not supported:** openofdm_rx builds that read per-bit soft values (LLRs) from the decoder;
   this decoder has hard output only.

## Status

* [x] model, self-checked against an independent decoder (correlation metrics, register-exchange
      survivor paths), several L, 8-bit modulo decisions
* [x] RTL bit-exact to the model on xsim (L = 44: seeds 11 and 12, 24 frames each, gaps
      0/30/50/90, 8 runs, 23,708 / 26,697 outputs per run; L = 8/36/48 also; a flipped expected
      bit is caught)
* [x] RTL bit-exact on Verilator 5.020 in this repository's CI (`.github/workflows/ci.yml`):
      L = 44 seeds 11/12/13, 60 frames each, gaps 0/50/90; L = 8, 36, 48 seed 11; 18 runs,
      0 errors
* [x] `tb/run_xsim.py` from this repository: RTL 8/8 runs and the Zynq-7020 routed netlist
      6/6 runs bit-exact (2026-12-06)
* [x] openofdm_rx regression (openwifi-hw, xsim) with `viterbi_lite`: 7/7 PASS (openofdm_rx also
      passed with a decoder latency of 244 inputs)
* [x] PER against the Xilinx core in openofdm_rx, same frames and noise (above)
* [x] placed and routed against the Xilinx core on Zynq-7020 and ZU9EG, power from simulated
      activity (above)
* [x] routed netlists bit-exact to the model (above)
* [x] openwifi built with `viterbi_lite` on ZCU102 (gate PASS) and ZedBoard (Zynq-7020, timing
      met with a second placement), against the Xilinx core (above)
* [x] on hardware against the Xilinx core: decoding error rate equal within boot-to-boot
      variation, ACK 0.55–0.58 µs later, within the SIFS tolerance (above)
* [x] ACK delay trimmed with the driver register, measured on the board: register 18 = 46
      brings it back near the Xilinx core (−0.19 to +0.07 µs over two boots); the sender's
      hardware counted 87–94 % of the ACKs at 46 (above)
* [ ] ACK accepted by the sender: default setting against 46 in the same boot, sender's own MAC
* [x] where to set register 18 = 46 for `viterbi_lite` builds: our board setup script, after
      the driver and the channel are up, only for bitstreams whose `FPGA_GIT_REV` is on its list
      of `viterbi_lite` builds (now `50b55b4`); read back before each test and after channel
      changes. Not run on the board yet. **Every new `viterbi_lite` build's `FPGA_GIT_REV` has to
      be added to that list**; the board flow stops on a build that looks like `viterbi_lite`
      but is not listed.
* [x] 4-hour continuous run on the board: no stop, bad FCS 0.13–0.16 % per hour (above)
* [ ] why `viterbi_lite` decodes more frames than the Xilinx core in simulation (traceback
      depth, or latency in openofdm_rx's HT path?); not visible on hardware
* [x] licence: Apache-2.0, copyright Leo Zhang (`LICENSE`, SPDX headers in every source file)

## Contact

Leo Zhang, PhD · BitExact Labs · leo@bitexactlabs.com

Project page: <https://bitexactlabs.com/viterbi>. Questions about using `viterbi_lite` in your
openwifi build, or about other FPGA decoder work, are welcome.
