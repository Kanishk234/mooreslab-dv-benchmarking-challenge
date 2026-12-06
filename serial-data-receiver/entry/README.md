# Serial Data Receiver (`serial_dp`): UVM verification entry

A self-checking SystemVerilog/UVM environment for the Moores Lab "serial-data-receiver" sample (MAS-SERIAL-RX-001).
It includes a cycle-accurate spec predictor with an exact-cycle scoreboard, black-box and bound white-box SVA, functional coverage, 9 tests, 2 confirmed RTL bugs, and a mutation-testing script that shows the checks catch faults.

Document map: `testplan.md` holds the requirement → test → check → coverage traceability and the spec ambiguities; `dut_bugs/` holds the bug reports.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`serial_dp_mas.pdf`); every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities (AMB-*), checks (CHK-*/A_*/WB_*), tests (TS-*), coverage (COV-*), traceability, failure-mode table |
| `tb/serial_if.sv` | Interface with driver/monitor clocking blocks (drive 1 ns after posedge, sample at `#1step`) |
| `tb/serial_items.sv` | Stimulus item (frame / idle / reset / raw line bits) and observation items |
| `tb/serial_agent.sv` | Driver, input-line monitor, output monitor, agent |
| `tb/serial_predictor.sv` | Reference model, written from the MAS only |
| `tb/serial_scoreboard.sv` | Exact-cycle compare: data / unexpected / missing / spacing / reset flush / drain / accounting / non-vacuous |
| `tb/serial_sva_pkg.sv` | SVA failure counter (feeds the UVM verdict) and per-cover hit counts |
| `tb/serial_env.sv`, `tb/serial_env_cfg.sv`, `tb/serial_pkg.sv`, `tb/tb_top.sv`, `tb/files.f` | Environment, config, package, top, filelist |
| `sva/serial_if_sva.sv` | Port-level assertions plus antecedent covers (instantiated in `tb_top`) |
| `sva/serial_dp_wb_sva.sv` | FSM/parity assertions plus covers, `bind serial_dp` |
| `cov/serial_coverage.sv` | Frame / reset / output covergroups |
| `cov/serial_fsm_cov.sv` | FSM state/transition covergroup, `bind serial_dp` |
| `tests/serial_seq_lib.sv`, `tests/serial_tests.sv` | Sequences and tests (TS-01..TS-09); `tests/x4state/serial_x4_tb.sv` + `scripts/run_x4.sh` (TS-10, 4-state on Icarus) |
| `tests/directed.list`, `tests/random.list` | Regression lists |
| `dut_bugs/BUG-00*.md` | Confirmed RTL bugs, each with spec reference, RTL location, reproduction, and expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL. It shows the environment passes on a spec-correct DUT and is the base for mutation testing. **Not** the shipped DUT. |
| `scripts/build.sh`, `run.sh`, `regress.sh`, `mutate.sh` | Build, single test, regression, mutation testing |

## Simulator and setup

- **Verilator 5.049** (oss-cad-suite build `v5.048-343`), `--binary --timing --assert --coverage-user`. UVM needs Verilator ≥ 5.036 or so.
- **UVM:** Accellera `uvm-core` 2020.3.1 (IEEE 1800.2-2020), compiled with `+define+UVM_NO_DPI`.
- **z3** on `PATH` for Verilator constrained randomization (oss-cad-suite ships it).
- **Icarus Verilog 12.0** (`iverilog -g2012`, 4-state) for TS-10 only (`scripts/run_x4.sh`).
- bash, sed, grep.

```bash
export PATH=$HOME/oss-cad-suite/bin:$PATH            # verilator + z3
export UVM_HOME=/path/to/uvm-core                     # git clone -b 2020.3.1 https://github.com/accellera-official/uvm-core
# (in the author's repo: source ../../common/setup_env.sh does both)
```

## Pointing the testbench at the RTL

The DUT is read from the bundle's own filelist, `<RTL_DIR>/rtl.vf`, and the RTL is used unmodified. White-box checks attach with `bind`.
`RTL_DIR` defaults to `../sample/rtl`. If you unzipped the sample somewhere else, pass the path to its `rtl/` folder:

```bash
bash scripts/regress.sh /path/to/serial-data-receiver/rtl baseline
```

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]            # -> build/<TAG>/simv   (~70 s, mostly UVM)
bash scripts/run.sh    TEST [SEED] [TAG]          # one test; log in build/<TAG>/logs/TEST_sSEED.log
bash scripts/regress.sh [RTL_DIR] [TAG]           # directed tests (seed 1) + random tests x SEEDS
SEEDS="1 2 3 4 5 6 7 8" bash scripts/regress.sh   # more seeds
bash scripts/run.sh serial_random_test 42 baseline +N_ITEMS=5000   # longer random run
bash scripts/mutate.sh                            # fault injection on a copy of fixed_rtl
bash scripts/run_x4.sh [RTL_DIR]                  # TS-10 4-state X/reset sign-off (Icarus Verilog 12)
bash scripts/run_x4.sh --negative                 # TS-10 negative control: mutant M9 must be caught
```

A test **passes** only if the simulator exits 0, prints `TEST PASSED`, and logs no `%Error` (SVA failure).
UVM errors make the test print `TEST FAILED` and end in `$fatal`. `regress.sh` exits non-zero if any test fails.
Runs are reproducible: the same TEST + SEED + RTL gives the same log (`+verilator+seed+SEED`).

## Results (local, Verilator 5.049)

`bash scripts/regress.sh <RTL_DIR> <TAG>` with the default `SEEDS="1 2 3 4 5"`: 7 directed tests plus 2 random tests × 5 seeds = 17 runs. A run passes only with rc 0, `TEST PASSED` and no `%Error`. `TEST PASSED` itself needs zero UVM errors, zero SVA failures (counted through `tb/serial_sva_pkg.sv`), the non-vacuity floor, no pending predictions, and every required cover of a directed test hit (CHK-COVER-REQ).

| DUT | Result | Notes |
|---|---|---|
| Shipped RTL (`sample/rtl`) | **0 / 17 pass** (expected) | Every test fails on BUG-001. First checks to fire: `WB_FRAME_TIMING`, then the port-level `A_VALID_FRAME_DONE` (`valid frame: expected done with 4b, got done=0 out_byte=a5`), `A_DONE_ONLY_VALID` and `A_DONE_START`, then `CHK-SB-MISSING`/`CHK-SB-UNEXPECTED`. TS-01 and TS-06 also show BUG-002 (`WB_STOP_BAD`). See `dut_bugs/`. |
| Reference-fixed RTL (`dut_bugs/fixed_rtl`) | **17 / 17 pass** | Zero UVM errors, zero SVA failures, every test above its floor (TS-02 256/256 bytes, TS-08 ≥ 20 per seed, TS-09 ≥ 500 per seed), all 27 SVA covers hit across the regression. |

Reproduce the shipped-RTL failure: `bash scripts/run.sh serial_smoke_test 1 baseline` after `bash scripts/build.sh ../sample/rtl baseline`.

### Functional coverage sample counts (fixed RTL, from the `FCOV <group> samples=<n>` lines)

| Run | cg_frame | cg_reset | cg_out | cg_fsm (clocks) |
|---|---|---|---|---|
| TS-01 smoke | 4 | 1 | 3 | 79 |
| TS-02 all_data | 256 | 1 | 256 | 3217 |
| TS-03 parity_err | 512 | 1 | 256 | 6690 |
| TS-04 stop_err | 87 | 1 | 43 | 1391 |
| TS-05 b2b | 64 | 1 | 64 | 722 |
| TS-06 err_recovery | 24 | 1 | 10 | 328 |
| TS-07 reset | 19 | 17 | 17 | 338 |
| TS-08 line_noise, seeds 1–5 | 396–476 | 1 | 107–139 | 5810–6647 |
| TS-09 random, seeds 1–5 | 1284–1313 | 113–141 | 859–892 | 23105–23863 |

No group is ever unsampled. The percentages printed next to each count are not used for closure locally, because Verilator counts excluded cross cells (see the limitations below).

### Checker efficacy (mutation testing)

`bash scripts/mutate.sh` injects one fault at a time into a copy of `dut_bugs/fixed_rtl` and runs 6 tests against it. A mutant is killed if any test fails. M10 and M11 restore one reported bug each (M10 starts from the shipped datapath with only the BUG-002 fix applied), so each bug is shown to be caught on its own.

| Mutant | Fault | Result | Tests that failed | First check to fire (failing tests) |
|---|---|---|---|---|
| M1 | parity sense inverted (even parity accepted) | **killed** | smoke parity_err stop_err err_recovery reset random | A_VALID_FRAME_DONE(4) A_DONE_ONLY_VALID(2) |
| M2 | MSB-first shift instead of LSB-first | **killed** | smoke parity_err stop_err err_recovery reset random | A_VALID_FRAME_DONE(6) |
| M3 | done not cleared while IDLE (multi-cycle done) | **killed** | smoke parity_err stop_err err_recovery reset random | A_DONE_ONLY_VALID(6) |
| M4 | stop bit ignored for done | **killed** | stop_err err_recovery reset random | A_DONE_STOP(4) |
| M5 | WAIT_STOP exits without waiting for a high line | **killed** | stop_err err_recovery reset random | WB_WAIT_HOLD(4) |
| M6 | reset does not return the FSM to IDLE | **killed** | reset random | WB_RST_IDLE(2) |
| M7 | 7 data bits instead of 8 (bit counter limit) | **killed** | smoke parity_err stop_err err_recovery reset random | WB_FRAME_TIMING(6) |
| M8 | parity bit not fed to the parity checker | **killed** | smoke parity_err stop_err err_recovery reset random | WB_PARITY_MODEL(6) |
| M9 | reset does not clear done | **killed** | reset random | A_RST_DONE(2) |
| M10 | BUG-001 back: first data bit dropped | **killed** | smoke parity_err stop_err err_recovery reset random | WB_FRAME_TIMING(6) |
| M11 | BUG-002 back: parity error returns to IDLE instead of WAIT_STOP | **killed** | smoke parity_err err_recovery random | WB_STOP_BAD(4) |

**Score: 11 / 11 killed.**

### Simulator notes found while building this entry
- Verilator 5.049 treats ranged and inline `dist` weights as plain `inside` (verified with a probe), so the random sequences pick scenario weights with `randcase` and pin them through inline constraints.
- Covergroups embedded in classes that reference class members are dropped by Verilator. The covergroups are therefore declared at package scope with `sample()` arguments, which is standard SV.

## What is not verified locally / known limitations

- **Cross-bin exclusions:** Verilator 5.049 ignores explicit cross-bin selects (`binsof ...`) with a COVERIGN warning. Its local cross percentages therefore count cells the model marks `ignore_bins`, and the cross-level `illegal_bins` (gap 0 after a stop-class error) cannot fire locally; the scoreboard and `A_DONE_ONLY_VALID` cover the same behavior. The coverage source is standard IEEE 1800 and is meant for any simulator.
- **X/Z checks (REQ-OUT-03):** Verilator is 2-state, so `A_KNOWN` cannot fire in the UVM regression. REQ-OUT-03 is closed by TS-10 (`bash scripts/run_x4.sh`) on Icarus Verilog 12 (4-state): fixed RTL passes, and the M9 negative control (`--negative`) is caught. Icarus has no UVM, so TS-10 is a directed bench that restates A_KNOWN/A_RST_DONE as immediate checks; running the full UVM suite with `+define+SER_LATE_RST` needs a commercial 4-state simulator.
- **CHK-SB-RESET:** the reset flush is defensive. The predictor never queues a prediction past a reset sample, so `flushed_by_reset` stays 0 on a spec-correct run; the CHK-SB-ACCOUNT balance check covers the bookkeeping.
- **`out_byte` outside `done`, and its reset value:** not specified by the MAS (AMB-05), so not checked.
- **UVM DPI:** compiled with `UVM_NO_DPI`. The UVM command-line processor and HDL backdoor are unused. `tb_top` reads `+UVM_TESTNAME` itself.
- **Coverage percentages** are printed for information only. The deliverable is the coverage model itself, not a reported number.
