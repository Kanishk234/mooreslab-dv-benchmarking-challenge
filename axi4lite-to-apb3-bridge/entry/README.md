# AXI4-Lite to APB3 bridge (`axi2apb_bridge`): UVM verification entry

**Feature model:** `feature_model/feature_model.json` (machine-readable features → requirements → tests, checks, coverage) and `feature_model/feature_model.md` (the same model as tables), generated from `testplan.md`.

A self-checking SystemVerilog/UVM environment for the Moores Lab "axi4lite-to-apb3-bridge" sample (MAS AXI to APB Bridge v1.0a).
It includes:

- an AXI4-Lite master agent (decoupled issue/collect, 1-3 requests in flight, independent AW/W/AR skew, reset-aware) and a reactive APB3 slave agent;
- a spec-derived predictor (register model, decode, read-modify-write, timeout, error recording);
- a cycle-timing scoreboard;
- protocol, response-dependency, liveness and reset assertions, each with an antecedent cover;
- fifteen covergroups (incl. COV-DATA per-lane data corners and COV-ERRADDR, the ERR_ADDR record read back), every log ending with one `FCOV <covergroup> samples=<n> pct=<p>` line per covergroup (goal-only bin percentage of that run; a missing percentage fails the run);
- 17 UVM tests (TS-01..TS-05, TS-08..TS-10, and the TS-06 / TS-07 scenario families TS-06a..d, TS-07a..e, each with its own requirements) plus a 4-state X/Z bench (TS-11, Icarus);
- 5 confirmed RTL bugs;
- a mutation script that shows each check catches its fault, with a scoreboard-only mode (`SB_ONLY=1`: assertions compiled silent with `+define+BR_SVA_MUTE`, never a run-time switch).

Document map: `testplan.md` holds the requirement → test → check → coverage traceability and the spec ambiguities; `dut_bugs/` holds the bug reports.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own documents, copied unchanged from the benchmark bundle (`MAS_AXI_to_APB_Bridge.pdf`, `axi2apb_bridge_registers.xml`, and the AMBA specifications it cites: `AMBAaxi.pdf` = ARM IHI 0022B, `IHI0024D_amba_apb_protocol_spec.pdf` = ARM IHI 0024D; testplan.md maps the AXI/APB section numbers it uses onto them), plus `MAS_AXI_to_APB_Bridge.txt`, a plain-text rendering of the PDF (pdftotext) for text tools; every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities (AMB-*), checks (CHK-*/A_*), tests (TS-*), coverage (COV-*), traceability, failure-mode table |
| `tb/br_ctl_if.sv` | Reset and cycle counter. The AXI/APB pins use the bundle's own `axi4lite_if` / `apb3_if`. |
| `tb/br_items.sv` | Stimulus item, AXI handshake event, APB transfer, checked transaction |
| `tb/br_axi_agent.sv` | AXI master driver (independent AW/W/AR issue, B/R collectors, `cfg.outstanding` depth, back-pressure, reset that idles the bus at once), AXI monitor, agent |
| `tb/br_apb_agent.sv` | Reactive APB slave with memory and address-selected wait states/errors, APB monitor, agent |
| `tb/br_reg_model.sv` | `uvm_reg` model of the control block (`br_reg_block`, MAS §9.2-§9.6) |
| `tb/br_predictor.sv` | Reference model, written from the MAS only |
| `tb/br_scoreboard.sv` | Transfer, data, response and cycle-timing checks |
| `tb/br_env.sv`, `tb/br_env_cfg.sv`, `tb/br_pkg.sv`, `tb/tb_top.sv`, `tb/files.f` | Environment, config, package, top, filelist |
| `sva/br_sva.sv`, `sva/br_sva_bind.sv` | Bridge-specific reset, APB, AXI, READY pre-assertion, mapping, timeout and ordering assertions plus every antecedent cover; bound to every `axi2apb_bridge` instance |
| `sva/axi4lite_proto_sva.sv`, `sva/apb3_proto_sva.sv` | Interface-level protocol checkers (AXI4-Lite handshake holds for both sides; APB requester sequencing and the completer's recommended PSLVERR practice), bound to every `axi4lite_if` / `apb3_if` instance, so they are reusable on any bench built from those interfaces |
| `cov/br_coverage.sv` | Transaction / strobe / APB phase / APB transfer / error / error-record readback / timeout / timeout-off / register / reset / request-handshake covergroups |
| `cov/fcov_exclusions.txt`, `scripts/fcov_union.py` | Cross cells excluded by `binsof` selects (Verilator does not mark them), and the script that merges every run's coverage file into the bin-level union (`results/evidence/fcov_union.txt`) |
| `tests/br_seq_lib.sv`, `tests/br_tests.sv` | Sequences and tests (TS-01..TS-10; TS-06 and TS-07 as scenario-family tests) |
| `tests/x4/br_x4_tb.sv`, `scripts/run_x4.sh` | TS-11: 4-state X/Z bench on Icarus Verilog, with two negative controls |
| `tests/directed.list`, `tests/random.list` | Regression lists (32-bit): the eight tests TS-01..TS-05 and TS-08..TS-10, the nine TS-06 / TS-07 scenario-family tests (`br_timeout_{limits,rmw_legs,off,wide}_test`, `br_ordering_{order,race,bp,busy,pipe}_test`; no umbrella test, so no scenario runs twice), and eight seeded tests |
| `tests/dw64.list`, `tests/dw64_random.list` | 64-bit data-width regression lists (the same 17 tests and the same eight seeded tests) |
| `dut_bugs/BUG-00*.md` | Confirmed RTL bugs, each with spec reference, RTL location, reproduction, and expected vs actual |
| `dut_bugs/fixed_rtl/` | Reference-fixed copy of the RTL (each change tagged `[FIX BUG-00n]`; the DW = 64 register lane layout of AMB-11 is tagged `[DV-INTERIM AMB-11]`). It shows the environment passes on a spec-correct DUT and is the base for mutation testing. **Not** the shipped DUT. |
| `scripts/build.sh`, `run.sh`, `regress.sh`, `mutate.sh` | Build, single test (fails on any `%Error`, UVM error, illegal coverage bin hit or missing per-covergroup percentage), regression (writes a machine-readable per-test status file `build/TAG/status.jsonl`, exported to `results/evidence/status_TAG.jsonl`), mutation testing |
| `scripts/gen_feature_model.py`, **`feature_model/feature_model.json`** (+ **`feature_model/feature_model.md`**; byte-identical mirror in `reports/extract-verification-features-report/moore-report.json` / `.md`) | Machine-readable feature model generated from the testplan: features (requirement families) -> requirements -> tests, checks and coverage; the Markdown twin shows the same model as tables. `check_docs.sh` fails if it is out of date |
| `scripts/check_docs.sh`, `scripts/gen_trace.py` | Document lint: every check / assertion / coverage name in the documents exists in the source, and the testplan section 5 REQ column is the exact inverse of the section 6 traceability table (`gen_trace.py` regenerates it) |
| `scripts/collect_evidence.sh`, `results/evidence/` | Lines copied from the last local runs' logs: per-run verdicts (32-bit, 64-bit and shipped RTL, with the first failing checks on the shipped RTL), SVA cover hit counts, FCOV lines per log, the mutation output and the scoreboard-only mutation output (`mutation_sb_only.txt`); `sb_checks.txt` = scoreboard comparisons per check over the regression |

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
bash scripts/regress.sh [RTL_DIR] [TAG]          # 17 tests (seed 1) + the 8 tests of random.list x SEEDS
SEEDS="2 3 4 5 6 7 8 9" bash scripts/regress.sh
bash scripts/run.sh br_random_test 7 baseline +N_ITEMS=5000
bash scripts/run.sh br_smoke_test 1 baseline +TRACE=60  # print both buses for the first 60 cycles
bash scripts/mutate.sh > build/mutate.out        # fault injection on copies of dut_bugs/fixed_rtl
bash scripts/collect_evidence.sh                 # copy verdict / SVA-COVER / FCOV / mutation lines from build/ into results/evidence/
DEFINES="+define+BR_DW=64" DIRECTED=dw64.list RANDOM_LIST=dw64_random.list   bash scripts/regress.sh dut_bugs/fixed_rtl dw64                 # 64-bit data-width regression
grep '^FCOV ' build/<TAG>/logs/*.log                              # per-covergroup samples and goal-only % of each run
SB_ONLY=1 bash scripts/mutate.sh                                  # scoreboard-only kills (SVA compiled silent)
TEST=br_timeout_rmw_legs_test; bash scripts/run.sh $TEST 1 fixed  # one TS-06 / TS-07 scenario family
bash scripts/run_x4.sh [RTL_DIR]                                  # TS-11 4-state X/Z run (Icarus): clean PASS + two negative controls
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
- **Agent self-checks:** the AXI driver reports `DRV-READY-TIMEOUT` (request VALID never accepted) and `DRV-RESP-TIMEOUT` (accepted request never answered, per B / R channel) once each, bounded by `cfg.ready_timeout` / `cfg.resp_timeout` (`+READY_TIMEOUT` / `+RESP_TIMEOUT`); by default the driver reports and keeps waiting (reset or the global watchdog ends the wait), and with `cfg.timeout_fatal` (`+TIMEOUT_FATAL`) it stops the run at the first hung handshake; the APB monitor re-samples PADDR / PWRITE / PWDATA at every ACCESS edge against SETUP (`MON-APB-STABLE`); the AXI monitor flags an ARESETn pulse released before any clock edge sampled it (`MON-RST-PULSE`), since the scoreboard takes reset in-stream from those edges.
- **Per-transaction APB responses:** besides the address regions (testplan §3.2), a test can plan the exact wait states and PSLVERR of the next transfer to a word (`br_apb_mem::plan`; TS-05 uses it for long-wait errors and same-address OKAY follow-ups). The scoreboard never reads the plan: it checks against the PREADY / PSLVERR the APB monitor saw.
- **Provisional expectations:** compares that rest on a DV decision still awaiting the MAS author (STATUS.BUSY, AMB-04; the DW = 64 upper register lane, AMB-11) are counted as `CHK-RDATA-PROV`, and a mismatch confined to those bits fails under that ID rather than `CHK-RDATA`. Register-access latency, which the MAS does not give (AMB-06), is checked for constancy (`CHK-CSR-LAT-CONST`) as well as against the 4-cycle bound.
- **Liveness:** `A_RESP_LIVENESS` is checked while TO_EN = 1 with the bound the timeout guarantees; with TO_EN = 0 the MAS allows an indefinite wait, so `A_RESP_LIVENESS_TO_OFF` applies only because this environment bounds the APB wait: `br_sva` defaults to `ENV_LIVE = 0` (only what the MAS guarantees) and `sva/br_sva_bind.sv` sets `ENV_LIVE = 1` for this bench; under `BR_SVA_FORMAL` both become `s_eventually` properties with a PREADY fairness assumption.
- **Register model:** `tb/br_reg_model.sv` is a `uvm_reg` model (`br_reg_block`) of the six control-block registers (§9.2-§9.6): field positions, RO/RW access policies and reset values from the MAS table. The predictor keeps its register state in that model: every observed AXI control-block write is applied with `predict(UVM_PREDICT_WRITE)` after merging the WSTRB bytes into the mirror (so the access policy decides which bits change), every read is predicted from the mirror and compared on every bit (STATUS.BUSY included, AMB-04), and each error response updates STATUS/ERR_ADDR/ERR_INFO with `UVM_PREDICT_DIRECT` because the bridge, not the bus, writes those RO fields. The model is a passive mirror with no bus adapter: the MAS defines only the AXI front door, which the AXI agent already drives.
- **Checker reuse:** `sva/br_sva.sv` is standalone by default (no package dependency; failures through `$error` and the `n_fail` count), so it can be dropped into a formal or non-UVM bench as is. `sva/br_sva_bind.sv` attaches it to every `axi2apb_bridge` instance with `bind` (ports connected to the DUT's own interface ports; no edit to the RTL or to `tb_top`). This bench builds with `+define+BR_SVA_UVM` (`scripts/build.sh`), which also reports every failure as a UVM_ERROR, so an assertion failure fails the UVM verdict. The bus-legality rules that do not depend on the bridge live in the two interface checkers, bound to the interface types (`bind axi4lite_if ...`, `bind apb3_if ...`) with the same reporting; `ADDR_WIDTH` and `DATA_WIDTH` reach every checker through its bind.
- **Pin drives:** both BFMs drive the bus with nonblocking assignments 1 ns after the clock edge (2 ns for issue decisions), and both monitors sample at the edge, so drive and sample never race.
- **Quiet-PSLVERR build:** the normal responder drives legal PSLVERR noise outside the completing ACCESS cycle (APB §3.4). `bash scripts/run_quiet.sh` builds with `+define+BR_APB_QUIET`, where the responder keeps PSLVERR low and `apb3_proto_sva` is bound with `QUIET_PSLVERR = 1`, so the completer rule `M_PSLVERR_QUIET` is checked on TS-01, TS-03, TS-04 and TS-05 (CI stage `bridge:quiet`, evidence `results/evidence/quiet.txt`).
- **Coverage provenance:** the coverage collector classifies every bus-derived field itself from the monitors' events (AW/W order, queued, gap, latency, back-pressure, wait states, response, error source and leg); the scoreboard contributes only the decode class and the register state. No covergroup compares a value; COV-DATA samples only stimulus (WDATA as presented, PRDATA as returned by the responder).

## Results (Verilator 5.049, local runs of the scripts below; evidence in `results/evidence/`)

| RTL | Command | Result |
|---|---|---|
| Reference-fixed (`dut_bugs/fixed_rtl`) | `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` | **49 / 49 pass** (17 directed at seed 1: TS-01..TS-05, TS-08..TS-10 and the nine TS-06 / TS-07 family tests; + 8 seeded tests × seeds 2–5) |
| Shipped (`../sample/rtl`) | `bash scripts/regress.sh` | **0 / 49 pass**: every run fails on at least one reported bug |
| Reference-fixed, 64-bit data (`+define+BR_DW=64`) | `DEFINES="+define+BR_DW=64" DIRECTED=dw64.list RANDOM_LIST=dw64_random.list bash scripts/regress.sh dut_bugs/fixed_rtl dw64` | **49 / 49 pass** (the same 17 directed tests at seed 1 + the same 8 seeded tests × seeds 2–5) |
| Shipped, 64-bit data | same with `../sample/rtl` (tag `baseline_dw64`) | **0 / 49 pass**: every run fails on at least one reported bug |
| 4-state X/Z (TS-11, Icarus) | `bash scripts/run_x4.sh` | clean **PASS** on the reference-fixed RTL; negative controls `x_prdata` and `x_ready` **FAIL** by X4-PAYLOAD / X4-CTRL as required (`results/evidence/x4.txt`); the shipped RTL's clean run fails on BUG-001 |

Functional coverage, bin-level union over every fixed-RTL run of each width (`python3 scripts/fcov_union.py build/fixed build/dw64`, `results/evidence/fcov_union.txt`): **32-bit 680 / 680 goal bins (100 %), 64-bit 820 / 820 (100 %)**. Illegal and ignore bins are not goals; the cells Verilator records as ordinary bins (cross `binsof` selects, parameter-valued ignore bins) are excluded by `cov/fcov_exclusions.txt`, each with its reason. The 64-bit goal count is higher because byte lanes 4-7, address offsets 4-7 and strobe chunk 1 exist only there. Per-value bins are declared one by one (`lane0..lane7`, `off1..off7`, `c0/c1`), because Verilator 5.049 folds an array bin over a parameter range (`bins x[] = {[0:SW-1]}`) into a single bin; v5 of this entry counted `cp_low.off` and `cp_chunk.c` that way, and they are now split. Scoreboard comparisons per check over the same runs are in `results/evidence/sb_checks.txt`; per-run verdicts with the first failing line and the run's coverage are in `results/evidence/status_<tag>.jsonl` (one JSON object per run).

What the shipped RTL triggers, per directed test (seed 1; assertion or scoreboard check, with error count):

| Test | Failures | Bug |
|---|---|---|
| every test | `A_RST_OUTPUTS` ×5 at power-on reset (×182 in `br_reset_test`, ×62 in `br_random_test`) | BUG-001 |
| every test | `A_READY_PREASSERT` (ARREADY high in IDLE beside a presented write: ×4 in `br_smoke_test` up to ×252 in `br_random_test`) | BUG-003 |
| `br_reset_test` | `A_RST_ASYNC` ×77 (outputs not cleared until the next clock edge) | BUG-002 |
| `br_ordering_race_test` | `A_RESP_ORDER` ×262, `A_APB_NEEDS_REQ` ×145, `CHK-ACCEPT-BUSY` ×40, `A_WRITE_FIRST` ×34, `CHK-WRITE-FIRST` ×34, `A_APB_XFER_COUNT` ×34, `A_ACCEPT_IDLE` ×8 (read accepted while a write is pending) | BUG-003 |
| `br_ordering_pipe_test`, `br_ordering_busy_test` | `A_RESP_ORDER` ×23 / ×7, `A_APB_NEEDS_REQ` ×14 / ×6, `A_ACCEPT_IDLE` ×6 / ×1, `CHK-ACCEPT-BUSY` ×4 / ×1 | BUG-003 |
| `br_error_test` | `A_PADDR_ALIGNED` ×22, `A_PADDR_MAP` ×5, `CHK-APB-ADDR` ×5 | BUG-004 |
| `br_unaligned_test` | `A_PADDR_ALIGNED` ×79, `A_PADDR_MAP` ×27, `CHK-APB-ADDR` ×27 | BUG-004 |
| `br_unaligned_test` | `CHK-RDATA` ×9 (wrong register returned for an unaligned address) | BUG-005 |
| `br_random_test` | `A_PADDR_ALIGNED` ×266, `A_RESP_ORDER` ×159, `A_APB_NEEDS_REQ` ×88, `CHK-APB-ADDR` ×69, `A_PADDR_MAP` ×66, `A_ACCEPT_IDLE` ×60, `CHK-ACCEPT-BUSY` ×21, `A_RST_ASYNC` ×16, `A_WRITE_FIRST` ×14, `CHK-WRITE-FIRST` ×14, `A_APB_XFER_COUNT` ×12, `A_PWRITE_MAP` ×4 | BUG-001…004 |

The other TS-06 / TS-07 family tests (`br_timeout_*`, `br_ordering_order_test`, `br_ordering_bp_test`) fail only on the two every-test signatures above.

Each bug report in `dut_bugs/` gives the spec reference, the RTL line, the command and the expected vs actual values.

### Mutation testing (`bash scripts/mutate.sh`)

Each mutant is one edit applied to a copy of `dut_bugs/fixed_rtl`. "Killed" means at least one test failed.

| Mutant | Fault | Result | First failing test (check) |
|---|---|---|---|
| M01 | BUG-001 back: READY high during reset | **killed** | br_smoke_test (A_RST_OUTPUTS) |
| M02 | BUG-002 back: synchronous reset of the FSM | **killed** | br_reset_test (A_RST_ASYNC) |
| M03 | BUG-003 back: ARREADY ignores pending AW/W | **killed** | br_smoke_test (A_READY_PREASSERT) |
| M04 | BUG-004 back: PADDR keeps low bits | **killed** | br_error_test (A_PADDR_MAP) |
| M05 | BUG-005 back: unaligned register decode | **killed** | br_unaligned_test ([CHK-RDATA]) |
| M06 | RMW merge keeps the wrong byte lanes | **killed** | br_smoke_test (A_PWDATA_MAP) |
| M07 | partial write sent as a full write (no RMW) | **killed** | br_smoke_test (A_PWDATA_MAP) |
| M08 | timeout one cycle late | **killed** | br_error_test (A_ABORT_DEADLINE) |
| M09 | read data bit 0 corrupted | **killed** | br_smoke_test (A_RDATA_MAP) |
| M10 | STATUS code for timeout wrong | **killed** | br_error_test ([CHK-RDATA]) |
| M11 | CTRL.ENABLE resets to 0 | **killed** | br_smoke_test ([CHK-RDATA]) |
| M12 | B response dropped without BREADY | **killed** | br_csr_test (A_BVALID_HOLD) |
| M13 | read ignores APB wait states | **killed** | br_smoke_test (A_RESP_MAP) |
| M14 | ERR_ADDR wrong on read errors | **killed** | br_error_test ([CHK-RDATA]) |
| M15 | timeout active with TO_EN = 0 | **killed** | br_timeout_off_test (A_ABORT_ONLY_ON_TIMEOUT) |
| M16 | BUG-003 write side back: AW/W accepted while a read is captured | **killed** | br_ordering_race_test (A_ACCEPT_IDLE) |
| M17 | AWREADY waits for AWVALID (no READY pre-assertion in IDLE) | **killed** | br_smoke_test (A_READY_PREASSERT) |
| M18 | WREADY dropped once AW is captured alone (partial acceptance) | **killed** | br_csr_test (A_PARTIAL_READY) |
| M19 | RMW write-back issued after a failed read leg | **killed** | br_strobe_test (A_APB_XFER_COUNT) |
| M20 | timeout never fires (missing abort) | **killed** | br_error_test (A_ABORT_DEADLINE) |
| M21 | PADDR not 0 while idle or in reset | **killed** | br_smoke_test (A_RST_OUTPUTS) |

**Score: 21 / 21 killed** (`bash scripts/mutate.sh`, Verilator 5.049, `results/evidence/mutation.txt`; first failing check per mutant as printed by the script). With v6's mapping assertions (`A_PWDATA_MAP`, `A_RDATA_MAP`, `A_PADDR_MAP`, `A_RESP_MAP`) and the deadline / latency assertions, most data-path mutants now fail an assertion before the scoreboard reports; `SB_ONLY=1 bash scripts/mutate.sh` (assertions compiled silent with `+define+BR_SVA_MUTE`, `results/evidence/mutation_sb_only.txt`) shows what the scoreboard catches on its own: **17 / 21**, every data-path, response, error-record, timeout and ordering mutant (M03-M16, M19, M20) with a `[CHK-*]` check, plus M01 (BUG-001), whose READY-in-reset lets a request through that `br_ordering_busy_test` then flags as `CHK-ACCEPT-BUSY`. The four it does not kill are pin-level timing properties that only the assertions check by design, because the scoreboard works on transactions: asynchronous reset (M02, BUG-002), READY pre-assertion in IDLE (M17), READY during partial acceptance (M18) and PADDR's idle value (M21). Each of the four is killed by its assertion in the full run above. M17-M21 were added with the READY pre-assertion, partial-acceptance, transfer-count, abort-deadline and APB reset-value assertions; each is killed first by the assertion written for it, which shows the new checks are not vacuous. M15 survived an earlier run: with TO_EN = 0 the counter does not advance, so a counter that ignores TO_EN only aborts when TO_CYCLES = 0, which TS-06 did not exercise. TS-06 now runs TO_EN = 0 with TO_CYCLES = 0, `br_to_off_cg` covers the case, and M15 is killed by `br_timeout_off_test` (A_ABORT_ONLY_ON_TIMEOUT).


## What is not verified locally / known limitations

- **Cross-bin exclusions:** Verilator 5.049 ignores explicit cross-bin selects (`binsof ... intersect`) with a COVERIGN warning and records those cells as ordinary bins, so the simulator's own covergroup percentage would include cells marked `ignore_bins`/`illegal_bins`; the bench therefore does not print it, and `scripts/run.sh` appends each run's goal-only percentage per covergroup (`FCOV-GOAL`, computed from that run's coverage file by `fcov_union.py --run`) and one combined `FCOV <covergroup> samples=<n> pct=<p>` line, failing the run (`FCOV-MISSING`) if a covergroup has no percentage. `cov/fcov_exclusions.txt` mirrors each such declaration (one regular expression per line, naming the declaration and its reason), and `scripts/fcov_union.py` applies it when it merges the per-run coverage files into the bin-level union in `results/evidence/fcov_union.txt`. The script reports any pattern that matches no bin, so the list cannot drift from the model, and it reports any illegal cell a run hit. The coverage source itself is standard IEEE 1800.
- **DW = 64 register layout (AMB-11, interim):** the MAS gives only 32-bit registers at 4-byte offsets. At DW = 64 the bench uses MAS §5 byte addressing: an aligned 64-bit word carries the register at its offset in lanes 0-3 and the register at offset + 4 in lanes 4-7 (CTRL = lanes 4-7 of word 0x000, STATUS of 0x008, ERR_INFO of 0x010). The predictor, the SVA register shadow, the coverage sampling and the sequences (`reg_wr`) follow it and the reference-fixed RTL implements it (`[DV-INTERIM AMB-11]`), so the full suite (DECERR, timeouts, error record) runs at DW = 64 with the same coverage goals as DW = 32 and no DW = 64 exclusions. An author-specified layout would change `reg_read32` / `reg_write32`, the SVA shadow decode and `reg_wr` only. No bug is claimed against the shipped RTL's DW = 64 register behaviour, because the layout is not specified.
- **X/Z checks (TS-11, 4-state):** Verilator is 2-state, so `A_KNOWN`, `A_KNOWN_PAYLOAD` (DUT outputs) and `M_APB_KNOWN` (APB responder) cannot fire in the UVM regression. `bash scripts/run_x4.sh [RTL_DIR]` runs the same rules on Icarus Verilog (4-state, `-g2012`; Icarus does not run concurrent SVA, so `tests/x4/br_x4_tb.sv` states them as procedural checks X4-CTRL / X4-PAYLOAD / X4-DATA sampled every falling edge). The bench drives X on every input the protocols leave undefined (AXI payload while VALID is low; PRDATA / PSLVERR outside the completing ACCESS cycle, PREADY outside ACCESS) through register, APB, RMW, PSLVERR, DECERR, timeout and mid-wait reset traffic. Required verdicts: `clean` PASS on the reference-fixed RTL; two negative controls must FAIL for the named reason: `x_prdata` (X read data in a completing ACCESS: reaches RDATA and, through the RMW merge, PWDATA, so X4-PAYLOAD fires) and `x_ready` (DUT AWREADY forced X, so X4-CTRL fires). On the shipped RTL the clean run fails on BUG-001 (READYs high in reset). CI stage `bridge:x4`, evidence `results/evidence/x4.txt`. The control path cannot produce X by construction (every output gets a default before the FSM case, and an X reset or state takes the `else` branch), which is why the controls inject X rather than withhold reset.
- **Reset-release latency** through the synchronizer is not stated as a cycle count (AMB-02). The upper bound is checked: `A_READY_PREASSERT` requires the IDLE READYs from the 3rd sampled edge after ARESETn rises (`RST_SYNC = 2`, the §4.1 two-flop synchronizer); an earlier release is accepted, since no MAS rule forbids it.
- **64-bit option:** regressed with every test (`tests/dw64.list` = the same 17 tests as `directed.list`, and `dw64_random.list` = the same eight seeded tests as `random.list`), register requirements included, under the AMB-11 interim layout above.
- **SVA register shadow:** `A_WAIT_HOLD`, `A_ABORT_ONLY_ON_TIMEOUT`, `A_ABORT_DEADLINE` and `A_RESP_MAP` rebuild CTRL.TO_EN / CTRL.ENABLE / TIMEOUT.TO_CYCLES from OKAY register writes seen on the AXI pins, per 32-bit sub-word of the data word, so the shadow is exact at both widths and none of these assertions is relaxed or disabled at DW = 64.
- **UVM DPI:** compiled with `UVM_NO_DPI`. `tb_top` reads `+UVM_TESTNAME` itself.
