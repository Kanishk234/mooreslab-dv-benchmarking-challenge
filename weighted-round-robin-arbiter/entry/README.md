# Weighted Round-Robin Arbiter (`weighted_round_robin`): UVM verification entry

A self-checking SystemVerilog/UVM environment for the Moores Lab "weighted-round-robin-arbiter" sample (WRR-MAS-001 v1.2).
It contains:
- a cycle-accurate credit/pointer/priority predictor with a per-cycle grant scoreboard;
- fairness and starvation checkers that work from the pins only, independent of the predictor;
- port-level SVA, plus white-box SVA bound to the debug-visible state the MAS names (§8.1);
- functional coverage and 9 tests, run in two DUT configurations (N=32 and N=4);
- one confirmed RTL bug.

Document map: `testplan.md` holds the requirement → test → check → coverage traceability and the spec ambiguities. `dut_bugs/` holds the bug report and a reference-fixed RTL copy.

## Contents

| Path | What it is |
|---|---|
| `testplan.md` | Requirements (REQ-*), ambiguities, environment, checks (CHK-*/A_*/WB_*), tests (TS-*), traceability, coverage, failure-mode table |
| `tb/wrr_if.sv` | Pin interface plus cycle counter |
| `tb/wrr_items.sv` | Stimulus item (requests, ack mode, priority update, reset, reset glitch) and per-cycle observation |
| `tb/wrr_agent.sv` | Driver (with a reactive same-cycle ack responder), monitor, agent |
| `tb/wrr_predictor.sv` | Reference model, written from the MAS only |
| `tb/wrr_scoreboard.sv` | Per-cycle grant compare (CHK-GNT-W/ID), pin-only fairness (CHK-FAIR) and starvation (CHK-STARVE), non-vacuity floors |
| `tb/wrr_env.sv`, `wrr_env_cfg.sv`, `wrr_pkg.sv`, `tb_top.sv`, `files.f` | Environment, config, package (N and PRIORITY_W from `WRR_N` / `WRR_PRIORITY_W` defines), top, filelist |
| `sva/wrr_if_sva.sv` | Port assertions plus antecedent covers (instantiated in `tb_top`) |
| `sva/wrr_wb_sva.sv` | Credit/pointer/priority bookkeeping assertions, `bind weighted_round_robin` |
| `cov/wrr_coverage.sv` | Cycle / grant / priority-update covergroups |
| `tests/wrr_seq_lib.sv`, `tests/wrr_tests.sv` | Sequences and tests (TS-01..TS-08b) |
| `tests/directed.list`, `random.list`, `n4.list` | Regression lists |
| `dut_bugs/BUG-001_asynchronous_reset.md` | Confirmed RTL bug: spec reference, RTL location, reproduction, expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL (one line changed, marked `[FIX BUG-001]`). It shows the environment passes on a spec-correct DUT. **Not** the shipped DUT. |
| `scripts/build.sh`, `run.sh`, `regress.sh`, `mutate.sh` | Build, single test, regression, mutation testing on copies of `fixed_rtl` |
| `scripts/verilator_nba_loop_repro.sv` | Minimal reproduction of the simulator issue described below |

## Simulator and setup

- **Verilator 5.049** (oss-cad-suite), `--binary --timing --assert --coverage-user`. UVM needs Verilator ≥ 5.036.
- **UVM:** Accellera `uvm-core` 2020.3.1 (IEEE 1800.2-2020), compiled with `+define+UVM_NO_DPI`.
- **z3** on `PATH` for Verilator constrained randomization (oss-cad-suite ships it).
- bash, sed, grep, diff.

```bash
export PATH=$HOME/oss-cad-suite/bin:$PATH            # verilator + z3
export UVM_HOME=/path/to/uvm-core                     # git clone -b 2020.3.1 https://github.com/accellera-official/uvm-core
```

Icarus Verilog cannot compile UVM, so this entry is Verilator-only locally. The source is standard IEEE 1800 and is meant for any UVM-capable simulator.

## Pointing the testbench at the RTL

The DUT is read from the bundle's own filelist, `<RTL_DIR>/rtl.vf`. `RTL_DIR` defaults to `../sample/rtl`. If the sample is unzipped elsewhere, pass the path to its `rtl/` folder:

```bash
bash scripts/regress.sh /path/to/weighted-round-robin-arbiter/rtl baseline
```

DUT configuration comes from `+define+WRR_N=<n>` / `+define+WRR_PRIORITY_W=<w>` through the `DEFINES` environment variable. The defaults are N=32, PRIORITY_W=4. `regress.sh` builds both N=32 and N=4.

### Verilator NBA-delay workaround
The shipped RTL updates `credit_r[i]` with an intra-assignment-delayed non-blocking assignment (`<= #2`) inside a `for` loop.
Verilator 5.049 executes that construct incorrectly: only the last loop index is written. `scripts/verilator_nba_loop_repro.sv` shows this in 20 lines.
By default `build.sh` therefore compiles a **copy** of the RTL (`build/<TAG>/rtl_sim/`) with the `#2` removed. The delay is shorter than the clock period and nothing samples state between edges, so the logic under test is unchanged.
The source `RTL_DIR` is never modified. On a simulator without this issue, set `NBA_DELAY_WORKAROUND=0` to compile the RTL as shipped.

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]                 # -> build/<TAG>/simv
DEFINES="+define+WRR_N=4" bash scripts/build.sh ../sample/rtl n4
bash scripts/run.sh    TEST [SEED] [TAG] [+TRACE=n]    # one test; log in build/<TAG>/logs/TEST_sSEED.log
bash scripts/regress.sh [RTL_DIR] [TAG]                # N=32 directed + random x SEEDS, then the N=4 list
SEEDS="1 2 3 4 5 6" bash scripts/regress.sh            # more seeds
bash scripts/mutate.sh                                # fault injection on copies of dut_bugs/fixed_rtl
```

A test **passes** only if the simulator exits 0, prints `TEST PASSED`, and logs no `%Error` (SVA failure).
UVM errors make the test print `TEST FAILED` and end in `$fatal`. `regress.sh` exits non-zero if any test fails.
Runs are reproducible: the same TEST + SEED + RTL + configuration gives the same log. `+TRACE=n` prints the pins for the first n cycles.

## Results (local, Verilator 5.049)

`bash scripts/regress.sh <RTL_DIR> <TAG>` with the default `SEEDS="1 2 3"` gives 25 runs:
- N=32: 7 directed tests, plus 2 random tests × 3 seeds;
- N=4: 4 tests × 3 seeds.

| DUT | Result | Notes |
|---|---|---|
| Shipped RTL (`sample/rtl`) | **15 / 25 pass** | All 10 failures are BUG-001 (asynchronous reset): `wrr_reset_test` (221 SVA failures plus CHK-GNT-W), `wrr_random_glitch_test` ×3 (343–615 SVA failures), and `wrr_random_test` ×3 at both N=32 and N=4 (CHK-GNT-W in reset cycles). The tests without resets in the middle of a run (smoke, weight sweep, saturate, backpressure, priority update, corner) pass on the shipped RTL. |
| Reference-fixed RTL (`dut_bugs/fixed_rtl`) | **25 / 25 pass** | Zero UVM errors, zero SVA failures, every test above its non-vacuity floor. |

How BUG-001 shows up in the logs:
- **Reset glitch strictly between edges (TS-06, TS-08b).** The shipped DUT clears its credits and pointer, so the next grant goes to the wrong requestor. Example: at cycle 1083 the DUT grants id 0 where the pointer predicts id 24. WB_PTR_ADVANCE and WB_CREDIT_KEEP also fail.
- **Synchronous reset asserted with requests present (TS-08).** The DUT shows the post-reset grant in the reset cycle itself. Example: `wrr_random_test` seed 1 at cycle 221 has rst=1, grants id 25, expected id 31.

Reproduce:
```bash
bash scripts/build.sh ../sample/rtl baseline && bash scripts/run.sh wrr_reset_test 1 baseline
```

### Checker efficacy (mutation testing, `bash scripts/mutate.sh`)

Each mutant is one edit to a copy of `dut_bugs/fixed_rtl`, built at N=32 and run against the 7 directed tests and `wrr_random_test` (seed 1). "Killed" means at least one test failed. `MUTANTS="M03 M07" bash scripts/mutate.sh` runs a subset.

| Mutant | Fault | Result | First failing test (check) |
|---|---|---|---|
| M01 | BUG-001 back: asynchronous reset | **killed** | wrr_reset_test ([CHK-GNT-W]) |
| M02 | grant ignores remaining credit | **killed** | wrr_smoke_test ([CHK-GNT-W]) |
| M03 | round-robin pointer stays on the winner | **killed** | wrr_smoke_test ([CHK-GNT-W]) |
| M04 | replenished credit one short of weight + 1 | **killed** | wrr_smoke_test (WB_REFILL) |
| M05 | credit not consumed by a grant | **killed** | wrr_smoke_test (WB_CREDIT_DEC) |
| M06 | state advances without ack (grant not held) | **killed** | wrr_smoke_test ([CHK-GNT-W]) |
| M07 | priority update ignored | **killed** | wrr_smoke_test (WB_PRIO_WRITE) |
| M08 | wrong credit value after reset | **killed** | wrr_smoke_test (WB_RST_VALUES) |
| M09 | gnt_id does not match gnt_w | **killed** | wrr_smoke_test ([CHK-GNT-ID]) |
| M10 | search starts one past the pointer | **killed** | wrr_smoke_test (WB_PTR_HOLD) |

**Score: 10 / 10 killed**, including M01 (BUG-001 restored).

## What is not verified locally / known limitations

- **Cross-bin exclusions:** Verilator 5.049 ignores `binsof ... intersect` cross selects (COVERIGN), so local cross percentages include excluded bins. The coverage source is standard IEEE 1800.
- **X/Z checks:** Verilator is 2-state, so `A_KNOWN` cannot fire locally.
- **Clocking blocks:** with this Verilator version, clocking-block inputs of a parameterized virtual interface read as 0. The monitor therefore samples pins directly at the rising edge, which gives the same pre-edge values.
- **Configurations:** N=32 and N=4 with PRIORITY_W=4 are run. Other legal N (8, 16, 64) and PRIORITY_W values compile through the same defines but are not in the regression.
- **Coverage percentages** are printed for information only. The deliverable is the coverage model itself.
