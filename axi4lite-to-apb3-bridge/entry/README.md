# AXI4-Lite to APB3 bridge (`axi2apb_bridge`): UVM verification entry

A self-checking SystemVerilog/UVM environment for the Moores Lab "axi4lite-to-apb3-bridge" sample (MAS AXI to APB Bridge v1.0a).
It includes:

- an AXI4-Lite master agent (decoupled issue/collect, 1-3 requests in flight, independent AW/W/AR skew, reset-aware) and a reactive APB3 slave agent;
- a spec-derived predictor (register model, decode, read-modify-write, timeout, error recording);
- a cycle-timing scoreboard;
- protocol, response-dependency, liveness and reset assertions, each with an antecedent cover;
- thirteen covergroups, with per-covergroup sample counts (`FCOV`) and goal-only bin percentages (`FCOV-GOAL`) in every log;
- 10 tests;
- 5 confirmed RTL bugs;
- a mutation script that shows each check catches its fault.

Document map: `testplan.md` holds the requirement → test → check → coverage traceability and the spec ambiguities; `dut_bugs/` holds the bug reports.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`MAS_AXI_to_APB_Bridge.pdf`, `axi2apb_bridge_registers.xml`), plus `MAS_AXI_to_APB_Bridge.txt`, a plain-text rendering of the PDF (pdftotext) for text tools; every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities (AMB-*), checks (CHK-*/A_*), tests (TS-*), coverage (COV-*), traceability, failure-mode table |
| `tb/br_ctl_if.sv` | Reset and cycle counter. The AXI/APB pins use the bundle's own `axi4lite_if` / `apb3_if`. |
| `tb/br_items.sv` | Stimulus item, AXI handshake event, APB transfer, checked transaction |
| `tb/br_axi_agent.sv` | AXI master driver (independent AW/W/AR issue, B/R collectors, `cfg.outstanding` depth, back-pressure, reset that idles the bus at once), AXI monitor, agent |
| `tb/br_apb_agent.sv` | Reactive APB slave with memory and address-selected wait states/errors, APB monitor, agent |
| `tb/br_reg_model.sv` | `uvm_reg` model of the control block (`br_reg_block`, MAS §9.2-§9.6) |
| `tb/br_predictor.sv` | Reference model, written from the MAS only |
| `tb/br_scoreboard.sv` | Transfer, data, response and cycle-timing checks |
| `tb/br_env.sv`, `tb/br_env_cfg.sv`, `tb/br_pkg.sv`, `tb/tb_top.sv`, `tb/files.f` | Environment, config, package, top, filelist |
| `sva/br_sva.sv`, `sva/br_sva_bind.sv` | Reset, APB, AXI, READY pre-assertion and ordering assertions plus covers; bound to every `axi2apb_bridge` instance |
| `cov/br_coverage.sv` | Transaction / strobe / APB phase / APB transfer / error / error-record readback / timeout / timeout-off / register / reset / request-handshake covergroups |
| `cov/fcov_exclusions.txt`, `scripts/fcov_union.py` | Cross cells excluded by `binsof` selects (Verilator does not mark them), and the script that merges every run's coverage file into the bin-level union (`results/evidence/fcov_union.txt`) |
| `tests/br_seq_lib.sv`, `tests/br_tests.sv` | Sequences and tests (TS-01..TS-10) |
| `tests/directed.list`, `tests/random.list` | Regression lists (32-bit) |
| `tests/dw64.list`, `tests/dw64_random.list` | 64-bit data-width regression lists (APB-window tests) |
| `dut_bugs/BUG-00*.md` | Confirmed RTL bugs, each with spec reference, RTL location, reproduction, and expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL (each change tagged `[FIX BUG-00n]`). It shows the environment passes on a spec-correct DUT and is the base for mutation testing. **Not** the shipped DUT. |
| `scripts/build.sh`, `run.sh`, `regress.sh`, `mutate.sh` | Build, single test, regression, mutation testing |
| `scripts/collect_evidence.sh`, `results/evidence/` | Lines copied from the last local runs' logs: per-run verdicts (32-bit, 64-bit and shipped RTL, with the first failing checks on the shipped RTL), SVA cover hit counts, FCOV lines per log and the mutation output; `sb_checks.txt` = scoreboard comparisons per check over the regression |

## Simulator and setup

- **Verilator 5.049** (oss-cad-suite build `v5.048-343`), `--binary --timing --assert --coverage-user`. UVM needs Verilator ≥ 5.036 or so.
- **UVM:** Accellera `uvm-core` 2020.3.1 (IEEE 1800.2-2020), compiled with `+define+UVM_NO_DPI`.
- **z3** on `PATH` (oss-cad-suite ships it); bash, sed, grep, perl (for `mutate.sh`).

```bash
export PATH=$HOME/oss-cad-suite/bin:$PATH
export UVM_HOME=/path/to/uvm-core      # git clone -b 2020.3.1 https://github.com/accellera-official/uvm-core
```

## Pointing the testbench at the RTL

The DUT is read from the bundle's own filelist, `<RTL_DIR>/rtl.vf`, and the RTL is used unmodified. The testbench drives and samples the bundle's `axi4lite_if` and `apb3_if` directly.
`RTL_DIR` defaults to `../sample/rtl`. If you unzipped the sample somewhere else, pass the path to its `rtl/` folder:

```bash
bash scripts/regress.sh /path/to/axi4lite-to-apb3-bridge/rtl baseline
```

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]           # -> build/<TAG>/simv
bash scripts/run.sh    TEST [SEED] [TAG]         # one test; log in build/<TAG>/logs/TEST_sSEED.log
bash scripts/regress.sh [RTL_DIR] [TAG]          # 10 tests (seed 1) + the 6 tests of random.list x SEEDS
SEEDS="2 3 4 5 6 7 8 9" bash scripts/regress.sh
bash scripts/run.sh br_random_test 7 baseline +N_ITEMS=5000
bash scripts/run.sh br_smoke_test 1 baseline +TRACE=60  # print both buses for the first 60 cycles
bash scripts/mutate.sh > build/mutate.out        # fault injection on copies of dut_bugs/fixed_rtl
bash scripts/collect_evidence.sh                 # copy verdict / SVA-COVER / FCOV / mutation lines from build/ into results/evidence/
DEFINES="+define+BR_DW=64" DIRECTED=dw64.list RANDOM_LIST=dw64_random.list   bash scripts/regress.sh dut_bugs/fixed_rtl dw64                 # 64-bit data-width regression
grep FCOV build/<TAG>/logs/*.log                                  # per-covergroup samples (FCOV) and goal-only % (FCOV-GOAL)
```

A test **passes** only if the simulator exits 0, prints `TEST PASSED`, and logs no `%Error` (SVA failure).
`regress.sh` and `mutate.sh` exit non-zero on any failure or surviving mutant. Runs are reproducible: the same TEST + SEED + RTL gives the same log.

## How the checking works

- **Ordering:** both monitors stamp events with the clock edge. Once per cycle the scoreboard processes that edge's events in a fixed order: reset, AXI requests, APB transfers, AXI responses. That makes the cycle-accurate checks deterministic.
- **Independent prediction:** the predictor plans each accepted transaction from the MAS alone, with no reference to the RTL:
  - region and enable decide control block, DECERR, or APB;
  - WSTRB decides a full write or a read-modify-write;
  - PADDR is the aligned AXI address;
  - the register model gives read data and error-register state.

  For APB reads and the RMW merge it uses the PRDATA the bridge was shown. That checks the bridge's transformation, not the slave.
- **Timing (MAS §10, §7.4):** first SETUP 2 cycles after acceptance, response VALID 1 cycle after the last ACCESS cycle, DECERR 2 cycles after acceptance. Wait states and back-pressure add exactly their own cycles.
- **Negative stimulus:**
  - the APB responder drives random PRDATA/PREADY/PSLVERR in every cycle except the completing ACCESS cycle;
  - the AXI driver drives random payload while VALID is low;
  - the stimulus-side assertions (`M_*`) prove the driver itself is legal.
- **Register model:** `tb/br_reg_model.sv` is a `uvm_reg` model (`br_reg_block`) of the six control-block registers (§9.2-§9.6): field positions, RO/RW access policies and reset values from the MAS table. The predictor keeps its register state in that model: every observed AXI control-block write is applied with `predict(UVM_PREDICT_WRITE)` after merging the WSTRB bytes into the mirror (so the access policy decides which bits change), every read is predicted from the mirror and compared on every bit (STATUS.BUSY included, AMB-04), and each error response updates STATUS/ERR_ADDR/ERR_INFO with `UVM_PREDICT_DIRECT` because the bridge, not the bus, writes those RO fields. The model is a passive mirror with no bus adapter: the MAS defines only the AXI front door, which the AXI agent already drives.
- **Checker reuse:** `sva/br_sva.sv` is standalone by default (no package dependency; failures through `$error` and the `n_fail` count), so it can be dropped into a formal or non-UVM bench as is. `sva/br_sva_bind.sv` attaches it to every `axi2apb_bridge` instance with `bind` (ports connected to the DUT's own interface ports; no edit to the RTL or to `tb_top`). This bench builds with `+define+BR_SVA_UVM` (`scripts/build.sh`), which also reports every failure as a UVM_ERROR, so an assertion failure fails the UVM verdict.

## Results (Verilator 5.049; GitHub Actions runs 47971923218 and 47982412132, same scripts as locally)

| RTL | Command | Result |
|---|---|---|
| Reference-fixed (`dut_bugs/fixed_rtl`) | `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` | **34 / 34 pass** (10 directed at seed 1 + 6 seeded tests × seeds 2–5) |
| Shipped (`../sample/rtl`) | `bash scripts/regress.sh` | **0 / 34 pass**: every run fails on at least one reported bug |
| Reference-fixed, 64-bit data (`+define+BR_DW=64`) | `DEFINES="+define+BR_DW=64" DIRECTED=dw64.list RANDOM_LIST=dw64_random.list bash scripts/regress.sh dut_bugs/fixed_rtl dw64` | **14 / 14 pass** (APB-window tests TS-03/04/07/09/10 + seeded random) |
| Shipped, 64-bit data | same with `../sample/rtl` | **0 / 14 pass**: every run fails on at least one reported bug |

Functional coverage, bin-level union over every fixed-RTL run of each width (`python3 scripts/fcov_union.py build/fixed build/dw64`, `results/evidence/fcov_union.txt`): **32-bit 417 / 417 goal bins (100 %), 64-bit 252 / 252 (100 %)**. Illegal and ignore bins are not goals; the cells Verilator records as ordinary bins (cross `binsof` selects, and register-driven bins that cannot occur at DW = 64, AMB-11) are excluded by `cov/fcov_exclusions.txt`, each with its reason. Scoreboard comparisons per check over the same runs are in `results/evidence/sb_checks.txt`.

What the shipped RTL triggers, per directed test (seed 1; assertion or scoreboard check, with error count):

| Test | Failures | Bug |
|---|---|---|
| every test | `A_RST_OUTPUTS` ×5 at power-on reset (×131 in `br_reset_test`, ×29 in `br_random_test`) | BUG-001 |
| `br_reset_test` | `A_RST_ASYNC` ×53 (outputs not cleared until the next clock edge) | BUG-002 |
| `br_ordering_test` | `A_RESP_ORDER` ×299, `CHK-ACCEPT-BUSY` ×45, `A_WRITE_FIRST` ×39, `A_ACCEPT_IDLE` ×19 (read accepted while a write is pending) | BUG-003 |
| `br_error_test` | `A_PADDR_ALIGNED` ×10, `CHK-APB-ADDR` ×3 | BUG-004 |
| `br_unaligned_test` | `A_PADDR_ALIGNED` ×36, `CHK-APB-ADDR` ×12 | BUG-004 |
| `br_unaligned_test` | `CHK-RDATA` ×9 (wrong register returned for an unaligned address) | BUG-005 |
| `br_random_test` | `A_RESP_ORDER` ×289, `A_PADDR_ALIGNED` ×288, `CHK-APB-ADDR` ×80, `A_ACCEPT_IDLE` ×69, `CHK-ACCEPT-BUSY` ×47, `A_WRITE_FIRST` ×11, `A_RST_ASYNC` ×10 | BUG-001…004 |

Each bug report in `dut_bugs/` gives the spec reference, the RTL line, the command and the expected vs actual values.

### Mutation testing (`bash scripts/mutate.sh`)

Each mutant is one edit applied to a copy of `dut_bugs/fixed_rtl`. "Killed" means at least one test failed.

| Mutant | Fault | Result | First failing test (check) |
|---|---|---|---|
| M01 | BUG-001 back: READY high during reset | **killed** | br_smoke_test (A_RST_OUTPUTS) |
| M02 | BUG-002 back: synchronous reset of the FSM | **killed** | br_reset_test (A_RST_ASYNC) |
| M03 | BUG-003 back: ARREADY ignores pending AW/W | **killed** | br_ordering_test (A_WRITE_FIRST) |
| M04 | BUG-004 back: PADDR keeps low bits | **killed** | br_error_test (A_PADDR_ALIGNED) |
| M05 | BUG-005 back: unaligned register decode | **killed** | br_unaligned_test ([CHK-RDATA]) |
| M06 | RMW merge keeps the wrong byte lanes | **killed** | br_smoke_test ([CHK-APB-WDATA]) |
| M07 | partial write sent as a full write (no RMW) | **killed** | br_smoke_test ([CHK-APB-DIR]) |
| M08 | timeout one cycle late | **killed** | br_timeout_test ([CHK-TO]) |
| M09 | read data bit 0 corrupted | **killed** | br_smoke_test ([CHK-RDATA]) |
| M10 | STATUS code for timeout wrong | **killed** | br_timeout_test ([CHK-RDATA]) |
| M11 | CTRL.ENABLE resets to 0 | **killed** | br_smoke_test ([CHK-RDATA]) |
| M12 | B response dropped without BREADY | **killed** | br_ordering_test (A_ACCEPT_IDLE) |
| M13 | read ignores APB wait states | **killed** | br_smoke_test (A_ABORT_ONLY_ON_TIMEOUT) |
| M14 | ERR_ADDR wrong on read errors | **killed** | br_error_test ([CHK-RDATA]) |
| M15 | timeout active with TO_EN = 0 | **killed** | br_timeout_test (A_ABORT_ONLY_ON_TIMEOUT) |
| M16 | BUG-003 write side back: AW/W accepted while a read is captured | **killed** | br_ordering_test (A_ACCEPT_IDLE) |
| M17 | AWREADY waits for AWVALID (no READY pre-assertion in IDLE) | **killed** | br_smoke_test (A_READY_PREASSERT) |
| M18 | WREADY dropped once AW is captured alone (partial acceptance) | **killed** | br_csr_test (A_PARTIAL_READY) |
| M19 | RMW write-back issued after a failed read leg | **killed** | br_strobe_test (A_APB_XFER_COUNT) |
| M20 | timeout never fires (missing abort) | **killed** | br_timeout_test (A_ABORT_DEADLINE) |
| M21 | PADDR not 0 while idle or in reset | **killed** | br_smoke_test (A_RST_OUTPUTS) |

**Score: 21 / 21 killed** (`bash scripts/mutate.sh`, Verilator 5.049, reproduced on GitHub Actions run 47971923218, `results/evidence/mutation.txt`; first failing check per mutant as printed by the script). M17-M21 were added with the READY pre-assertion, partial-acceptance, transfer-count, abort-deadline and APB reset-value assertions; each is killed first by the assertion written for it, which shows the new checks are not vacuous. M15 survived an earlier run: with TO_EN = 0 the counter does not advance, so a counter that ignores TO_EN only aborts when TO_CYCLES = 0, which TS-06 did not exercise. TS-06 now runs TO_EN = 0 with TO_CYCLES = 0, `br_to_off_cg` covers the case, and M15 is killed by `br_timeout_test` (CHK-TO) in a second run (`MUTANTS="M15"`).


## What is not verified locally / known limitations

- **Cross-bin exclusions:** Verilator 5.049 ignores explicit cross-bin selects (`binsof ... intersect`) with a COVERIGN warning and records those cells as ordinary bins, so the simulator's own covergroup percentage would include cells marked `ignore_bins`/`illegal_bins`; the bench therefore does not print it, and `scripts/run.sh` appends each run's goal-only percentage per covergroup (`FCOV-GOAL`, computed from that run's coverage file by `fcov_union.py --run`). `cov/fcov_exclusions.txt` mirrors each such declaration (one regular expression per line, naming the declaration and its reason), and `scripts/fcov_union.py` applies it when it merges the per-run coverage files into the bin-level union in `results/evidence/fcov_union.txt`. The script reports any pattern that matches no bin, so the list cannot drift from the model, and it reports any illegal cell a run hit. The coverage source itself is standard IEEE 1800.
- **DW = 64 coverage goal:** the 64-bit regression runs the register-free tests only (AMB-11: CTRL shares the 0x000 word with ID, STATUS / ERR_INFO are not word-aligned), so ENABLE = 1 and TO_EN = 0 throughout. The coverage model states this itself: `br_csr_cg`, `br_to_cg`, `br_errrec_cg` and `br_ctrl_cg` are built only at DW = 32, and every other bin that needs ENABLE = 0, TO_EN = 1, TIMEOUT = 0 or a register write is a `DW64_*` `ignore_bins` whose value list is empty at DW = 32. Because Verilator does not record parameter-valued ignore_bins, `cov/fcov_exclusions.txt` mirrors them as `ignore@dw64` lines; each such bin is a goal, and covered, in the DW = 32 configuration.
- **X/Z checks:** Verilator is 2-state, so `A_KNOWN` cannot fire locally.
- **Reset-release latency** through the synchronizer is not specified (AMB-02) and not checked.
- **64-bit option:** regressed on the APB-window tests and the reset test (TS-03/04/07/08/09/10). Register requirements are not claimed for 64-bit, because the register layout is unspecified (AMB-11); register accesses inside those tests are checked against the 32-bit layout per aligned word (live checks: a mismatch fails the test).
- **SVA timeout shadow:** `A_WAIT_HOLD` and `A_ABORT_ONLY_ON_TIMEOUT` rebuild CTRL.TO_EN / TO_CYCLES from OKAY register writes seen on the AXI pins (32-bit map). With DW = 64 the abort-count assertion is disabled; a timeout exit from a wait state is accepted only after an OKAY control-block write has been seen (before that the reset value TO_EN = 0 is known at either width, so an exit is a failure).
- **UVM DPI:** compiled with `UVM_NO_DPI`. `tb_top` reads `+UVM_TESTNAME` itself.
