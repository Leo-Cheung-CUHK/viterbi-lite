#!/usr/bin/env python3
# Copyright 2026 Leo Zhang
# SPDX-License-Identifier: Apache-2.0
"""Bit-exact check of viterbi_lite against the model on Vivado xsim (Windows or Linux).

  python tb/run_xsim.py [--frames 24] [--seeds 11 12] [--gaps 0 30 50 90] [--L 44]
  python tb/run_xsim.py --netlist <dut.v> [--frames 40] [--seeds 21 22] [--gaps 0 30 90]

Without --netlist: the RTL (src/viterbi_lite.sv) in tb/tb_viterbi_lite.sv.
With --netlist: a routed funcsim netlist of the drop-in wrapper viterbi_v7_0 (the dut.v that
compare/vit_compare.tcl writes to <out>/sim_<part>_lite*/) in tb/netlist/tb_vl_netlist.sv,
with the UNISIM library; this also checks that the wrapper drops the stale input after reset.

Needs XILINX_VIVADO (or xvlog/xelab/xsim on PATH) and numpy. The vectors come from
model/gen_vectors.py. Work files go to --build (default build/xsim). Exit code 0 = all PASS.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def tool(name):
    ext = ".bat" if os.name == "nt" else ""
    viv = os.environ.get("XILINX_VIVADO")
    if viv:
        p = os.path.join(viv, "bin", name + ext)
        if os.path.exists(p):
            return p
    p = shutil.which(name + ext) or shutil.which(name)
    if not p:
        sys.exit(f"{name} not found: set XILINX_VIVADO or put Vivado's bin on PATH")
    return p


def run(cmd, cwd, log):
    with open(os.path.join(cwd, log), "w") as f:
        r = subprocess.run(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT)
    if r.returncode != 0:
        sys.exit(f"failed: {' '.join(cmd)} (see {os.path.join(cwd, log)})")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--netlist", help="routed funcsim netlist (dut.v) of viterbi_v7_0")
    ap.add_argument("--frames", type=int, default=None)
    ap.add_argument("--seeds", type=int, nargs="+", default=None)
    ap.add_argument("--gaps", type=int, nargs="+", default=None)
    ap.add_argument("--L", type=int, default=44, help="block length (RTL run only; the wrapper uses 44)")
    ap.add_argument("--build", default=os.path.join(ROOT, "build", "xsim"))
    a = ap.parse_args()
    nl = a.netlist is not None
    frames = a.frames or (40 if nl else 24)
    seeds = a.seeds or ([21, 22] if nl else [11, 12])
    gaps = a.gaps or ([0, 30, 90] if nl else [0, 30, 50, 90])
    if nl and a.L != 44:
        sys.exit("--netlist: the wrapper is built with L = 44")

    b = os.path.abspath(os.path.join(a.build, "netlist" if nl else f"rtl_L{a.L}"))
    os.makedirs(b, exist_ok=True)
    for s in seeds:
        subprocess.run([sys.executable, os.path.join(ROOT, "model", "gen_vectors.py"), os.path.join(b, f"vec_{s}"),
                        "--frames", str(frames), "--seed", str(s), "--L", str(a.L)],
                       check=True, stdout=subprocess.DEVNULL)

    if nl:
        glbl = os.path.join(os.environ.get("XILINX_VIVADO", ""), "data", "verilog", "src", "glbl.v")
        if not os.path.exists(glbl):
            sys.exit("--netlist needs XILINX_VIVADO (for glbl.v and the UNISIM library)")
        run([tool("xvlog"), os.path.abspath(a.netlist), glbl], b, "xvlog_dut.log")
        run([tool("xvlog"), "-sv", os.path.join(HERE, "netlist", "tb_vl_netlist.sv")], b, "xvlog_tb.log")
        run([tool("xelab"), "tb_vl_netlist", "glbl", "-L", "unisims_ver", "-L", "secureip", "-s", "snap",
             "-timescale", "1ns/1ps"], b, "xelab.log")
    else:
        run([tool("xvlog"), "-sv", os.path.join(ROOT, "src", "viterbi_lite.sv"),
             os.path.join(HERE, "tb_viterbi_lite.sv")], b, "xvlog.log")
        # argument file: xelab.bat splits arguments at '=' (L=44)
        with open(os.path.join(b, "xelab.args"), "w") as f:
            f.write(f"tb_viterbi_lite -generic_top L={a.L} -s snap -timescale 1ns/1ps\n")
        run([tool("xelab"), "-f", "xelab.args"], b, "xelab.log")

    fail = 0
    for s in seeds:
        for g in gaps:
            # plusargs through an argument file: xsim.bat splits arguments at '='
            args = f"run_{s}_{g}.args"
            with open(os.path.join(b, args), "w") as f:
                f.write(f"snap -R -testplusarg VEC=vec_{s} -testplusarg GAP={g} -testplusarg SEED={s} "
                        f"-log xsim_{s}_{g}.log\n")
            r = subprocess.run([tool("xsim"), "-f", args], cwd=b, capture_output=True, text=True)
            m = re.search(r"^(PASS|FAIL).*$", r.stdout, re.M)
            line = m.group(0) if m else "FAIL no result line (see xsim log)"
            print(f"seed={s} gap={g}: {line}")
            if not line.startswith("PASS"):
                fail = 1
    print("ALL PASS" if not fail else "FAILED")
    return fail


if __name__ == "__main__":
    sys.exit(main())
