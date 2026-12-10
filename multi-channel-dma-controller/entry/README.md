# Multi-Channel AXI4 DMA Controller (`dma`): UVM verification entry

A self-checking SystemVerilog/UVM environment for the Moores Lab "multi-channel-dma-controller" sample (DMA-MAS-001 v1.2 plus the v1.3 addendum on AXI IDs).
It contains:
- an APB3 host agent, plus external-start and reset control;
- a reactive AXI4 memory slave with random back-pressure, several outstanding writes and error regions;
- a register model and per-transfer predictor written from the MAS and the register XML;
- a scoreboard that checks every AXI burst and every written byte, completion, status and interrupts;
- black-box SVA on the AXI4 master port, the interrupts and the APB3 register port, white-box SVA on the arbiter, data buffer and descriptor queue, twelve covergroups and 22 tests;
- confirmed RTL bugs, and a mutation script that shows the checks catch faults.

Document map: `testplan.md` holds requirements, ambiguities, checks, tests, traceability and coverage. `dut_bugs/` holds the bug reports and a reference-fixed RTL copy.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`dma_v2_mas.pdf`, `dma_v2_register.xml`); every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities (AMB-*), environment, checks (CHK-*/A_*), tests (TS-*), traceability, coverage, failure-mode table |
| `tb/dma_ctl_if.sv` | Clock/reset, external start inputs, interrupt outputs, cycle counter. The AXI4 and APB pins use the bundle's own `AXI4_if` / `APB_if`. |
| `tb/dma_items.sv` | Host operation item, APB / interrupt / AXI observation items, transfer record |
| `tb/dma_host_agent.sv` | APB3 master driver (edge-aligned SETUP, PREADY timeout; also external start pulses, synchronous reset, reset during an APB write, reset glitch), APB/interrupt monitor, agent |
| `tb/dma_axi_slave.sv` | Reactive AXI4 memory slave, AXI monitor, agent |
| `tb/dma_predictor.sv` | Register model and start rules, written from the MAS and `dma_v2_register.xml` only |
| `tb/dma_scoreboard.sv` | Per-transfer tracking (including starts latched while busy), AXI burst rules, byte-level write checking, completion and outcome, status, interrupts, round-robin bound, drain, non-vacuity floors |
| `tb/dma_env.sv`, `dma_env_cfg.sv`, `dma_pkg.sv`, `tb_top.sv`, `files.f` | Environment, config (slave behaviour and test floors), package, top, filelist |
| `sva/dma_sva_pkg.sv`, `sva/dma_sva.sv` | `dma_sva_pkg`: UVM-free failure/hit counters shared by every checker. `dma_sva`: AXI4 handshake, WLAST framing (AWLEN FIFO), outstanding-transaction limit (A_OUTS_RD/WR), liveness, burst, ID, X and reset assertions plus covers. `dma_apb_sva`: APB3 sequencing, stability, PREADY/PRDATA rules plus covers. Both instantiated in `tb_top`. Bound into the RTL: `dma_arb_sva` (round-robin order, one-hot grant) in `dma_rr_arbiter`; `dma_occ_sva` (no overflow/underflow, occupancy count) in `dma_fifo` and `dma_desc_queue` |
| `cov/dma_coverage.sv`, `cov/dma_apb_phase_cov.sv` | Twelve covergroups (transfer, arbitration, error position, burst, W strobe, response, AXI timing, register fields, interrupt routing, interrupt pins, reset; APB phase transitions sampled every clock); one `FCOV` line per group at the end of each run |
| `cov/fcov_exclusions.txt`, `cov/fcov_expected.txt`, `scripts/fcov_union.py` | Cross cells excluded by `binsof` selects (Verilator does not mark them), expected bin counts for the channel coverpoints (FCOV-BINCOUNT check), and the script that merges every run's coverage file into the bin-level union (`results/evidence/fcov_union.txt`) and checks a single run (`--run`, used by `run.sh` to fail on an illegal bin) |
| `tests/dma_seq_lib.sv`, `tests/dma_tests.sv` | Host sequences and tests (TS-01..TS-22) |
| `tests/directed.list`, `tests/random.list` | Regression lists |
| `dut_bugs/README.md`, `dut_bugs/BUG-00*.md` | Bug index and hypotheses H-01..H-06 (spec-ambiguous observations, not claimed as bugs); one report per confirmed RTL bug: spec reference, RTL location, reproduction, expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL (edits marked `[FIX BUG-00n]`). It shows the environment passes on a spec-correct DUT and is the base for mutation testing. **Not** the shipped DUT. |
| `scripts/gen_feature_model.py`, `reports/extract-verification-features-report/moore-report.json` (+ `moore-report.md`) | Machine-readable feature model generated from the testplan: features (requirement families) -> requirements -> tests, checks and coverage; the Markdown twin shows the same model as tables. `scripts/check_docs.sh` fails if it is out of date |
| `scripts/build.sh`, `run.sh`, `regress.sh`, `mutate.sh` | Build, single test, regression, mutation testing |

## Simulator and setup

- **Verilator 5.049** (oss-cad-suite), `--binary --timing --assert --coverage-user`. UVM needs Verilator ≥ 5.036.
- **UVM:** Accellera `uvm-core` 2020.3.1 (IEEE 1800.2-2020), compiled with `+define+UVM_NO_DPI`.
- **z3** on `PATH` for Verilator constrained randomization (oss-cad-suite ships it).
- bash, sed, grep, perl (mutation script).

```bash
export PATH=$HOME/oss-cad-suite/bin:$PATH            # verilator + z3
export UVM_HOME=/path/to/uvm-core                     # git clone -b 2020.3.1 https://github.com/accellera-official/uvm-core
export BUILD_JOBS=4                                   # optional: limit verilator -j on small machines
```

## Pointing the testbench at the RTL

The DUT is read from the bundle's own filelist, `<RTL_DIR>/rtl.vf`, and the RTL is used unmodified. `RTL_DIR` defaults to `../sample/rtl`. If the sample is unzipped elsewhere, pass the path to its `rtl/` folder:

```bash
bash scripts/regress.sh /path/to/multi-channel-dma-controller/rtl baseline
```

The testbench connects the bundle's `AXI4_if` (ADDR_W = 32, DATA_W = 32, ID_W = 4) and `APB_if` directly to the `dma` ports. The configuration verified is N_CH = 8 (the RTL default). `scripts/regress.sh` also builds an N_CH = 4 variant (`NCH_CONFIGS="4"`, tag `<TAG>_nch4`, `+define+DMA_N_CH=4`) and runs every directed test plus the random tests at the first seed on it; set `NCH_CONFIGS=""` to skip it or `NCH_CONFIGS="2 4 15"` for more. Per-test count floors scale by N_CH/8 in a variant build.

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]            # -> build/<TAG>/simv
bash scripts/run.sh    TEST [SEED] [TAG]          # one test; log in build/<TAG>/logs/TEST_sSEED.log
bash scripts/regress.sh [RTL_DIR] [TAG]           # directed tests (seed 1) + tests/random.list x SEEDS
SEEDS="2 3 4 5 6 7 8 9" bash scripts/regress.sh   # more seeds
bash scripts/mutate.sh                            # fault injection on copies of dut_bugs/fixed_rtl
bash scripts/run.sh dma_smoke_test 1 baseline +TRACE=200   # print AXI/interrupt pins for 200 cycles
```

A test **passes** only if the simulator exits 0, prints `TEST PASSED`, and logs no `%Error` (SVA failure).
UVM errors make the test print `TEST FAILED` and end in `$fatal`. `regress.sh` exits non-zero if any test fails.
Runs are reproducible: the same TEST + SEED + RTL gives the same log.

## Results (Verilator 5.049; GitHub Actions runs 48196140599 and 48178427210, same scripts as locally)

| RTL | Command | Result |
|---|---|---|
| Reference-fixed (`dut_bugs/fixed_rtl`) | `SEEDS="2 3" bash scripts/regress.sh dut_bugs/fixed_rtl fixed` | **67 / 67 pass** (run 48196140599): 22 tests; 38 runs built at N_CH = 8 and 29 at N_CH = 4 (`dma_dqfull_test` needs 8 channels and is skipped at N_CH = 4); directed tests once per build, seeded tests on several seeds (`results/evidence/regress_fixed.txt`) |
| Shipped (`../sample/rtl`) | `NCH_CONFIGS="" SEEDS=2 bash scripts/regress.sh ../sample/rtl baseline` | **0 / 30 pass** (run 48196140599): every run of all 22 tests fails (since v2 `dma_reg_test` also runs transfers for the sticky-status checks, and BUG-001 catches it; `results/evidence/regress_baseline.txt`) |
| Functional coverage, union of the N_CH = 8 fixed-RTL runs | `python3 scripts/fcov_union.py build/fixed build/fixed_n4` (`results/evidence/fcov_union.txt`) | **N_CH = 8: 682 / 682 goal bins (100 %)** over the 38 N_CH = 8 runs (run 48196140599), 60 illegal/ignore cells excluded with the reason in `cov/fcov_exclusions.txt`; bin-count check 11 points/crosses, 0 mismatches. The N_CH = 4 build is a parameter check (pass/fail above), not a closure target |

First failing check per directed test on the shipped RTL (seed 1):

| Test | First failure | Bug |
|---|---|---|
| `dma_reg_test`, `dma_smoke_test`, `dma_4k_test`, `dma_multi_test`, `dma_err_test`, `dma_sync_test`, `dma_irq_test`, `dma_reset_test`, `dma_glitch_test`, `dma_fifo_test`, `dma_random_test` | `CHK-AW-ADDR`: a write burst reuses the destination address while an earlier burst awaits B | BUG-001 |
| `dma_len_test` | `CHK-WR-RANGE`: a 1-byte transfer writes 4 bytes | BUG-004 |
| `dma_zero_test` | `CHK-IRQ`: a second completion (DONE) after the zero-length ERROR | BUG-003 |
| `dma_status_test` (TS-22) | `CHK-IRQ-LEVEL`: `dma_irq` low while IRQ_STATUS is pending under the mask; `CHK-ERRCODE`: ERR_CODE 0 after an error; `CHK-REG`: LATCHED 1 after a software start, LENGTH read-back clamped | BUG-010, BUG-011, BUG-012, BUG-013 |
| `dma_dqfull_test` (TS-20 rep 0) | `CHK-REG`: `read 114 = 00000001, expected 00000000` (software START reads as an external latch) | BUG-012 |
| `dma_reg_test` | `CHK-REG`: `read 004 = 00100000, expected ffffffff` | BUG-013 |

BUG-001 masks the other bugs in most tests. BUG-002 and BUG-005..BUG-013 are therefore also shown in isolation by the mutants that restore them on top of the fixed RTL:
- M02: `dma_glitch_test`, `A_W_HOLD`.
- M18: `dma_fifo_test`, first failure `A_BUF_NO_OVERFLOW` (the buffer is written past its depth); before that assertion existed the scoreboard caught it as `CHK-COMPLETE` (DONE with one word never written) and `CHK-COPY`.
- M24: BUG-006, read outstanding limit counted in beats (`CHK-OUTS`).
- M25: BUG-007, round-robin pointer advanced by one instead of past the winner (`A_ARB_RR_ORDER`, `dma_sync_test`). On the shipped RTL, `dma_sync_test` seed 1 also fails `A_ARB_RR_ORDER` directly (see the BUG-007 report).
- M26: BUG-008, CHANNEL_STATUS.BUSY cleared by the first completion while a re-triggered descriptor is still running (`CHK-REG`, `dma_busy_test`). On the shipped RTL `dma_busy_test` reports it directly: `read 010 = 00000002, expected 00000003`.
- M27: BUG-009, external start level-sensitive: an input held high relaunches the transfer after every completion (`CHK-AXI-UNEXPECTED`, `dma_sync_test` held-input phase; 489 unexpected AXI events on the shipped RTL).
- M28: BUG-010, `dma_irq` a one-cycle pulse instead of OR(IRQ_STATUS & MASK) (`CHK-IRQ-LEVEL`).
- M29: BUG-011, ERR_CODE cleared by a new start (`CHK-ERRCODE`).
- M30: BUG-012, SYNC_LATCH set by software starts (`CHK-REG`).
- M06: BUG-013, LENGTH_BYTES clamped when written (`CHK-REG`).

BUG-005 was first found by seeded random runs (`dma_random_test` seeds 3 and 5) on the RTL with BUG-001..004 fixed.

### Mutation testing (`bash scripts/mutate.sh`)

Each mutant is one edit applied to a copy of `dut_bugs/fixed_rtl`. "Killed" means at least one test failed. M01–M04, M06, M18 and M24–M30 restore one reported bug each (BUG-001..013).

| Mutant | Fault | Result | First failing test (check) |
|---|---|---|---|
| M01 | BUG-001 back: write address advances only on B | **killed** | dma_smoke_test ([CHK-AW-ADDR]) |
| M02 | BUG-002 back: asynchronous reset | **killed** | dma_glitch_test (A_W_HOLD) |
| M03 | BUG-003 back: zero-length descriptor also queued | **killed** | dma_zero_test ([CHK-IRQ]) |
| M04 | BUG-004 back: full strobes on the last partial word | **killed** | dma_len_test ([CHK-WR-RANGE]) |
| M05 | DONE/ERROR not cleared by a status read | **killed** | dma_len_test ([CHK-REG]) |
| M06 | BUG-013 back: LENGTH_BYTES clamped to 1 MiB when written (read-back differs from the written value) | **killed** | dma_reg_test ([CHK-REG]) |
| M07 | read bursts may cross 4 KB | **killed** | dma_len_test (A_AR_4KB) |
| M08 | WLAST one beat early | **killed** | dma_smoke_test (A_WLAST) |
| M09 | data bit corrupted in the FIFO path | **killed** | dma_smoke_test ([CHK-WDATA]) |
| M10 | ch_irq ignores IRQ_ENABLE | **killed** | dma_smoke_test ([CHK-IRQ]) |
| M11 | dma_irq ignores IRQ_ENABLE_MASK | **killed** | dma_smoke_test ([CHK-IRQ]) |
| M12 | ERR_CODE 0 after a read SLVERR | **killed** | dma_err_test ([CHK-ERRCODE]) |
| M13 | completion without waiting for outstanding B | **killed** | dma_smoke_test ([CHK-COMPLETE]) |
| M14 | external start ignores SYNC_ENABLE | **killed** | dma_sync_test ([CHK-AXI-UNEXPECTED]) |
| M15 | start accepted with ENABLE = 0 | **killed** | dma_sync_test ([CHK-REG]) |
| M16 | AXI ID not the channel index | **killed** | dma_smoke_test ([CHK-AXI-UNEXPECTED]) |
| M17 | read error responses ignored | **killed** | dma_err_test ([SEQ-ERR]) |
| M18 | BUG-005 back: FIFO write register not counted (overflow) | **killed** | dma_fifo_test (A_BUF_NO_OVERFLOW) |
| M19 | arbiter pointer never rotates (fixed priority) | **killed** | dma_arb_test (A_ARB_RR_ORDER) |
| M20 | CHANNEL_STATUS shows DONE together with ERROR on an error | **killed** | dma_err_test ([CHK-REG]) |
| M21 | start request while busy dropped | **killed** | dma_busy_test ([SEQ-TIMEOUT]) |
| M22 | ERR_CODE reset value not 0 | **killed** | dma_smoke_test ([CHK-ERRCODE]) |
| M23 | write error dropped while other write bursts are outstanding | **killed** | dma_errpos_test ([SEQ-ERR]) |
| M24 | BUG-006 back: read transactions limited by beats only | **killed** | dma_len_test (A_OUTS_RD) |
| M25 | BUG-007 back: arbiter pointer advances by one, not past the winner | **killed** | dma_sync_test (A_ARB_RR_ORDER) |
| M26 | BUG-008 back: BUSY cleared by the first completion while a re-triggered descriptor is still in flight | **killed** | dma_busy_test ([CHK-REG]) |
| M27 | BUG-009 back: external start is level-sensitive (a held input relaunches the transfer) | **killed** | dma_sync_test ([CHK-AXI-UNEXPECTED]) |
| M28 | BUG-010 back: dma_irq is a one-cycle pulse, not held from the sticky IRQ_STATUS | **killed** | dma_smoke_test ([CHK-IRQ-LEVEL]) |
| M29 | BUG-011 back: ERR_CODE cleared when a new start is accepted | **killed** | dma_err_test ([CHK-ERRCODE]) |
| M30 | BUG-012 back: SYNC_LATCH set by software starts too | **killed** | dma_busy_test ([CHK-REG]) |

**Score: 30 / 30 killed** (GitHub Actions run 48178427210, job `dma mutate`, one pass over all 30 mutants; `results/evidence/mutation.txt`). The thirteen bug-restore mutants (M01-M04, M06, M18, M24-M30) are each killed on their own, so every reported bug is shown to be caught in isolation.

## What is not verified locally / known limitations

- **Arbitration order** is checked inside the arbiter, not at the AXI port: `A_ARB_RR_ORDER` (bound into `dma_rr_arbiter`) predicts every accepted grant from the classic round-robin rule (AMB-10). From the pins alone the order is only partly observable, because a grant enters an 8-deep descriptor queue before any AXI traffic.
- **1 MiB transfers:** TS-14 `dma_max_test` (directed list) copies the full saturated 1 MiB and checks every byte (CHK-COPY) and the end of the written range (CHK-WR-RANGE). It runs on one seed per regression, because the copy is long; the seeded random tests use shorter descriptors.
- **Cross-bin exclusions:** Verilator 5.049 ignores explicit cross-bin selects (`binsof ... intersect`) with a COVERIGN warning and records those cells as ordinary bins, so its per-log `FCOV` percentages include cells marked `ignore_bins`/`illegal_bins`. `cov/fcov_exclusions.txt` mirrors each such declaration (one regular expression per line, naming the declaration and its reason), and `scripts/fcov_union.py` applies it when it merges the per-run coverage files into the bin-level union in `results/evidence/fcov_union.txt`. The script reports any pattern that matches no bin, so the list cannot drift from the model, and it reports any illegal cell a run hit. The coverage source itself is standard IEEE 1800.
- **X/Z checks:** Verilator is 2-state, so `A_KNOWN` cannot fire locally.
- **DATA_W = 64 (waiver W-01):** the verified configuration is the bundle's 32-bit data bus. The RTL hard-codes 4 bytes for the packet-mode length (`dma_channel.sv` `AXI_BYTES`, hypothesis H-05), and the MAS gives no 64-bit register or strobe layout, so a 64-bit build is not claimed (testplan W-01, query Q-01).
- **Negative tests:** TS-19 `dma_idfault_test` injects wrong RID/BID values on purpose. `run.sh` exempts exactly the expected number of the RTL's own `AXI RID/BID mismatch` messages (NEG-CHECK) and fails on any other `%Error` or on a count mismatch.
- **Throughput:** TS-14 measures about 88 % of one W beat per cycle on a full-rate slave, and CHK-THROUGHPUT enforces an 85 % floor. A strict one-beat-per-cycle reading of MAS §12.1 would make this a gap; it is recorded as hypothesis H-01, not as a bug.
- **UVM DPI:** compiled with `UVM_NO_DPI`. `tb_top` reads `+UVM_TESTNAME` itself.
- **Coverage percentages** in each log's `FCOV` lines are per run and include Verilator's unmarked cross cells; the closure number is the bin-level union in `results/evidence/fcov_union.txt`.
