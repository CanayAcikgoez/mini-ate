#!/usr/bin/env python3
"""mini_ate_pynq.py -- the Zynq ARM cores as the tester (phase 2c).

Loads the overlay mini_ate_ps.bit/.hwh and drives the DUT's JTAG pins by
bit-banging an AXI GPIO from Python. No PC, no adapter, no wires.

Mirrors tb/tb_ate_top.sv and tester/mini_ate_tests.tcl:

  T1  IDCODE after TAP reset
  T2  BYPASS: 1-bit delay
  T3  scan chain flush (2 x chain length in one shift)
  T4  N_PAT random scan patterns vs. an independent reference model
  T7  FI_CFG write / read back
  T5  fault campaign: every stuck-at fault switched on through FI_CFG,
      N_FPAT random patterns + 2 top-up patterns per fault
  T6  DUT_RESET clears the state register

Same xorshift32 generator, drawn in the same order as the testbench, so the
same seed gives the same patterns. Output lines (RESULT, FAULT, CURVE) have the
simulation's format; tester/compare_faults.ps1 compares them fault by fault.

Run as root on the PYNQ (overlay loading needs it):
  python3 mini_ate_pynq.py [--n-pat 200] [--n-fpat 64] [--seed 1] [--log file]
"""
import argparse
import os
import sys
import time

from pynq import MMIO, Overlay

PI_W, ST_W, PO_W = 19, 29, 37
L = PI_W + ST_W + PO_W                     # 85
IDCODE = 0x1A7E0001
I_IDCODE, I_SCAN, I_DUT_RESET, I_FI_CFG, I_BYPASS = 0x1, 0x2, 0x3, 0x4, 0xF

SITES = ["FI_PROD", "FI_SUM", "FI_CNTINC", "FI_OPDEC", "FI_ZERO"]
WIDTHS = [16, 21, 8, 4, 1]


# ---- JTAG master over AXI GPIO ----------------------------------------------------
class GpioJtag:
    """Channel 1 (offset 0x0) = {TRST#, TDI, TMS, TCK}, channel 2 (0x8) = TDO."""
    TCK, TMS, TDI, TRST = 1, 2, 4, 8

    def __init__(self, base):
        self.mmio = MMIO(base, 0x10000)
        self.reg = self.mmio.array          # numpy view of the registers, fast path
        self.reg[0] = self.TRST             # TCK low, TRST# released

    def trst_pulse(self):
        self.reg[0] = 0
        self.reg[0] = self.TRST

    def clock(self, tms, tdi):
        """One TCK period. TMS/TDI are set with TCK low (this write is also the
        falling edge of the previous period, where the DUT updates TDO), TDO is
        read before the rising edge, then TCK rises and the DUT samples."""
        v = self.TRST | (self.TMS if tms else 0) | (self.TDI if tdi else 0)
        reg = self.reg
        reg[0] = v
        tdo = int(reg[2]) & 1
        reg[0] = v | self.TCK
        return tdo

    def idle(self):
        self.reg[0] = self.TRST             # final falling edge, TCK rests low

    def tap_reset(self):
        for _ in range(5):
            self.clock(1, 0)
        self.clock(0, 0)                    # Run-Test/Idle
        self.idle()

    def irscan(self, ir, n=4):
        for t in (1, 1, 0, 0):              # Sel-DR, Sel-IR, Capture-IR, Shift-IR
            self.clock(t, 0)
        for i in range(n):
            self.clock(i == n - 1, (ir >> i) & 1)
        self.clock(1, 0)                    # Update-IR
        self.clock(0, 0)                    # Run-Test/Idle
        self.idle()

    def drscan(self, value, n):
        """Shift n bits LSB first (bit 0 goes in first), return the n bits that
        came out (bit 0 came out first)."""
        for t in (1, 0, 0):                 # Sel-DR, Capture-DR, Shift-DR
            self.clock(t, 0)
        out = 0
        for i in range(n):
            out |= self.clock(i == n - 1, (value >> i) & 1) << i
        self.clock(1, 0)                    # Update-DR
        self.clock(0, 0)                    # Run-Test/Idle
        self.idle()
        return out


# ---- xorshift32, identical to the testbench -------------------------------------------
class Rng:
    def __init__(self, seed):
        self.s = (seed or 1) & 0xFFFFFFFF

    def next(self):
        s = self.s
        s ^= (s << 13) & 0xFFFFFFFF
        s ^= s >> 17
        s ^= (s << 5) & 0xFFFFFFFF
        self.s = s
        return s

    def pi(self):
        p = self.next() & 0x7FFFF
        en = 1 if (self.next() % 4) != 0 else 0
        return (p & 0x3FFFF) | (en << 18)

    def st(self):
        return self.next() & 0x1FFFFFFF


# ---- chain mapping --------------------------------------------------------------------
# Shift order: the first bit shifted in ends up deepest in the chain (po[36],
# next to TDO), the last one in pi[0] (next to TDI).
def chain_word(po, st, pi):
    v, i = 0, 0
    for b in range(36, -1, -1):
        v |= ((po >> b) & 1) << i; i += 1
    for b in range(28, -1, -1):
        v |= ((st >> b) & 1) << i; i += 1
    for b in range(18, -1, -1):
        v |= ((pi >> b) & 1) << i; i += 1
    return v


def split_resp(v):
    po = st = pi = 0
    for j in range(37):
        po |= ((v >> j) & 1) << (36 - j)
    for j in range(29):
        st |= ((v >> (37 + j)) & 1) << (28 - j)
    for j in range(19):
        pi |= ((v >> (66 + j)) & 1) << (18 - j)
    return po, st, pi


# ---- reference model, from the specification in mac8_core.sv's header -------------------
def ref_model(pi, st):
    a, b = pi & 0xFF, (pi >> 8) & 0xFF
    op, en = (pi >> 16) & 3, (pi >> 18) & 1
    acc, cnt, ovf = st & 0xFFFFF, (st >> 20) & 0xFF, (st >> 28) & 1
    prod = a * b
    po = (int(acc == 0) << 36) | (prod << 20) | acc
    stn = st
    if en:
        if op == 1:
            s = acc + prod
            stn = ((ovf | ((s >> 20) & 1)) << 28) | (((cnt + 1) & 0xFF) << 20) | (s & 0xFFFFF)
        elif op == 2:
            stn = (1 << 20) | prod
        elif op == 3:
            stn = 0
    return stn, po


class Tester:
    def __init__(self, jtag, log):
        self.j = jtag
        self.log = log
        self.errors = 0

    def out(self, line):
        print(line)
        self.log.write(line + "\n")
        self.log.flush()

    def result(self, name, ok, text):
        if not ok:
            self.errors += 1
        self.out(f"RESULT {name} {text} {'PASS' if ok else 'FAIL'}")

    def apply_list(self, pis, sts, verbose):
        """Response of pattern k is unloaded while pattern k+1 is loaded; one
        extra load unloads the last one. Returns (n_bad, first_bad)."""
        n = len(pis)
        n_bad, first_bad = 0, -1
        pi_prev = st_prev = 0
        for k in range(n + 1):
            pi, st = (pis[k], sts[k]) if k < n else (0, 0)
            o = self.j.drscan(chain_word(0, st, pi), L)
            if k > 0:
                st_n, po_n = ref_model(pi_prev, st_prev)
                po_r, st_r, pi_r = split_resp(o)
                if po_r != po_n or st_r != st_n or pi_r != pi_prev:
                    n_bad += 1
                    if first_bad < 0:
                        first_bad = k - 1
                    if verbose and n_bad <= 3:
                        self.out(f"  pattern {k-1} mismatch: po {po_r:010x}/{po_n:010x} "
                                 f"st {st_r:08x}/{st_n:08x} pi {pi_r:05x}/{pi_prev:05x} (got/exp)")
            pi_prev, st_prev = pi, st
        return n_bad, first_bad

    def run_patterns(self, rng, n, verbose):
        pis, sts = [], []
        for _ in range(n):
            pis.append(rng.pi())
            sts.append(rng.st())
        return self.apply_list(pis, sts, verbose)

    def run_topup(self):
        # D1: acc = 0, hold -> acc_zero = 1; D2: acc = FFFFF, cnt = 5, mac 255*255
        return self.apply_list([0x40000, 0x5FFFF], [0, 0x5FFFFF], False)

    def set_fault(self, cfg):
        self.j.irscan(I_FI_CFG)
        back = self.j.drscan(cfg, 10)
        self.j.irscan(I_SCAN)
        return back

    def run(self, n_pat, n_fpat, seed):
        j = self.j
        rng = Rng(seed)
        j.trst_pulse()
        j.tap_reset()

        # T1
        idc = j.drscan(0, 32)
        self.result("T1", idc == IDCODE, f"IDCODE read 0x{idc:08x} (expected 0x{IDCODE:08x})")

        # T2
        j.irscan(I_BYPASS)
        o = j.drscan(0xC0FFEE11, 33)
        self.result("T2", (o >> 1) == 0xC0FFEE11 and (o & 1) == 0,
                    f"BYPASS: out[32:1] 0x{o >> 1:08x}, out[0] {o & 1}")

        # T3
        j.irscan(I_SCAN)
        p = 0
        for i in range(0, L, 32):
            p |= rng.next() << i
        p &= (1 << L) - 1
        o = j.drscan(p | ((~p & ((1 << L) - 1)) << L), 2 * L)
        self.result("T3", (o >> L) == p, f"chain flush, length {L}:")

        # T4
        t0 = time.time()
        nb, _ = self.run_patterns(rng, n_pat, True)
        dt = time.time() - t0
        self.result("T4", nb == 0, f"{n_pat} random scan patterns vs reference model: {nb} mismatches")
        self.out(f"INFO T4 {n_pat} patterns in {dt*1000:.0f} ms ({n_pat/dt:.1f} patterns/s, ARM bit-bang)")

        # T7
        cfg = (1 << 9) | (0 << 8) | (3 << 5) | 2
        self.set_fault(cfg)
        back = self.set_fault(0)
        self.result("T7", back == cfg, f"FI_CFG write/read back 0x{back:03x} (expected 0x{cfg:03x})")

        # T5
        if n_fpat > 0:
            n_faults = n_det = n_top = n_red = 0
            det_at = []
            t0 = time.time()
            for s, w in enumerate(WIDTHS):
                for bt in range(w):
                    for v in range(2):
                        self.set_fault((1 << 9) | (v << 8) | (s << 5) | bt)
                        frng = Rng(((seed ^ 0x5A5A1234) | 1) & 0xFFFFFFFF)
                        nb, fb = self.run_patterns(frng, n_fpat, False)
                        n_faults += 1
                        how = "random"
                        if nb > 0:
                            n_det += 1
                        else:
                            nb2, _ = self.run_topup()
                            if nb2 > 0:
                                n_top += 1
                                how = "topup"
                            else:
                                how = "undetected"
                        if s == 3 and bt == 0:
                            n_red += 1
                            how += "_redundant"
                        det_at.append(fb)
                        self.out(f"FAULT {SITES[s]},{bt},sa{v},{how},{fb}")
            self.set_fault(0)
            dt = time.time() - t0
            self.out(f"RESULT T5 fault campaign: {n_faults} stuck-at faults, {n_det} detected with "
                     f"{n_fpat} random patterns -> coverage {100.0*n_det/n_faults:.1f} %")
            self.out(f"RESULT T5 + 2 deterministic top-up patterns: {n_top} more detected -> "
                     f"{100.0*(n_det+n_top)/n_faults:.1f} % of all, "
                     f"{100.0*(n_det+n_top)/(n_faults-n_red):.1f} % of {n_faults-n_red} testable "
                     f"({n_red} redundant)")
            for cp in (1, 2, 4, 8, 16, 32, 64, 128, 256):
                if cp > n_fpat:
                    break
                c = sum(1 for f in det_at if 0 <= f < cp)
                self.out(f"CURVE {cp} patterns: {100.0*c/n_faults:.1f} %")
            self.out(f"INFO T5 campaign took {dt*1000:.0f} ms")
            nb, _ = self.run_patterns(Rng(seed + 1), 50, True)
            self.result("T5", nb == 0, f"fault switched off again, 50 patterns: {nb} mismatches")

        # T6
        j.irscan(I_SCAN)
        j.drscan(chain_word(0, 0x1FFFFFFF, 0), L)
        j.irscan(I_DUT_RESET)
        j.irscan(I_SCAN)
        _, st_r, _ = split_resp(j.drscan(chain_word(0, 0, 0), L))
        self.result("T6", st_r == 0, f"DUT_RESET: state after reset 0x{st_r:08x}")

        self.out(f"MINI_ATE_PYNQ: {'ALL TESTS PASSED' if self.errors == 0 else 'FAILED'} "
                 f"({self.errors} errors)")
        return self.errors


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    here = os.path.dirname(os.path.abspath(__file__))
    ap.add_argument("--overlay", default=os.path.join(here, "mini_ate_ps.bit"))
    ap.add_argument("--n-pat", type=int, default=200)
    ap.add_argument("--n-fpat", type=int, default=64)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--log", default=None)
    a = ap.parse_args()

    log_path = a.log or os.path.join(here, time.strftime("pynq_tests_%Y%m%d_%H%M%S.log"))
    t0 = time.time()
    ol = Overlay(a.overlay)
    base = ol.ip_dict["jtag_gpio"]["phys_addr"]
    with open(log_path, "w") as log:
        t = Tester(GpioJtag(base), log)
        t.out(f"INFO overlay {os.path.basename(a.overlay)} loaded in {time.time()-t0:.2f} s, "
              f"jtag_gpio at 0x{base:08x}")
        t.out(f"INFO N_PAT {a.n_pat} N_FPAT {a.n_fpat} SEED {a.seed}")
        errors = t.run(a.n_pat, a.n_fpat, a.seed)
    print(f"log: {log_path}")
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
