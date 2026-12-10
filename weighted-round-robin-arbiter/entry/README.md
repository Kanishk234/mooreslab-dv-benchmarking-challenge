# Weighted Round-Robin Arbiter (`weighted_round_robin`): UVM verification entry

A self-checking SystemVerilog/UVM environment for the Moores Lab "weighted-round-robin-arbiter" sample (WRR-MAS-001 v1.2).
It contains:
- a cycle-accurate credit/pointer/priority predictor with a per-cycle grant scoreboard;
- fairness and starvation checkers that work from the pins only, independent of the predictor;
- port-level SVA (work conservation, per-requestor bounded liveness, X checks), plus white-box SVA bound to the debug-visible state the MAS names (§14.1): first-eligible selection, no grant-free cycle while eligible, a live synchronous-reset check;
- functional coverage in seven covergroups in `cov/` plus the white-box `wb_state_cg` bound into the DUT (eight in all), with bins derived from N/PRIORITY_W, plus transition, reset-glitch and temporal (hold, wait, refill-spacing) coverage;
- 10 tests, run in ten DUT configurations (N = 4, 8, 16, 32, 64 at PRIORITY_W = 4; PRIORITY_W = 2 and 5 at N = 8; N = 32 / PRIORITY_W = 2; and the CREDIT_W corners N = 8 / CREDIT_W = 5 and N = 64 / PRIORITY_W = 5 / CREDIT_W = 16);
- one confirmed RTL bug.

Document map: `testplan.md` holds the requirement → test → check → coverage traceability and the spec ambiguities. `dut_bugs/` holds the bug report and a reference-fixed RTL copy.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`weighted_round_robin_mas.pdf`); every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities, environment, checks (CHK-*/A_*/WB_*), tests (TS-*), traceability, coverage, failure-mode table |
| `tb/wrr_if.sv` | Pin interface, cycle counter, pin-level reset-glitch detector |
| `tb/wrr_items.sv` | Stimulus item (requests, ack mode, priority update, reset, reset glitch) and per-cycle observation |
| `tb/wrr_agent.sv` | Driver (with a reactive same-cycle ack responder), monitor, agent |
| `tb/wrr_predictor.sv` | Reference model, written from the MAS only |
| `tb/wrr_scoreboard.sv` | Per-cycle grant compare (CHK-GNT-W/ID), X check (CHK-GNT-X), pin-only fairness (CHK-FAIR), starvation against the derived bound (CHK-STARVE), worst-case wait (CHK-WORST-WAIT), non-vacuity floors |
| `tb/wrr_env.sv`, `wrr_env_cfg.sv`, `wrr_pkg.sv`, `tb_top.sv`, `files.f` | Environment, config, package (N, PRIORITY_W, CREDIT_W from `WRR_N` / `WRR_PRIORITY_W` / `WRR_CREDIT_W`; STARVE_BOUND), top, filelist |
| `sva/wrr_if_sva.sv` | Port assertions plus antecedent covers, `bind weighted_round_robin` (black-box, port names only) |
| `sva/wrr_wb_sva.sv` | Credit/pointer/priority bookkeeping assertions, `bind weighted_round_robin` |
| `cov/wrr_coverage.sv` | Cycle, grant, priority, reset, hold, wait and refill covergroups; one `FCOV` line per group |
| `cov/fcov_exclusions.txt` | Coverage-union exclusions (two lines, one per PRIORITY_W = 2 configuration: a parameter-dependent `ignore_bins` Verilator does not record), read by `scripts/fcov_union.py` |
| `tests/wrr_seq_lib.sv`, `tests/wrr_tests.sv` | Sequences and tests (TS-01..TS-09) |
| `tests/x4state/wrr_x4_tb.sv`, `scripts/run_x4.sh` | TS-10: 4-state X/reset sign-off on Icarus Verilog 14, with a negative control |
| `tb/wrr_sva_pkg.sv` | UVM-free SVA failure counter and per-cover hit counts (feeds the UVM verdict and the `SVA-COVER` lines) |
| `tests/directed.list`, `random.list` | Regression lists (every list runs at every N) |
| `dut_bugs/BUG-001_asynchronous_reset.md` | Confirmed RTL bug: spec reference, RTL location, reproduction, expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL (one line changed, marked `[FIX BUG-001]`). It shows the environment passes on a spec-correct DUT. **Not** the shipped DUT. |
| `scripts/build.sh`, `run.sh`, `regress.sh`, `mutate.sh` | Build, single test, regression, mutation testing on copies of `fixed_rtl` |
| `scripts/param_neg.sh` | TS-11: illegal parameter sets must be rejected by CHK-PARAM |
| `scripts/amb_switch.sh` | Spec-decision switches (testplan §1.5): each flipped switch must fail the fixed RTL on its documented checks only |
| `scripts/check_docs.sh` | Lint: every check / assertion / cover named in the documents exists in the source |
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

Icarus Verilog 14.0 (`iverilog -g2012`, 4-state) runs TS-10 only; it cannot compile UVM, so the UVM suite is Verilator-only locally. The source is standard IEEE 1800 and is meant for any UVM-capable simulator.

## Pointing the testbench at the RTL

The DUT is read from the bundle's own filelist, `<RTL_DIR>/rtl.vf`. `RTL_DIR` defaults to `../sample/rtl`. If the sample is unzipped elsewhere, pass the path to its `rtl/` folder:

```bash
bash scripts/regress.sh /path/to/weighted-round-robin-arbiter/rtl baseline
```

DUT configuration comes from `+define+WRR_N=<n>` / `+define+WRR_PRIORITY_W=<w>` through the `DEFINES` environment variable. The defaults are N=32, PRIORITY_W=4, CREDIT_W=8. `regress.sh` builds N = 32, 4, 8, 16 and 64 (`CONFIGS="32 4"` selects a subset), PRIORITY_W = 2 and 5 at N = 8 (`PW_CONFIGS`), and three CREDIT_W/PRIORITY_W corners through `+define+WRR_CREDIT_W` (`CW_CONFIGS="N:PW:CW ..."`, default `8:4:5 64:5:16 32:2:8`: the narrowest legal CREDIT_W for PRIORITY_W = 4, a wide counter at N = 64, and PRIORITY_W = 2 at a second N). Two AMB switches (`+define+WRR_AMB02_PTR_ADV_ON_REFILL=1`, `+define+WRR_UPT_REFILL_USES_NEW=0`) re-target the predictor, the white-box SVA and STARVE_BOUND at the other reading of AMB-02 / AMB-08 (testplan §1.1).

`wrr_corner_test` (TS-07) runs seven named scenarios in sequence and logs `CORNER-BEGIN <name>` before each one, so a failure is attributed to its scenario. `+CORNER=<name>` (idle_ack, single, wrap, all_req, long_idle, held, load_classes) runs one scenario for triage.

### Verilator NBA-delay workaround
The shipped RTL updates `credit_r[i]` with an intra-assignment-delayed non-blocking assignment (`<= #2`) inside a `for` loop.
Verilator 5.049 executes that construct incorrectly: only the last loop index is written. `scripts/verilator_nba_loop_repro.sv` shows this in 20 lines.
By default `build.sh` therefore compiles a **copy** of the RTL (`build/<TAG>/rtl_sim/`) with the `#2` removed. The delay is shorter than the clock period, so the logic under test is unchanged. WB_SYNC_RST samples state 1 ps after a mid-cycle `rst` change. Delayed NBAs from the previous edge land at +2 ns, while `rst` changes at +1, +4 and +6 ns, so the check holds with or without the workaround.
The source `RTL_DIR` is never modified. On a simulator without this issue, set `NBA_DELAY_WORKAROUND=0` to compile the RTL as shipped.

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]                 # -> build/<TAG>/simv
DEFINES="+define+WRR_N=4" bash scripts/build.sh ../sample/rtl n4
bash scripts/run.sh    TEST [SEED] [TAG] [+TRACE=n]    # one test; log in build/<TAG>/logs/TEST_sSEED.log
bash scripts/regress.sh [RTL_DIR] [TAG]                # N=32/4 x SEEDS, N=8/16/64 + PW=2/5@N8 seed 1, then TS-10
SEEDS="1 2 3 4 5 6" bash scripts/regress.sh            # more seeds
bash scripts/mutate.sh                                # fault injection on copies of dut_bugs/fixed_rtl
bash scripts/run_x4.sh [RTL_DIR]                      # TS-10 4-state X/reset sign-off (Icarus Verilog 14)
bash scripts/run_x4.sh --negative                     # TS-10 negative control: pointer reset removed, must fail
bash scripts/param_neg.sh                             # TS-11 illegal parameters rejected by CHK-PARAM
bash scripts/amb_switch.sh                            # AMB-02/08/09 switches are live (3 / 3 expected)
bash scripts/check_docs.sh                            # documents name only identifiers that exist
```

A test **passes** only if the simulator exits 0, prints `TEST PASSED`, and logs no `%Error` (SVA failure).
UVM errors make the test print `TEST FAILED` and end in `$fatal`. `regress.sh` exits non-zero if any test fails.
Runs are reproducible: the same TEST + SEED + RTL + configuration gives the same log. `+TRACE=n` prints the pins for the first n cycles.

## Results (local, Verilator 5.049)

`bash scripts/regress.sh <RTL_DIR> <TAG>` with the default `SEEDS="1 2 3"` runs ten configurations, then the non-UVM checks:
- N=32 (default) and N=4: 8 directed tests (seed 1), the four hybrid tests of `tests/hybrid.list` (randomised weights, loads and ack patterns) at seeds 2 and 3, and 2 random tests × 3 seeds;
- N=8, N=16, N=64, PRIORITY_W=2 and 5 at N=8, and the CREDIT_W corners (N=8 CW=5, N=64 PW=5 CW=16): 8 directed plus 2 random tests at seed 1 (10 runs each);
- TS-10 (4-state X/reset bench on Icarus) and its negative control, and TS-11 (illegal parameters rejected, `scripts/param_neg.sh`).

| DUT | Result | Notes |
|---|---|---|
| Reference-fixed RTL (`dut_bugs/fixed_rtl`) | **158 / 158 pass** (156 UVM runs over the ten configurations + TS-10 + TS-10 negative; local run on 2026-12-09); TS-11 runs as its own step (`scripts/param_neg.sh`): 4 / 4 illegal parameter sets rejected by CHK-PARAM (non-power-of-two N = 12, PRIORITY_W = 8 with CREDIT_W too narrow, ID_BITS = 4 at N = 8, PRIORITY_W = 1) | Zero UVM errors, zero SVA failures, every per-test required coverage event reached (CHK-COVER), every test above its non-vacuity floor. |
| Shipped RTL (`sample/rtl`), N=32 | **7 / 24 pass** (17 fail): 6 of 22 UVM runs (`wrr_saturate_test` and `wrr_backpressure_test`, seeds 1–3), plus the TS-10 negative control, which does not depend on the DUT under test | Every failure is BUG-001 (asynchronous reset). The first failing check in each UVM log is the live synchronous-reset rule `WB_SYNC_RST`, which fires whenever `rst` changes between clock edges. It is followed by `WB_PRIO_WRITE`, `WB_CREDIT_KEEP`, `WB_PTR_ADVANCE` and `[CHK-GNT-W]` as the cleared state diverges from the model. TS-10 (4-state bench) also fails on the shipped RTL. The passing UVM tests, `wrr_saturate_test` and `wrr_backpressure_test`, never toggle `rst` after the first reset. |

Functional coverage, bin-level union over every run of each fixed-RTL configuration (`results/evidence/fcov_union.txt`, local run on 2026-12-09): **100 % of the legal bins in all ten configurations** (N=32 394/394, N=4 254/254, N=8 274/274, N=16 314/314, N=64 554/554, N=8 PW=2 273/273, N=8 PW=5 274/274, N=8 CW=5 274/274, N=64 PW=5 CW=16 554/554, N=32 PW=2 CW=8 393/393). Illegal and ignore bins are not goals. The one parameter-dependent exclusion that Verilator does not write to the coverage file (`cp_prio_rel.low_mid` at PRIORITY_W = 2, mirroring `ignore_bins low_mid_pw2`; one line per PRIORITY_W = 2 configuration) is listed with its reason in `cov/fcov_exclusions.txt`.

The shipped RTL is run at the default configuration only. BUG-001 does not depend on N or PRIORITY_W, so the other configurations would show the same failures.

TS-09 (`wrr_worst_wait_test`) drives the worst-case construction and reaches the starvation bound (N−1)·CREDIT_MAX + 1 + (N−2) exactly in every configuration (scoreboard `max_wait` = bound; a wait one cycle longer fails CHK-STARVE):

| Config | N=4 | N=8 | N=16 | N=32 | N=64 | N=8, PW=2 | N=8, PW=5 |
|---|---|---|---|---|---|---|---|
| max_wait = bound (cycles) | 51 | 119 | 255 | 527 | 1071 | 35 | 231 |

How BUG-001 shows up in the logs:
- **Reset glitch strictly between edges (TS-06, TS-08b).** The shipped DUT clears its credits and pointer, so the next grant goes to the wrong requestor. Example: at cycle 1083 the DUT grants id 0 where the pointer predicts id 24. WB_PTR_ADVANCE and WB_CREDIT_KEEP also fail.
- **Synchronous reset asserted with requests present (TS-08).** The DUT shows the post-reset grant in the reset cycle itself. Example: `wrr_random_test` seed 1 at cycle 221 has rst=1, grants id 25, expected id 31.

Reproduce:
```bash
bash scripts/build.sh ../sample/rtl baseline && bash scripts/run.sh wrr_reset_test 1 baseline
```

### Checker efficacy (mutation testing, `bash scripts/mutate.sh`)

Each mutant is one edit to a copy of `dut_bugs/fixed_rtl`, built at N=32 and run against the 8 directed tests and `wrr_random_test` (seed 1). "Killed" means at least one test failed. The script also records, per mutant, whether a transaction-level check (a scoreboard `CHK-*` error or a coverage `illegal_bins` hit) fails without help from the white-box SVA, and prints a `SCOREBOARD-ONLY: k / n` line, so the black-box checkers are shown to stand on their own. M12 forces the RTL's `+bug` path on: a refill that coincides with a priority update reloads the old weight (the AMB-08 alternative reading). `MUTANTS="M03 M07" bash scripts/mutate.sh` runs a subset.

| Mutant | Fault | Result | First failing test (check) | Black-box errors in that test (scoreboard `CHK-*`, coverage `illegal_bins`) | Scoreboard alone, all 9 tests rerun with `+SB_ONLY` (tests failed by a `CHK-*` check: counts) |
|---|---|---|---|---|---|
| M01 | BUG-001 back: asynchronous reset | **killed** | wrr_smoke_test (WB_SYNC_RST) | none | 3 / 9: CHK-FAIR(5) CHK-GNT-W(311)  |
| M02 | grant ignores remaining credit | **killed** | wrr_smoke_test (WB_ELIGIBLE) | CHK-COVER(1) CHK-GNT-W(59) CHK-NONVACUOUS(1)  | 9 / 9: CHK-GNT-W(1262) CHK-NONVACUOUS(1)  |
| M03 | round-robin pointer stays on the winner | **killed** | wrr_smoke_test (WB_PTR_ADVANCE) | CHK-GNT-W(42)  | 9 / 9: CHK-GNT-W(5290) CHK-STARVE(1)  |
| M04 | replenished credit one short of weight + 1 | **killed** | wrr_smoke_test (WB_REFILL) | CHK-FAIR(15) CHK-GNT-W(40)  | 5 / 9: CHK-FAIR(228) CHK-GNT-W(267)  |
| M05 | credit not consumed by a grant | **killed** | wrr_smoke_test (WB_CREDIT_DEC) | CHK-COVER(1) CHK-GNT-W(59) CHK-NONVACUOUS(1)  | 9 / 9: CHK-GNT-W(4912) CHK-NONVACUOUS(1)  |
| M06 | state advances without ack (grant not held) | **killed** | wrr_smoke_test (WB_PTR_HOLD) | CHK-FAIR(1) CHK-GNT-W(62)  | 7 / 9: CHK-FAIR(64) CHK-GNT-W(2156)  |
| M07 | priority update ignored | **killed** | wrr_smoke_test (WB_PRIO_WRITE) | CHK-FAIR(61) CHK-GNT-W(58)  | 8 / 9: CHK-FAIR(10888) CHK-GNT-W(13526) CHK-WORST-WAIT(1)  |
| M08 | wrong credit value after reset | **killed** | wrr_smoke_test (WB_RST_VALUES) | CHK-GNT-W(15)  | 5 / 9: CHK-GNT-W(155)  |
| M09 | gnt_id does not match gnt_w | **killed** | wrr_smoke_test (WB_FIRST_ELIGIBLE) | illegal:cp_gnt_id_match.mismatch(1)  | 9 / 9: CHK-FAIR(214) CHK-GNT-ID(2778)  |
| M10 | search starts one past the pointer | **killed** | wrr_smoke_test (WB_PTR_REFILL) | CHK-GNT-W(39)  | 9 / 9: CHK-GNT-W(7328)  |
| M11 | scan misses the requestor just before the pointer (not work-conserving) | **killed** | wrr_smoke_test (WB_PTR_REFILL) | CHK-FAIR(9) CHK-GNT-W(62)  | 9 / 9: CHK-FAIR(520) CHK-GNT-W(15159) CHK-WORST-WAIT(1)  |
| M12 | refill ignores a same-cycle priority update (the RTL's +bug path forced on) | **killed** | wrr_smoke_test (WB_REFILL) | CHK-FAIR(1) CHK-GNT-W(29)  | 5 / 9: CHK-FAIR(38) CHK-GNT-W(7809)  |

**Score: 12 / 12 killed. Scoreboard alone: 12 / 12** (`SCOREBOARD-ALONE: 12 / 12` in `results/evidence/mutation.txt`, GitHub Actions run 48367565119; that run, like the shipped-RTL run in `results/evidence/regress_baseline.txt`, used the v7 sources before the two coverage-collection fixes in `sva/wrr_wb_sva.sv` (per-requestor sampling variables) and `wrr_backpressure_seq` (hold-length stimulus); neither fix removes or weakens a check). The last column reruns every killed mutant on all 9 tests with `+SB_ONLY`, which turns coverage sampling off: a white-box SVA failure does not stop a run, but an `illegal_bins` hit calls `$stop` in the same cycle, before the scoreboard has compared it, so without the switch a coverage stop could hide a scoreboard check (it did for M09, whose `CHK-GNT-ID` was preempted by `cp_gnt_id_match`). The test prints a `NOT A SIGN-OFF RUN` warning under `+SB_ONLY`, and `CHK-COVER` then fails, so it can never be used for sign-off. Every mutant fails at least one test on the scoreboard alone. M01 (BUG-001, asynchronous reset) is the weakest by construction: the smoke test only resets on a clock edge, where asynchronous and synchronous resets agree, so the white-box `WB_SYNC_RST` sees it first there, and the scoreboard alone still fails 3 of the 9 tests: `wrr_reset_test` (which moves `rst` between edges), `wrr_random_test` and `wrr_corner_test`. `wrr_random_glitch_test`, which is not in the 9-test mutation set, catches it the same way on the shipped RTL (table above). `SCOREBOARD-ONLY: 11 / 12` is the narrower first-killing-test measure (M01 again).

Run evidence: `results/evidence/` holds the per-run verdicts (fixed and shipped RTL), the first failing checks on the shipped RTL, SVA cover hits, FCOV lines, the mutation output and the TS-11 parameter negatives, all copied from the logs by `scripts/collect_evidence.sh`.

## What is not verified locally / known limitations

- **Cross pruning:** the model avoids `binsof` cross selects (Verilator 5.049 ignores them): pruned crosses are written as single coverpoints whose bins are only the legal cells (for example `cp_prio_rel`). An `ignore_bins` whose value is a parameter expression is also not written to the coverage file, so the union script applies the matching line of `cov/fcov_exclusions.txt` (one line per PRIORITY_W = 2 configuration).
- **X/Z checks:** Verilator is 2-state, so `A_KNOWN`, `A_KNOWN_IN`, `A_KNOWN_UPT`, CHK-RST-X and CHK-IN-X cannot fire in the UVM regression. TS-10 (`bash scripts/run_x4.sh`) runs the X/reset rules on Icarus Verilog 14 (4-state) as a directed bench, in three phases: X inputs into the first reset, X on `rst` mid-run, and X on `req`, `ack` and the priority-update payload out of reset (exactly 3 detections required). Fixed RTL passes and the negative control is caught. Icarus lacks `break` and whole-array assignment, so the script runs a temporary copy of the RTL with those two constructs rewritten (semantics-preserving; the source is untouched). Running the full UVM flow 4-state needs a commercial simulator.
- **Clocking blocks:** Verilator 5.049 builds a clocking block's sampling logic only when code inside the interface's own scope refers to it. Read only from a class in a package (the UVM monitor), `mon_cb` inputs come back as 0; a stand-alone reproduction is a 15-line interface plus a package class. `wrr_if` now contains that reference, the CHK-MON-CB check, which compares every `mon_cb` sample with the pins at the same edge and fails the run on any difference. The monitor samples through `mon_cb` (`#1step` inputs); `+define+WRR_MON_PINS` switches it back to direct pin reads at the edge, which give the same values under TIMING_OK and CHK-MON-RACE.
- **Configurations:** ten configurations are in the regression: every legal N (4, 8, 16, 32, 64) at PRIORITY_W = 4, PRIORITY_W = 2 and 5 at N = 8, PRIORITY_W = 2 at N = 32, and the CREDIT_W corners N = 8 / CW = 5 and N = 64 / PW = 5 / CW = 16 (`scripts/regress.sh`). Other PRIORITY_W/CREDIT_W pairs compile through the same defines; illegal pairs are rejected by CHK-PARAM (TS-11).
- **Coverage percentages** are printed for information only. The deliverable is the coverage model itself.
