# Mini-ATE: a pocket-sized DFT and test platform on an FPGA

Mini-ATE rebuilds, in miniature, what a production chip tester (ATE) and on-chip Design-for-Test structures do together. A self-designed device under test is reachable **only through an IEEE 1149.1 JTAG port**. Its state registers form a **scan chain**, and a tester shifts in patterns, applies one functional clock and compares the responses with an **independent reference model**. A **stuck-at fault campaign** measures how good a pattern set really is.

The target platform is a **PYNQ-Z1** (Zynq-7020). The FPGA fabric holds the DUT with its test structures. The tester is external: a PC with an FT4232H JTAG adapter running OpenOCD. Later the ARM cores will take over that role.

## Results (Phase 1, simulation)

| Test | Result |
|---|---|
| IDCODE after TAP reset | `0x1A7E0001`, pass |
| BYPASS (1-bit delay) | pass |
| 85-bit scan chain flush test | pass |
| 200 random scan patterns vs. reference model | 0 mismatches |
| Fault campaign, 100 stuck-at faults, 64 random patterns | **96 % fault coverage** |
| + 2 deterministic top-up patterns | **100 % of the 98 testable faults** (2 faults are in redundant logic) |
| DUT_RESET instruction | pass |

Coverage vs. number of random patterns: 1 → 20 %, 4 → 35 %, 8 → 67 %, 16 → 95 %, 64 → 96 %.

The four faults the random patterns miss are textbook cases:

- `acc_zero` stuck-at-0 and the adder carry-out stuck-at-0 are **random-pattern resistant**. They need a 20-bit all-zero or an almost-full accumulator, which random states hit with a probability of about 10⁻⁶. One hand-computed pattern each finds them, which is exactly what an ATPG tool adds after random patterns.
- The `hold` opcode decode bit drives no logic. Both of its faults are **redundant** and untestable by definition.

## Results (Phase 2a, hardware on the PYNQ-Z1)

The same DUT RTL runs in the Zynq-7020 fabric (204 LUTs, 196 flip-flops, timing met). The tester is a PC with an FT4232H JTAG adapter on the PMOD pins, driven by OpenOCD. The test script ([`tester/mini_ate_tests.tcl`](tester/mini_ate_tests.tcl)) has its own reference model and the same xorshift generator as the testbench. With `SEED=1` it applies exactly the simulation's patterns.

| Test | Result on hardware |
|---|---|
| IDCODE (OpenOCD chain scan and explicit scan) | `0x1A7E0001`, pass |
| BYPASS | pass |
| 85-bit scan chain flush test | pass |
| 200 random scan patterns at 1 MHz TCK (simulation patterns) | 0 mismatches |
| 50,000 random scan patterns at 10 MHz TCK | **0 mismatches** |
| DUT_RESET instruction | pass |

TCK frequency sweep (shmoo), 10,000 patterns per point:

| TCK | Result |
|---|---|
| 1, 5, 10 MHz | pass, 0 mismatches |
| 15 MHz | about 2 % of patterns fail with single-bit read errors (always 0 → 1). The DUT responses themselves were correct, so the limit is the JTAG link, most likely the jumper-wire connection |
| 30 MHz | fails: OpenOCD no longer reads a valid IR capture value |

Throughput is about 5,000 patterns/s. USB round trips limit it, not TCK. The logs are in [`tester/logs/`](tester/logs/).

## Architecture

```
TDI -> [19 PI cells] -> [29-bit DUT scan chain] -> [37 PO cells] -> TDO
                 \                 |                   ^
                  +---> mac8_core (8x8 multiply-accumulate, combinational) ---+
```

| Instruction | Code | Data register |
|---|---|---|
| IDCODE | `0001` | 32-bit ID, selected after reset |
| SCAN | `0010` | 85-bit test chain. Shift-DR shifts, Capture-DR = one functional clock |
| DUT_RESET | `0011` | holds the DUT state register in reset |
| BYPASS | `1111` | 1-bit bypass |

- `rtl/dut/mac8_core.sv`: DUT logic (8×8 MAC, 20-bit accumulator, op counter, overflow), combinational only
- `rtl/dut/mac8_scan.sv`: state register with mux-D scan cells, written at RTL level so the scan structure is visible
- `rtl/jtag/jtag_tap.sv`: 16-state IEEE 1149.1 TAP controller with a 4-bit IR
- `rtl/top/ate_dut_top.sv`: TAP, IDCODE, BYPASS, PI/PO cells and DUT
- `rtl/dut/fi_pkg.sv`: simulation-only fault injection (stuck-at per selected net)
- `tb/tb_ate_top.sv`: JTAG master, independent reference model, xorshift pattern generator (reproducible, can be mirrored in Python), tests T1–T6
- `fpga/`: PYNQ-Z1 top level (heartbeat and status LEDs), constraints, non-project build script, prebuilt bitstream with timing and utilization reports
- `tester/`: OpenOCD configuration for the FT4232H, hardware test script (Jim Tcl), PowerShell runner

## Run it

Requires Vivado (tested with 2026.1) on Windows.

```powershell
cd sim
.\run_xsim.ps1
.\run_xsim.ps1 -PlusArgs "N_FPAT=128","SEED=7"
```

A full run takes about 6 seconds. The log in `sim/logs/` has one `FAULT` line per fault (site, bit, stuck value, how it was detected, first detecting pattern).

## Documentation

A detailed write-up in German (theory, architecture, implementation, results, 31 pages) is in [`docs/Mini-ATE_Dokumentation.pdf`](docs/Mini-ATE_Dokumentation.pdf). The LaTeX source (KOMA-Script) is in `docs/latex/`. Rebuild it with `pdflatex main.tex` (run twice), or upload the folder to Overleaf.

## Roadmap

| Phase | Content | Status |
|---|---|---|
| 1 | DUT, scan chain, JTAG TAP, self-checking testbench, simulated fault campaign | done |
| 2a | PYNQ-Z1 bitstream, external JTAG tester (FT4232H + OpenOCD), random patterns vs. reference model on hardware, TCK shmoo | done |
| 2b | Fault injection through a JTAG config register, measured coverage curve on hardware; tester on the ARM cores (JTAG over AXI GPIO) | planned |
| 3 | Memory BIST (March C−) for a block RAM, logic BIST with LFSR + MISR | planned |
| 4 | Gate-level stuck-at fault simulation and patterns from an open-source ATPG tool | planned |
| 5 | UVM environment (JTAG agent, scoreboard, coverage) | planned |
| 6 | MCP server so that an LLM can build, program, run tests and explain reports | planned |

## License

MIT, see [`LICENSE`](LICENSE).
