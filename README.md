# Mini-ATE: a pocket-sized DFT and test platform on an FPGA

Mini-ATE rebuilds, in miniature, what a production chip tester (ATE) and on-chip Design-for-Test structures do together. A self-designed device under test is reachable **only through an IEEE 1149.1 JTAG port**. Its state registers form a **scan chain**, and a tester shifts in patterns, applies one functional clock and compares the responses with an **independent reference model**. A **stuck-at fault campaign** measures how good a pattern set really is.

The target platform is a **PYNQ-Z1** (Zynq-7020). The FPGA fabric holds the DUT with its test structures. There are two testers: an external one (a PC with an FT4232H JTAG adapter running OpenOCD) and one in Python on the board's own ARM cores.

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

## Results (Phase 2, hardware on the PYNQ-Z1)

The same DUT RTL runs in the Zynq-7020 fabric (284 LUTs, 216 flip-flops, timing met). The tester is a PC with an FT4232H JTAG adapter on the PMOD pins, driven by OpenOCD. The test script ([`tester/mini_ate_tests.tcl`](tester/mini_ate_tests.tcl)) has its own reference model and the same xorshift generator as the testbench. With the same seed it applies exactly the simulation's patterns (checked bit for bit).

For the fault campaign the DUT has a **hardware fault injector**: the JTAG instruction `FI_CFG` selects one fault-site net, one bit and a stuck value. The tester switches on one stuck-at fault at a time, applies the patterns and checks whether any response differs from the fault-free reference model.

| Test | Result on hardware |
|---|---|
| IDCODE (OpenOCD chain scan and explicit scan) | `0x1A7E0001`, pass |
| BYPASS | pass |
| 85-bit scan chain flush test | pass |
| 50,000 random scan patterns at 10 MHz TCK (phase 2 bitstream) | **0 mismatches** |
| FI_CFG register write / read back | pass |
| Fault campaign, 100 stuck-at faults, 64 random patterns | **96 % fault coverage** |
| + 2 deterministic top-up patterns | **100 % of the 98 testable faults** |
| Hardware vs. simulation, fault by fault (class and first detecting pattern) | **100 of 100 identical**, for SEED 1 / 64 patterns at 1 MHz and SEED 7 / 256 patterns at 10 MHz |
| DUT_RESET instruction | pass |

The measured coverage curve on hardware is the simulated one: 1 → 20 %, 2 → 26 %, 4 → 35 %, 8 → 67 %, 16 → 95 %, 64 → 96 %. A full campaign (100 faults × 66 patterns) takes 1.7 s at 1 MHz TCK.

TCK frequency sweep (shmoo):

| TCK | Result |
|---|---|
| 1, 5 MHz | pass, 0 mismatches (10,000 to 50,000 patterns per point) |
| 10 MHz | marginal: 0 of 50,000 patterns failed with the phase 2 bitstream, 6 to 9 of 50,000 (single-bit read errors, 0 → 1) on a later day with the phase 3 bitstream, whose TDO path is only 0.3 ns longer. 5 MHz is the safe setting for this wiring |
| 15 MHz | about 2 % of 10,000 patterns fail with single-bit read errors, always 0 → 1 in the PI cells, which are shifted out last. The DUT responses themselves were correct, so the limit is the JTAG link, most likely the jumper-wire connection |
| 30 MHz | fails: OpenOCD no longer reads a valid IR capture value |

Throughput is about 5,000 patterns/s. USB round trips limit it, not TCK. The logs and the fault-by-fault comparisons are in [`tester/logs/`](tester/logs/).

### Phase 2c: the ARM cores as the tester

A second overlay ([`fpga/build_ps.tcl`](fpga/build_ps.tcl)) puts the same DUT next to the Zynq processing system. An AXI GPIO drives TCK, TMS, TDI and TRST# and reads TDO inside the chip, so no adapter and no wires are needed. A Python tester on the board's ARM cores ([`python/mini_ate_pynq.py`](python/mini_ate_pynq.py), PYNQ 3.0) loads the overlay and bit-bangs JTAG through the GPIO registers. It has its own reference model and generator and the same output format as the other testers.

| Test on the ARM tester | Result |
|---|---|
| IDCODE, BYPASS, chain flush, FI_CFG read back, DUT_RESET | pass |
| 10,000 random scan patterns | 0 mismatches |
| Fault campaign, 64 random patterns + 2 top-up | 96 %, 100 % of the testable faults |
| Fault by fault vs. simulation (SEED 1 / 64 patterns and SEED 7 / 256 patterns) | **100 of 100 identical** in both |

Simulation, the PC tester and the ARM tester agree fault for fault. Bit-banging from Python reaches about 450 patterns/s (a full 64-pattern campaign takes 14 s). Without a network, files reach the board over the serial console ([`python/push_serial.ps1`](python/push_serial.ps1)).

## Results (Phase 3, built-in self-test)

The chip now tests parts of itself. Both BIST engines run on TCK: the tester starts them through JTAG, gives them clocks in Run-Test/Idle and reads back a status register (the RUNBIST idea of IEEE 1149.1).

### Memory BIST

A 256 × 16 block RAM ([`rtl/bist/mbist.sv`](rtl/bist/mbist.sv)) with a March test engine (MATS+, March C−, MSCAN) and a memory fault injector (`MFI_CFG`) for the four classic memory fault models. The expected result of every algorithm on every fault follows from March test theory, and the run must reproduce it.

| Injected memory fault | MATS+ (5N) | March C− (10N) | MSCAN (4N) |
|---|:-:|:-:|:-:|
| Stuck-at 0, word 17 bit 3 | ✓ | ✓ | ✓ |
| Stuck-at 1, word 200 bit 15 | ✓ | ✓ | ✓ |
| Transition fault, cannot rise (word 5) | ✓ | ✓ | ✓ |
| Transition fault, cannot fall (word 99) | – | ✓ | – |
| Address decoder fault 10 → 20 | ✓ | ✓ | – |
| Address decoder fault 200 → 50 | ✓ | ✓ | – |
| Coupling fault (inversion), rising 30 → 40 | ✓ | ✓ | – |
| Coupling fault (inversion), rising 40 → 30 | ✓ | ✓ | ✓ |
| Coupling fault (inversion), falling 60 → 70 | – | ✓ | – |
| Coupling fault (inversion), falling 70 → 60 | ✓ | ✓ | – |
| **Detected** | **8 / 10** | **10 / 10** | **4 / 10** |

All 30 cells agree with theory, in simulation and on both hardware testers. March C− is the only algorithm that finds every fault class, which is why it is the industry default.

### Logic BIST

A PRPG (32-bit LFSR) fills the 85-bit scan chain, one capture clock applies the pattern, and a 32-bit signature register (SISR) compacts the responses ([`rtl/bist/lbist.sv`](rtl/bist/lbist.sv)). All three testers predict the signature with their own software model; the hardware signature matches it bit for bit (16, 64 and 256 patterns). For coverage, every stuck-at fault is switched on through `FI_CFG` and the signature compared with the fault-free one:

| LBIST patterns | 16 | 64 | 256 |
|---|:-:|:-:|:-:|
| Faults detected (of 100) | 67 | 94 | 96 |

The 4 faults LBIST misses are the same 4 the tester's random patterns miss: the 2 random-pattern-resistant faults and the 2 redundant ones.

### Simulation vs. hardware

| | Scan campaign (100 faults) | MBIST (30 runs) | LBIST (100 faults × 3) |
|---|:-:|:-:|:-:|
| PC tester (FT4232H, 5 MHz), SEED 1 and SEED 7 | identical | identical | identical |
| ARM tester (Python on the Zynq), SEED 1 | identical | identical | identical |

Identical means every line: fault class, first detecting pattern, first failing March element and address, number of failing reads and detection per LBIST length.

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
| FI_CFG | `0100` | 10-bit fault injection register `{en, value, site, bit}`. Cleared by TAP reset |
| MBIST | `0101` | 48-bit memory BIST control and status (start, algorithm, first failure, fail count) |
| MFI_CFG | `0110` | 24-bit memory fault injection `{en, type, value, a, b, bit}`. Cleared by TAP reset |
| LBIST | `0111` | 48-bit logic BIST control and status (start, pattern count, signature) |
| BYPASS | `1111` | 1-bit bypass |

- `rtl/dut/mac8_core.sv`: DUT logic (8×8 MAC, 20-bit accumulator, op counter, overflow), combinational only, with the hardware fault injector on five fault-site nets
- `rtl/dut/mac8_scan.sv`: state register with mux-D scan cells, written at RTL level so the scan structure is visible
- `rtl/jtag/jtag_tap.sv`: 16-state IEEE 1149.1 TAP controller with a 4-bit IR
- `rtl/top/ate_dut_top.sv`: TAP, IDCODE, BYPASS, FI_CFG, MBIST, MFI_CFG, LBIST, PI/PO cells and DUT
- `rtl/bist/mbist.sv`, `rtl/bist/lbist.sv`: memory BIST (RAM, fault models, March engine) and logic BIST (PRPG, SISR, chain control)
- `rtl/dut/fi_pkg.sv`: simulation-only fault injection on the same nets, set directly by the testbench
- `tb/tb_ate_top.sv`: JTAG master, independent reference model, xorshift pattern generator (reproducible, can be mirrored in Python), tests T1–T9 (T7 repeats the fault campaign through FI_CFG and checks every fault against fi_pkg; T8 MBIST matrix vs. theory; T9 LBIST signature vs. model and LBIST coverage)
- `fpga/`: PYNQ-Z1 top level (heartbeat and status LEDs), constraints, non-project build script, prebuilt bitstream with timing and utilization reports
- `tester/`: OpenOCD configuration for the FT4232H, hardware test script (Jim Tcl), PowerShell runner, fault-by-fault comparison with the simulation log
- `fpga/build_ps.tcl`, `fpga/rtl/mini_ate_ps_top.sv`, `fpga/overlay/`: PYNQ overlay with Zynq PS and AXI GPIO as the JTAG master (phase 2c), prebuilt `.bit` + `.hwh`
- `python/`: Python tester for the ARM cores, serial file transfer, logs

## Run it

Requires Vivado (tested with 2026.1) on Windows.

```powershell
cd sim
.\run_xsim.ps1
.\run_xsim.ps1 -PlusArgs "N_FPAT=128","SEED=7"
```

A full run takes about 20 seconds. The log in `sim/logs/` has one `FAULT` line per fault (site, bit, stuck value, how it was detected, first detecting pattern).

On the board (PYNQ-Z1, FT4232H channel B wired to the PMOD pins listed in [`fpga/constraints/pynq_z1.xdc`](fpga/constraints/pynq_z1.xdc), Vivado and OpenOCD installed):

```powershell
cd tester
.\run_board.ps1 -Khz 5000                        # load bitstream, run T1–T9
.\run_board.ps1 -NoProgram -NFpat 256 -Seed 7 -Khz 5000
.\compare_faults.ps1 -HwLog logs\<hw log> -SimLog ..\sim\logs\<sim log with the same seed>
```

Rebuild the bitstream with `vivado -mode batch -source fpga/build.tcl`.

On the ARM cores (PYNQ 3.0 image, root shell on the board, files in one folder):

```bash
python3 mini_ate_pynq.py --n-pat 10000 --n-fpat 256 --seed 7
```

Do not load a bitstream over JTAG (Vivado) while PYNQ Linux is using the overlay: after that, the next run of the ARM tester froze the board, most likely because an AXI access to the PL found no slave. Reboot the board before switching back to the ARM tester.

## Documentation

A detailed write-up in German (theory, architecture, implementation, simulation and hardware results, built-in self-test, 47 pages, state of phase 3) is in [`docs/Mini-ATE_Dokumentation.pdf`](docs/Mini-ATE_Dokumentation.pdf). The LaTeX source (KOMA-Script) is in `docs/latex/`. Rebuild it with `pdflatex main.tex` (run twice), or upload the folder to Overleaf.

## Roadmap

| Phase | Content | Status |
|---|---|---|
| 1 | DUT, scan chain, JTAG TAP, self-checking testbench, simulated fault campaign | done |
| 2a | PYNQ-Z1 bitstream, external JTAG tester (FT4232H + OpenOCD), random patterns vs. reference model on hardware, TCK shmoo | done |
| 2b | Hardware fault injection over JTAG (FI_CFG), fault campaign on hardware, fault-by-fault match with simulation | done |
| 2c | Tester in Python on the ARM cores (JTAG over AXI GPIO), no PC or adapter needed | done |
| 3 | Memory BIST (March C−, MATS+, MSCAN) with injectable memory faults, logic BIST with PRPG + signature register, on both testers | done |
| 4 | Gate-level stuck-at fault simulation and patterns from an open-source ATPG tool | planned |
| 5 | UVM environment (JTAG agent, scoreboard, coverage) | planned |
| 6 | MCP server so that an LLM can build, program, run tests and explain reports | planned |

## License

MIT, see [`LICENSE`](LICENSE).
