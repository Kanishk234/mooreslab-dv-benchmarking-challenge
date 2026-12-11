# Weighted Round-Robin Arbiter (`weighted_round_robin`): UVM verification entry

**Feature model:** `feature_model/feature_model.json` (machine-readable features → requirements → tests, checks, coverage) and `feature_model/feature_model.md` (the same model as tables), generated from `testplan.md`.

A self-checking SystemVerilog/UVM environment for the Moores Lab "weighted-round-robin-arbiter" sample (WRR-MAS-001 v1.2).
It contains:
- a cycle-accurate credit/pointer/priority predictor with a per-cycle grant scoreboard;
- fairness and starvation checkers that work from the pins only, independent of the predictor;
- port-level SVA (work conservation, per-requestor bounded liveness, X checks), plus white-box SVA bound to the debug-visible state the MAS names (§14.1): first-eligible selection, no grant-free cycle while eligible, a live synchronous-reset check;
- functional coverage in nine covergroups: seven class-based groups in `cov/wrr_coverage.sv` (observed pins binned in the predictor's per-cycle model state, so the update rules are written once) and two white-box groups, `cg_wb_state` and `cg_wb_req`, in `cov/wrr_wb_cov.sv`, bound into the DUT. Bins derive from N/PRIORITY_W, and the model includes transition, reset-glitch and temporal (hold, wait, refill-spacing) coverage. Every illegal credit change (white-box `cp_credit_step`) and impossible granted-credit state is an illegal bin;
- 10 tests, run in twelve DUT configurations (N = 4, 8, 16, 32, 64 at PRIORITY_W = 4; PRIORITY_W = 1, 2, 3 and 5 at N = 8; N = 32 / PRIORITY_W = 2; and the CREDIT_W corners N = 8 / CREDIT_W = 5 and N = 64 / PRIORITY_W = 5 / CREDIT_W = 16);
- one confirmed RTL bug.

Document map: `testplan.md` holds the requirement → test → check → coverage traceability and the spec ambiguities. `dut_bugs/` holds the bug report and a reference-fixed RTL copy.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`weighted_round_robin_mas.pdf`); every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities, environment, checks (CHK-*/A_*/WB_*), tests (TS-*), traceability, coverage, failure-mode table |
| `tb/wrr_if.sv` | Pin interface, cycle counter, pin-level reset-glitch detector |
| `tb/wrr_items.sv` | Stimulus item (requests, ack mode, priority update, reset, reset glitch) and per-cycle observation |
| `tb/wrr_agent.sv` | Requestor driver (`req`, priority sideband, reset; idle-cycle ack policy `+IDLE_ACK=none\|if_gnt\|random`, default none), ack responder `wrr_ack_responder` (the grant consumer, same-cycle ack at `+ACK_DLY_NS`, default 4 ns; buildable in a passive agent with `has_ack_responder`), monitor, agent |
| `tb/wrr_predictor.sv` | Reference model, written from the MAS only |
| `tb/wrr_scoreboard.sv` | Per-cycle grant compare (CHK-GNT-W/ID), X check (CHK-GNT-X), pin-only fairness (CHK-FAIR), starvation against the derived bound (CHK-STARVE), worst-case wait (CHK-WORST-WAIT), non-vacuity floors |
| `tb/wrr_env.sv`, `wrr_env_cfg.sv`, `wrr_pkg.sv`, `tb_top.sv`, `files.f` | Environment, config, package (N, PRIORITY_W, CREDIT_W from `WRR_N` / `WRR_PRIORITY_W` / `WRR_CREDIT_W`; STARVE_BOUND), top, filelist |
| `sva/wrr_if_sva.sv` | Port assertions plus antecedent covers, `bind weighted_round_robin` (black-box, port names only) |
| `sva/wrr_wb_sva.sv` | Credit/pointer/priority bookkeeping assertions and their antecedent covers, `bind weighted_round_robin` (no covergroups) |
| `cov/wrr_coverage.sv` | Cycle, grant, priority, reset, hold, wait and refill covergroups; one `FCOV` line per group |
| `cov/wrr_wb_cov.sv` | White-box covergroups `cg_wb_state` (pointer, wrap-neighbour credits, pointer transitions) and `cg_wb_req` (every requestor's credit level, weight class, legal/illegal credit transitions and transition × weight), `bind weighted_round_robin`; one `FCOV-WB` line per group |
| `cov/fcov_exclusions.txt` | Coverage-union exclusions (two lines, one per PRIORITY_W = 2 configuration: a parameter-dependent `ignore_bins` Verilator does not record), read by `scripts/fcov_union.py` |
| `tests/wrr_seq_lib.sv`, `tests/wrr_tests.sv` | Sequences and tests (TS-01..TS-09) |
| `tests/x4state/wrr_x4_tb.sv`, `scripts/run_x4.sh` | TS-10: 4-state X/reset sign-off on Icarus Verilog 14, with a negative control |
| `tb/wrr_sva_pkg.sv` | UVM-free SVA failure counter and per-cover hit counts (feeds the UVM verdict and the `SVA-COVER` lines) |
| `tests/directed.list`, `random.list` | Regression lists (every list runs at every N) |
| `dut_bugs/BUG-001_asynchronous_reset.md` | Confirmed RTL bug: spec reference, RTL location, reproduction, expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL (one line changed, marked `[FIX BUG-001]`). It shows the environment passes on a spec-correct DUT. **Not** the shipped DUT. |
| `scripts/gen_feature_model.py`, **`feature_model/feature_model.json`** (+ **`feature_model/feature_model.md`**; byte-identical mirror in `reports/extract-verification-features-report/moore-report.json` / `.md`) | Machine-readable feature model generated from the testplan: features (requirement families) -> requirements -> tests, checks and coverage; the Markdown twin shows the same model as tables. `scripts/check_docs.sh` fails if it is out of date |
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

`wrr_corner_test` (TS-07) runs seven named scenarios in sequence and logs `CORNER-BEGIN <name>` before each one, so a failure is attributed to its scenario. `+CORNER=<name>` (idle_ack, single, wrap, all_req, long_idle, held, load_classes) runs one scenario for triage. `wrr_worst_wait_test` (TS-09) does the same with `SCENARIO-BEGIN <a..d> (TS-09<a..d>)` markers and `+WORST=<a..d>`: a (victim 0), b (victim 0 with stalls), c (victim N−2), d (waits short of the bound). A selected sub-scenario scopes its grant floor, wait target and required coverage events to itself.

### Verilator NBA-delay workaround
The shipped RTL updates `credit_r[i]` with an intra-assignment-delayed non-blocking assignment (`<= #2`) inside a `for` loop.
Verilator 5.049 executes that construct incorrectly: only the last loop index is written. `scripts/verilator_nba_loop_repro.sv` shows this in 20 lines.
By default `build.sh` therefore compiles a **copy** of the RTL (`build/<TAG>/rtl_sim/`) with the `#2` removed. The delay is shorter than the clock period, so the logic under test is unchanged. WB_SYNC_RST samples state 1 ps after a mid-cycle `rst` change. Delayed NBAs from the previous edge land at +2 ns, while `rst` changes at +1, +4 and +6 ns, so the check holds with or without the workaround. The rule is also proven without any sampling window: `scripts/formal.sh` runs SymbiYosys on `formal/` (WB_SYNC_RST_F, k-induction at N = 4) and passes on the fixed RTL, while the shipped RTL gives a BUG-001 counterexample. It needs the oss-cad-suite `sby`, `yosys` with the `slang` plugin and `bitwuzla`.
The source `RTL_DIR` is never modified. On a simulator without this issue, set `NBA_DELAY_WORKAROUND=0` to compile the RTL as shipped.

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]                 # -> build/<TAG>/simv
DEFINES="+define+WRR_N=4" bash scripts/build.sh ../sample/rtl n4
bash scripts/run.sh    TEST [SEED] [TAG] [+TRACE=n]    # one test; log in build/<TAG>/logs/TEST_sSEED.log
RUN_NAME=wrr_smoke_test_D bash scripts/run.sh wrr_smoke_test 1 fixed +SCENARIO=D   # one sub-scenario alone (own floors/events)
bash scripts/run.sh wrr_corner_test 1 fixed +CORNER=wrap                          # one TS-07 corner alone
RUN_NAME=wrr_worst_wait_test_c bash scripts/run.sh wrr_worst_wait_test 1 fixed +WORST=c   # one TS-09 sub-scenario alone
bash scripts/formal.sh && bash scripts/formal.sh ../sample/rtl shipped              # WB_SYNC_RST_F proof (SymbiYosys)
bash scripts/regress.sh [RTL_DIR] [TAG]                # twelve configs: directed + random x SEEDS (hybrid x SEEDS and 16 sub-scenario runs at N=32/4), then TS-10, TS-11, AMB-SWITCH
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

## Results (Verilator 5.049, GitHub Actions run 48737767352)

The numbers below are from `.github/workflows/regress.yml` at the repository root (same toolchain as a local run: oss-cad-suite 2026-06-29, uvm-core 2020.3.1). The fixed-RTL regression is the same `scripts/regress.sh`, split into 7 parallel jobs by configuration group (`CONFIGS=32` with TS-10 and AMB-SWITCH; `CONFIGS=4`, `8`, `16`, `64`; `PW_CONFIGS="1 2 3 5"`; the three `CW_CONFIGS`), and TS-11, the shipped-RTL run, formal and mutation each run as their own job; a final job merges the outputs and runs `scripts/collect_evidence.sh`. Run locally, `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` does the same work in one process.

`bash scripts/regress.sh <RTL_DIR> <TAG>` with the default `SEEDS="1 2 3"` runs twelve configurations, then the non-UVM checks:
- N=32 (default) and N=4: 8 directed tests (seed 1), the four hybrid tests of `tests/hybrid.list` (randomised weights, loads and ack patterns) at seeds 2 and 3, and 2 random tests × 3 seeds;
- N=8, N=16, N=64, PRIORITY_W=1, 2, 3 and 5 at N=8, N=32 PW=2 (CW=8), and the CREDIT_W corners (N=8 CW=5, N=64 PW=5 CW=16): ten configurations, each with 8 directed tests (seed 1) plus 2 random tests × 3 seeds (14 runs each);
- TS-10 (4-state X/reset bench on Icarus, at N = 4, 8 and 32) and its negative control, TS-11 (illegal parameters rejected, `scripts/param_neg.sh`), and AMB-SWITCH (`scripts/amb_switch.sh`: each executable spec-decision switch must fail the RTL only on its documented checks; run on both RTLs, so the shipped RTL is reported under both readings, `results/evidence/amb_switch.txt`).

| DUT | Result | Notes |
|---|---|---|
| Reference-fixed RTL (`dut_bugs/fixed_rtl`) | **219 / 219 pass** (216 UVM runs over the twelve configurations: 2 × 38 at N=32 and N=4, including the 16 single-scenario runs each, and 10 × 14 elsewhere; + TS-10 + TS-10 negative + the AMB-SWITCH run; `REGRESSION [fixed] merged from 7 CI shards ... 219 passed, 0 failed`, GitHub Actions run 48737767352 on 2026-12-11, one job per configuration group, the per-shard `REGRESSION` lines are kept above the merged one in `results/evidence/regress_fixed.txt`; in this run they still carry the old fixed suffix `+TS-10(+neg) +TS-11 +AMB-SWITCH`, although only the N=32 shard ran TS-10 and AMB-SWITCH and TS-11 ran in its own job; `regress.sh` now prints only the checks that ran). TS-11 (`scripts/param_neg.sh`, its own CI job): 4 / 4 illegal or unsupported parameter sets rejected by CHK-PARAM (non-power-of-two N = 12, PRIORITY_W = 8 with CREDIT_W too narrow, ID_BITS = 4 at N = 8, N = 128; `results/evidence/param_neg.txt`) | Zero UVM errors, zero SVA failures, every per-test required coverage event reached (CHK-COVER), every test above its non-vacuity floor. |
| Shipped RTL (`sample/rtl`), N=32 | **22 / 41 pass** (19 fail; `REGRESSION [baseline] ... 22 passed, 19 failed`, GitHub Actions run 48737767352 on 2026-12-11): 20 of 38 UVM runs pass (`wrr_saturate_test` and `wrr_backpressure_test` at seeds 1–3, the five TS-01 scenarios A–E run alone, six of the seven TS-07 corners run alone and TS-09 worst-wait scenarios a–c run alone), plus the TS-10 negative control and the AMB-SWITCH run, which do not depend on the DUT under test | Every failure is BUG-001 (asynchronous reset): the first failing check in each of the 18 failing UVM logs is the live synchronous-reset rule `WB_SYNC_RST`, which fires whenever `rst` changes between clock edges, followed by `WB_PRIO_WRITE`, `WB_CREDIT_KEEP`, `WB_PTR_ADVANCE` and `[CHK-GNT-W]` as the cleared state diverges from the model. TS-10 (4-state bench) also fails on the shipped RTL. The passing runs never toggle `rst` after the first reset: the full `wrr_smoke_test` and `wrr_corner_test` fail because they reset between their scenarios, while the single-scenario runs (one scenario, one reset) pass; the `load_classes` corner resets inside the scenario and fails. |

Functional coverage, bin-level union over every run of each fixed-RTL configuration (`results/evidence/fcov_union.txt`, GitHub Actions run 48737767352 on 2026-12-11): **100 % of the legal bins in all twelve configurations** (N=32 556/556, N=4 332/332, N=8 364/364, N=16 428/428, N=64 812/812, N=8 PW=1 285/285, N=8 PW=2 327/327, N=8 PW=3 340/340, N=8 PW=5 412/412, N=8 PW=4 CW=5 364/364, N=64 PW=5 CW=16 860/860, N=32 PW=2 CW=8 519/519). Illegal and ignore bins are not goals. The parameter-dependent exclusions that Verilator does not write to the coverage file are listed one line each, with the reason, in `cov/fcov_exclusions.txt`: `cp_prio_rel.low_mid` at PRIORITY_W = 2 (mirroring `ignore_bins low_mid_pw2`), and at PRIORITY_W = 1 the bins of weight classes and credit levels that cannot exist when the only weights are 0 and 1.

The shipped RTL is run at the default configuration only. BUG-001 does not depend on N or PRIORITY_W, so the other configurations would show the same failures.

TS-09 (`wrr_worst_wait_test`) drives the worst-case construction and reaches the starvation bound (N−1)·CREDIT_MAX + 1 + (N−2) exactly in every configuration (scoreboard `max_wait` = bound; a wait one cycle longer fails CHK-STARVE):

| Config | N=4 | N=8 | N=16 | N=32 | N=64 | N=8, PW=2 | N=8, PW=5 | N=32, PW=2 | N=8, CW=5 | N=64, PW=5, CW=16 |
|---|---|---|---|---|---|---|---|---|---|---|
| max_wait = bound (cycles) | 51 | 119 | 255 | 527 | 1071 | 35 | 231 | 155 | 119 | 2079 |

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
| M02 | grant ignores remaining credit | **killed** | wrr_smoke_test (WB_ELIGIBLE) | illegal:cp_credit.zero(1)  | 9 / 9: CHK-GNT-W(1262) CHK-NONVACUOUS(1)  |
| M03 | round-robin pointer stays on the winner | **killed** | wrr_smoke_test (WB_PTR_ADVANCE) | CHK-GNT-W(42)  | 9 / 9: CHK-GNT-W(5896) CHK-STARVE(1)  |
| M04 | replenished credit one short of weight + 1 | **killed** | wrr_smoke_test (WB_REFILL) | illegal:cp_credit_step.bad_change(1)  | 5 / 9: CHK-FAIR(228) CHK-GNT-W(267)  |
| M05 | credit not consumed by a grant | **killed** | wrr_smoke_test (WB_CREDIT_DEC) | illegal:cp_credit_step.bad_change(1)  | 9 / 9: CHK-GNT-W(5468) CHK-NONVACUOUS(2)  |
| M06 | state advances without ack (grant not held) | **killed** | wrr_smoke_test (A_WORK_CONSERVE) | illegal:cp_credit_step.bad_change(1)  | 7 / 9: CHK-FAIR(64) CHK-GNT-W(2156)  |
| M07 | priority update ignored | **killed** | wrr_smoke_test (WB_PRIO_WRITE) | CHK-FAIR(61) CHK-GNT-W(58)  | 8 / 9: CHK-FAIR(11249) CHK-GNT-W(14657) CHK-WORST-WAIT(1)  |
| M08 | wrong credit value after reset | **killed** | wrr_smoke_test (WB_RST_VALUES) | illegal:cp_credit.zero(1)  | 5 / 9: CHK-GNT-W(155)  |
| M09 | gnt_id does not match gnt_w | **killed** | wrr_smoke_test (A_GNT_ID) | illegal:cp_gnt_id_match.mismatch(1)  | 9 / 9: CHK-FAIR(216) CHK-GNT-ID(2780)  |
| M10 | search starts one past the pointer | **killed** | wrr_smoke_test (WB_PTR_REFILL) | CHK-GNT-W(39)  | 9 / 9: CHK-GNT-W(7906)  |
| M11 | scan misses the requestor just before the pointer (not work-conserving) | **killed** | wrr_smoke_test (WB_PTR_REFILL) | CHK-FAIR(9) CHK-GNT-W(62)  | 9 / 9: CHK-FAIR(520) CHK-GNT-W(16187) CHK-WORST-WAIT(1)  |
| M12 | refill ignores a same-cycle priority update (the RTL's +bug path forced on) | **killed** | wrr_smoke_test (WB_REFILL) | illegal:cp_credit_step.bad_change(1)  | 5 / 9: CHK-FAIR(38) CHK-GNT-W(7809)  |

**Score: 12 / 12 killed. Scoreboard alone: 12 / 12** (`MUTATION SCORE: 12 / 12 killed` and `SCOREBOARD-ALONE: 12 / 12` in `results/evidence/mutation.txt`, GitHub Actions run 48737767352 on 2026-12-11, all 12 mutants in one pass of `scripts/mutate.sh`). In 11 of 12 killing tests a black-box check also fired; M01 (asynchronous reset) is the exception there, and its `+SB_ONLY` rerun still fails 3 of 9 tests on the scoreboard alone. The mutation runs use the 9 tests in `mutate.sh` (`TESTS`); `wrr_random_glitch_test` (TS-08b, the TS-08 mix plus reset glitches) is not in the list: every mutant is already killed by `wrr_smoke_test`, and TS-08b adds reset-glitch stimulus, not new output checks. The last column reruns every killed mutant on all 9 tests with `+SB_ONLY`, which turns coverage sampling off: a white-box SVA failure does not stop a run, but an `illegal_bins` hit calls `$stop` in the same cycle, before the scoreboard has compared it, so without the switch a coverage stop could hide a scoreboard check (it did for M09, whose `CHK-GNT-ID` was preempted by `cp_gnt_id_match`). The test prints a `NOT A SIGN-OFF RUN` warning under `+SB_ONLY`, and `CHK-COVER` then fails, so it can never be used for sign-off. Every mutant fails at least one test on the scoreboard alone. M01 (BUG-001, asynchronous reset) is the weakest by construction: the smoke test only resets on a clock edge, where asynchronous and synchronous resets agree, so the white-box `WB_SYNC_RST` sees it first there, and the scoreboard alone still fails 3 of the 9 tests: `wrr_reset_test` (which moves `rst` between edges), `wrr_random_test` and `wrr_corner_test`. `wrr_random_glitch_test`, which is not in the 9-test mutation set, catches it the same way on the shipped RTL (table above). `SCOREBOARD-ONLY: 11 / 12` is the narrower first-killing-test measure (M01 again).

Run evidence: `results/evidence/` holds the per-run verdicts (fixed and shipped RTL), the first failing checks on the shipped RTL, SVA cover hits, FCOV lines, the mutation output, the TS-11 parameter negatives and the formal results (`formal.txt`), all copied from the logs by `scripts/collect_evidence.sh`.

## What is not verified locally / known limitations

- **Array bins in crosses:** Verilator 5.049 records an array bin (`bins x[] = {[lo:hi]}`) on a coverpoint that takes part in a `cross` as one bin. The two crosses that used array coverpoints (`x_gid_acked`, `x_value_refill`) are therefore written as folded coverpoints (`gid*2 + acked`, `value*2 + during_refill`), and `scripts/fcov_union.py` checks every array-bin declaration in `cov/` against the bin count in the coverage file (`FCOV-ARRAY ... 0 collapsed or mismatched`), failing if any array collapses.
- **Cross pruning:** the model avoids `binsof` cross selects (Verilator 5.049 ignores them): pruned crosses are written as single coverpoints whose bins are only the legal cells (for example `cp_prio_rel`). An `ignore_bins` whose value is a parameter expression is also not written to the coverage file, so the union script applies the matching line of `cov/fcov_exclusions.txt` (one line per PRIORITY_W = 2 configuration).
- **X/Z checks:** Verilator is 2-state, so `A_KNOWN`, `A_KNOWN_IN`, `A_KNOWN_UPT`, CHK-RST-X and CHK-IN-X cannot fire in the UVM regression. TS-10 (`bash scripts/run_x4.sh`) runs the X/reset rules on Icarus Verilog 14 (4-state) as a directed bench, in three phases: X inputs into the first reset, X on `rst` mid-run, and X on `req`, `ack` and the priority-update payload out of reset (exactly 3 detections required). Fixed RTL passes and the negative control is caught. Icarus lacks `break` and whole-array assignment, so the script runs a temporary copy of the RTL with those two constructs rewritten (semantics-preserving; the source is untouched). Running the full UVM flow 4-state needs a commercial simulator.
- **Clocking blocks:** Verilator 5.049 builds a clocking block's sampling logic only when code inside the interface's own scope refers to it. Read only from a class in a package (the UVM monitor), `mon_cb` inputs come back as 0; a stand-alone reproduction is a 15-line interface plus a package class. `wrr_if` now contains that reference, the CHK-MON-CB check, which compares every `mon_cb` sample with the pins at the same edge and fails the run on any difference. The monitor samples through `mon_cb` (`#1step` inputs); `+define+WRR_MON_PINS` switches it back to direct pin reads at the edge, which give the same values under TIMING_OK and CHK-MON-RACE.
- **Configurations:** twelve configurations are in the regression: every legal N (4, 8, 16, 32, 64) at PRIORITY_W = 4, PRIORITY_W = 1, 2, 3 and 5 at N = 8, PRIORITY_W = 2 at N = 32, and the CREDIT_W corners N = 8 / CW = 5 and N = 64 / PW = 5 / CW = 16 (`scripts/regress.sh`). Other PRIORITY_W/CREDIT_W pairs compile through the same defines; illegal pairs are rejected by CHK-PARAM (TS-11).
- **Coverage percentages** are printed for information only. The deliverable is the coverage model itself.
