# AXI4 NIC Fabric (`axi_nic_fabric_top`): UVM verification entry

**Feature model:** `feature_model/feature_model.json` (machine-readable features → requirements → tests, checks, coverage) and `feature_model/feature_model.md` (the same model as tables), generated from `testplan.md`.

A self-checking SystemVerilog/UVM environment for the Moores Lab "axi4-nic-fabric" sample, a 6-subordinate × 3-manager AXI4 interconnect (axi_nic_fabric MAS Rev 1.0). It contains:
- six AXI4 initiator agents, one per subordinate port, sized to each port's data width;
- three reactive AXI4 target agents on a shared memory model, with random back-pressure, latency, reordering across IDs (or strictly in order), R-beat interleaving across IDs, an exclusive-access monitor (EXOKAY), and SLVERR / per-beat SLVERR / target-DECERR regions, plus an option to return non-zero BID/RID bits above bit 6 (the fabric must route on the low 7 bits);
- a READY-after-VALID mode on every agent-driven READY (MAS §8.1: the fabric must not wait for READY before VALID);
- a scoreboard written from the address map, the ID rules and AXI A3.4. It checks routing, ID extension, attribute forwarding, merged-burst geometry and byte count on ports 2/3/4 (CHK-MERGE), orphan target responses (CHK-MGR-RSP), byte-exact write and read data on every port (including the up-sized ports 2/3/4), the W data forwarded to the manager for every write whatever its response, responses, ordering, reset recovery and drain;
- per-port SVA (handshake, X, reset, per-ID response eligibility, per-ID same-manager read order (A_R_ORDER), and inside the crossbar a manager-attributed response-order check per subordinate interface (A_XB_B_ORDER / A_XB_R_ORDER / A_XB_R_LEN, using the B / R arbiter grant), per-ID exclusive credits, RLAST/WLAST framing, WSTRB byte lanes, burst legality, reserved AxCACHE and exclusive shape at the managers, window, the one-outstanding limit of ports 2/3/4 (MAS §8.3, checked literally: no second request before the previous response handshake), response and acceptance liveness, covers on every channel counted per instance), Tier-2 checkers bound into the crossbar (round-robin order and bound, gated on the arbiter parameters passed by the bind; accept counter and exact thread-count sum; live reset checks), fourteen covergroups and 14 tests. The checkers need no UVM (`$error` plus the UVM-free `nic_sva_cov_pkg`); each failure is also recorded in that package, and the UVM base test reports it as a UVM_ERROR named after the assertion (the bridge is on the environment side, so the checkers stay UVM-free).

Document map: `testplan.md` holds requirements, ambiguities, checks, tests, traceability and coverage. `dut_bugs/` holds eleven confirmed RTL bug reports (BUG-001..011), one per defect, and `dut_bugs/fixed_rtl/`, a copy of the shipped RTL with only those eleven fixes applied (each marked `[FIX BUG-0nn]`). The fixed copy serves as the reference that shows the environment passes on correct RTL.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`axi_nic_fabric_MAS.pdf`, `axi_nic_fabric_RM.md`, `axi_nic_fabric_registers.xml`), plus `axi_nic_fabric_MAS.txt`, a plain-text rendering of the PDF (pdftotext -layout) for text tools; every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities (AMB-*), checks (CHK-*/A_*), tests (TS-*), traceability, coverage, failure-mode table |
| `testplan_trace.json`, **`feature_model/feature_model.json`** (+ **`feature_model/feature_model.md`**; byte-identical mirror in `reports/extract-verification-features-report/moore-report.json` / `.md`), `scripts/gen_trace.py` | Machine-readable feature model generated from `testplan.md`: one record per requirement (feature id, statement, spec reference, tests, checks, coverage) and per test; `scripts/check_docs.sh` fails if it is stale |
| `tb/nic_axi_if.sv` | One AXI4 interface at the maximum widths (512-bit data, 18-bit ID); unused upper bits are tied off in `tb_top` |
| `tb/nic_ctl_if.sv` | Clock, synchronous active-high reset, cycle counter |
| `tb/nic_items.sv` | Transaction item (constraint blocks `c_*` for `randomize() with`, per-beat data/strobes, scoreboard bookkeeping) and per-handshake observation item |
| `tb/nic_agents.sv` | Initiator driver (independent AW/W/AR threads, reset-aware delays and gaps, W may lead AW, random BREADY/RREADY), target responder (memory, latency, reorder, R interleave, exclusive monitor, error regions), monitor (with stall counts), agents |
| `tb/nic_scoreboard.sv` | Outstanding-transaction tracking per port, manager-side matching (B pairing by response class), reference memory, all CHK-* checks, PERF / PERF-PHASE throughput lines and CHK-PERF-FLOOR |
| `tb/nic_pkg.sv` | Configuration constants, address decode `route()`, AXI beat address function `beat_bytes()` |
| `tb/nic_env.sv`, `nic_env_cfg.sv`, `tb_top.sv`, `files.f` | Environment, configuration (back-pressure, latency, test floors), top, filelist |
| `tb/gen_dut_conn.sh`, `tb/nic_dut_conn.svh` | Generator and generated port map from the 9 interfaces to the DUT's flat ports |
| `sva/nic_port_sva.sv` | Per-port AXI4 assertions and covers (parameter `ONE_OUT` on ports 2/3/4) |
| `sva/nic_sva_bind.sv` | Generated by `tb/gen_dut_conn.sh`: `nic_port_sva_attach` (flat port signals to a `nic_axi_if`) and nine `bind axi_nic_fabric_top` statements, one per port, so the Tier-1 checkers attach to the DUT itself, with no testbench and no UVM. The bench uses this bind; `+define+NIC_SVA_INST` (without the bind file) puts them on the TB interfaces instead |
| `sva/nic_sva_defs.svh`, `sva/nic_sva_cov_pkg.sv` | Failure action (`$error`, and the failure recorded in `nic_sva_cov_pkg` for the UVM bridge in `tests/nic_tests.sv`), and the UVM-free cover-hit counters (per label and per instance) |
| `sva/nic_xbar_sva.sv` | Tier-2 checkers bound by module name into every `arbiter` and `axi_crossbar_addr` (incl. its ID-thread counters) |
| `cov/nic_coverage.sv` | Sixteen covergroups in four components: `nic_req_cov` (request route / burst / width / attributes / exclusive shape, per AW / AR handshake), `nic_wdata_cov` (write strobes, per-chunk WSTRB, strobe shape), `nic_coverage` (responses, errors, timing and issue gap, up-sizer merge, manager-side W order, outstanding depth, manager timing; per-test goals) and `nic_rst_cov` (reset); see testplan §6 |
| `tests/nic_seq_lib.sv`, `tests/nic_tests.sv` | Virtual sequences and tests (TS-01..TS-10, TS-05b, TS-05c, TS-07b, TS-07c, TS-07d) |
| `tests/directed.list`, `tests/random.list` | Regression lists |
| `scripts/build.sh`, `run.sh`, `regress.sh` | Build, single test, regression |
| `dut_bugs/BUG-00*.md` | Bug reports: spec reference, RTL location, reproduction command, expected vs actual |
| `dut_bugs/fixed_rtl/` | Shipped RTL plus the eleven fixes (BUG-001..011, each marked `[FIX BUG-0nn]`); `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` |

## Simulator and setup

- **Verilator 5.049** (oss-cad-suite), `--binary --timing --assert --coverage-user`. UVM needs Verilator ≥ 5.036.
- **UVM:** Accellera `uvm-core` 2020.3.1 (IEEE 1800.2-2020), compiled with `+define+UVM_NO_DPI`.
- About 6 GB of free memory for the build (the DUT is large); use `BUILD_JOBS=1`–`3` on small machines.

```bash
export PATH=$HOME/oss-cad-suite/bin:$PATH
export UVM_HOME=/path/to/uvm-core          # git clone -b 2020.3.1 https://github.com/accellera-official/uvm-core
export BUILD_JOBS=2                         # optional
```

## Pointing the testbench at the RTL

The DUT is read, unmodified, from the bundle's own filelist `<RTL_DIR>/rtl.vf`. `RTL_DIR` defaults to `../sample/rtl`:

```bash
bash scripts/regress.sh /path/to/axi4-nic-fabric/rtl baseline
```

`tb_top` instantiates `axi_nic_fabric_top` with its default parameters and connects its flat `s0x_axi_*` / `m0x_axi_*` ports to nine `nic_axi_if` instances through `tb/nic_dut_conn.svh`. If the port names change, regenerate that file with `bash tb/gen_dut_conn.sh`.

## Commands

```bash
bash scripts/build.sh  [RTL_DIR] [TAG]          # -> build/<TAG>/simv
bash scripts/run.sh    TEST [SEED] [TAG]        # one test; log in build/<TAG>/logs/TEST_sSEED.log
bash scripts/regress.sh [RTL_DIR] [TAG]         # directed tests (seed 1) + tests/random.list x SEEDS
SEEDS="2 3 4 5 6" bash scripts/regress.sh
```

A test **passes** only if the simulator exits 0, prints `TEST PASSED`, and logs no `%Error` (SVA failure). `regress.sh` exits non-zero if any test fails. Runs are reproducible for a given TEST + SEED + RTL.

## Results (Verilator 5.049; local run of 2026-12-10, the same scripts CI runs)

Regression = the 14 directed tests in `tests/directed.list` at seed 1 plus `nic_random_test`, `nic_width_test` and `nic_id_test` at seeds 2–5 (26 runs). Logs: `results/evidence/regress_fixed.txt`, `regress_baseline.txt`.

| RTL | Command | Result |
|---|---|---|
| `dut_bugs/fixed_rtl` (shipped + BUG-001..011 fixes) | `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` | **26 / 26 pass** |
| `../sample/rtl` (shipped) | `bash scripts/regress.sh ../sample/rtl baseline` | **0 / 26 pass, 26 fail** (every test; see below) |

On the shipped RTL, every failure maps to one of the eleven confirmed bugs. BUG-011 alone fails the smoke, arbitration, width (×5), ID (×5), outstanding-limit, stress and back-pressure runs: each has a port 2/3/4 initiator that holds BREADY / RREADY, so a second request is accepted while the previous response waits (`A_ONE_WR_OUT`, `A_ONE_RD_OUT`). The route, error, exclusive, reset and random runs fail first on the DECERR bugs (BUG-003/004/009: `A_XB_THR_EQ`, `A_XB_CNT_OVERFLOW`) or the lane bugs (BUG-001/002/007/008: `CHK-M-WSTRB`, `CHK-RDATA`), and `nic_ilv_test` on BUG-005/010 (`CHK-RDATA`, `A_R_ID_ELIG`). `A_R_AFTER_AR` fires only on the shipped RTL, in `nic_ilv_test`, where BUG-005 hands a port R beats it never requested; it never fires on `dut_bugs/fixed_rtl`.

| Bug | Summary | First failing tests (seed 1) | First check to fire |
|---|---|---|---|
| [BUG-001](dut_bugs/BUG-001_write_adapter_fixed_lane_steering.md) | Write up-sizer walks the lane address of a FIXED burst (isolated: mutant M9) | `nic_burst_test`, `nic_reset_test`, `nic_random_test` | CHK-M-WSTRB |
| [BUG-002](dut_bugs/BUG-002_read_adapter_fixed_lane_selection.md) | Read up-sizer walks the lane address of a FIXED burst (isolated: mutant M11) | `nic_stress_test`, `nic_burst_test`, `nic_bp_test` | CHK-RDATA |
| [BUG-003](dut_bugs/BUG-003_decerr_unbalances_accept_counter.md) | DECERR underflows the port accept counter; later mapped requests hang | `nic_err_test` (directed REQ-RT-04 prologue), `nic_route_test`, `nic_excl_test`, `nic_reset_test`, `nic_random_test` | A_XB_CNT_UNDERFLOW (white-box), then SEQ-TIMEOUT / CHK-DRAIN (SB-OUTSTANDING dump) |
| [BUG-004](dut_bugs/BUG-004_decerr_bresp_before_aw_and_wlast.md) | DECERR write response issued before AWREADY and WLAST | `nic_route_test`, `nic_random_test` (all seeds); `nic_err_test` before BUG-003 is fixed | A_B_AFTER_WLAST, CHK-B |
| [BUG-005](dut_bugs/BUG-005_r_mux_uses_unsteered_rvalid.md) | R mux of a subordinate port takes interleaved beats meant for another port | `nic_ilv_test`, `nic_random_test` (seeds with `m_r_ilv`) | CHK-RDATA, A_RLAST_FRAME |
| [BUG-006](dut_bugs/BUG-006_wdrop_not_reset.md) | Decode-error W-drop flag not reset; next write's data swallowed after reset | `nic_reset_test` | A_B_LIVE, SEQ-TIMEOUT |
| [BUG-007](dut_bugs/BUG-007_write_adapter_wrap_not_wrapped.md) | Write up-sizer does not wrap a WRAP burst's lane address at the window boundary (isolated: mutant M10) | `nic_burst_test`, `nic_reset_test`, `nic_random_test` | CHK-M-WSTRB |
| [BUG-008](dut_bugs/BUG-008_read_adapter_wrap_not_wrapped.md) | Read up-sizer does not wrap a WRAP burst's lane address at the window boundary (isolated: mutant M12) | `nic_burst_test` | CHK-RDATA |
| [BUG-009](dut_bugs/BUG-009_decerr_overtakes_same_id_transaction.md) | Fabric DECERR response overtakes an older same-ID transaction still owed by a target | `nic_err_test` | CHK-DECERR-ORDER |
| [BUG-010](dut_bugs/BUG-010_r_arbiter_holds_grant_cross_port_deadlock.md) | Read crossbar holds a target's R grant until RLAST, so targets interleaving beats across subordinate ports deadlock it (isolated: mutant M18) | `nic_ilv_test`, `nic_random_test` (seeds with `m_r_ilv`) | A_MR_LIVE, A_R_LIVE, then SEQ-TIMEOUT / CHK-DRAIN |
| [BUG-011](dut_bugs/BUG-011_adapter_accepts_second_request_before_response_handshake.md) | Width-adapted ports accept a second write (read) while the previous BRESP (last R beat) still waits for READY, against MAS §8.3 "AW held until BRESP, AR held until RLAST" (isolated: mutants M19, M20) | `nic_out_test`, `nic_smoke_test`, `nic_width_test`, `nic_stress_test` (write); `nic_ilv_test` (read) | A_ONE_WR_OUT, A_ONE_RD_OUT |

### Functional coverage (bin-level union)

`python3 scripts/fcov_union.py build/fixed` sums every covergroup bin over the 26 fixed-RTL runs (`results/evidence/fcov_union.txt`): **961 / 961 goal bins hit (100 %)**. Illegal and ignore bins are not goals; the 13 cells Verilator records as ordinary bins are excluded by `cov/fcov_exclusions.txt`, each with its reason. Per-run `FCOV` lines are in `results/evidence/fcov.txt`.

### Checker efficacy (mutation testing)

`bash scripts/sweep.sh` runs `nic_random_test` (TS-09) on 20 further seeds, 6–25, against `dut_bugs/fixed_rtl` (`SWEEP_SEEDS` / `SWEEP_TESTS` override; CI stage `nic:sweep`, evidence `results/evidence/sweep.txt`).

`bash scripts/mutate.sh` applies one fault at a time to a copy of `dut_bugs/fixed_rtl` and runs the test list against it (`results/evidence/mutation.txt`, CI run of 2026-12-11): **22 / 22 killed**. M9–M13 and M18–M20 each restore one reported bug (BUG-001, 007, 002, 008, 009, 010, and BUG-011 write / read) on top of the otherwise fixed RTL, so each of those bugs is shown to be caught on its own. M14–M17 target the single-outstanding up-sizer rule and the reset of the arbiter and ID-thread state; each is killed first by the assertion written for it. M21 restores BUG-006 alone (the W-drop flag of a decode-error write survives reset) and M22 leaves the write up-sizer FSM state uncleared by reset; both are caught by `nic_reset_test`.

| Mutant | Fault | Killed by | Checks that fired (count) |
|---|---|---|---|
| M1 | AWQOS not forwarded to M0 | `nic_smoke_test` | CHK-ATTR (6) |
| M2 | wrong port field in M0 AWID extension | `nic_smoke_test` | A_XB_THR_SUM (183), A_XB_THR_EQ (183) |
| M3 | decode-error reads answer SLVERR instead of DECERR | `nic_route_test` | CHK-RESP (4), illegal coverage bin (1) |
| M4 | decode-error writes answer OKAY instead of DECERR | `nic_route_test` | CHK-RESP (1), illegal coverage bin (1) |
| M5 | round robin degraded to fixed priority | `nic_arb_test` | A_ARB_RR_BOUND (327), A_ARB_RR_ORDER (77) |
| M6 | R skid buffer returns the wrong RID after a stall | `nic_route_test` | CHK-RDATA (48), SEQ-TIMEOUT (24), A_R_ID_ELIG (14) |
| M7 | up-sizer merge path ignores WSTRB | `nic_width_test` | CHK-RDATA (104), CHK-M-WSTRB (38), CHK-WSTRB-KEEP (29) |
| M8 | up-sizer EXPAND branch inverts AWPROT | `nic_smoke_test` | CHK-ATTR (9) |
| M9 | BUG-001 restored: FIXED write beats step the lane address | `nic_err_test` | CHK-M-WSTRB (149), A_WSTRB_LANE_W (58) |
| M10 | BUG-007 restored: WRAP write beats do not wrap at the window boundary | `nic_burst_test` | CHK-M-WSTRB (97), A_WSTRB_LANE_W (91) |
| M11 | BUG-002 restored: FIXED read beats step the lane address | `nic_err_test` | CHK-RDATA (48) |
| M12 | BUG-008 restored: WRAP read beats do not wrap at the window boundary | `nic_burst_test` | CHK-RDATA (159) |
| M13 | BUG-009 restored: unmapped request not held behind an older same-ID transaction | `nic_err_test` | CHK-RDATA (32), A_RLAST_FRAME (27) |
| M14 | up-sizer keeps AWREADY open after an AW (second write accepted while one is outstanding) | `nic_smoke_test` | A_ONE_WR_OUT (12), CHK-WSTRB-KEEP (4) |
| M15 | up-sizer keeps ARREADY open after an AR (second read accepted while one is outstanding) | `nic_smoke_test` | A_ONE_RD_OUT (12), illegal coverage bin (1) |
| M16 | arbiter grant not cleared by reset | `nic_reset_test` | A_ARB_RST (74), A_ARB_VALID (34) |
| M17 | ID-thread counters not cleared by reset | `nic_reset_test` | A_XB_THR_SUM (210), A_XB_THR_EQ (210) |
| M18 | BUG-010 restored: R arbiter holds a manager's grant until acknowledged (cross-port interleave deadlock) | `nic_smoke_test` | A_R_LIVE (219), A_MR_LIVE (109) |
| M19 | BUG-011 restored (write): AWREADY re-opens while the previous BRESP still waits for BREADY | `nic_smoke_test` | A_ONE_WR_OUT (8), illegal coverage bin (1) |
| M20 | BUG-011 restored (read): ARREADY re-opens while the previous read's last beat is still buffered | `nic_smoke_test` | A_ONE_RD_OUT (4), illegal coverage bin (1) |
| M21 | BUG-006 restored: the W-drop flag of a decode-error write survives reset | `nic_reset_test` | A_B_LIVE (284), CHK-M-WSTRB (23) |
| M22 | write up-sizer FSM state not cleared by reset | `nic_reset_test` | A_AW_ACC_LIVE (214), A_W_ACC_LIVE (192) |

Every mutant is killed by a functional check: a scoreboard `CHK-*`, a sequence `SEQ-*` or an `A_*` assertion (counts are as the script prints them; an assertion's count includes its UVM report). M5 is an arbitration-fairness fault, which the plan assigns to the arbiter assertions (arbitration order is not predicted by the scoreboard).

Build: about 5 minutes and 4.9 GB peak with `BUILD_JOBS=1`. Each test runs in 10–60 s.

## What is not verified locally / known limitations

- **Merged bursts on ports 2/3/4** (AMB-01): only address, burst type and sideband are compared at the manager for modifiable full-width INCR bursts. Data is checked byte-exact end to end.
- **Exclusive access** (AMB-03): the scoreboard checks pass-through of the target's EXOKAY/OKAY and the memory effect; it does not re-model reservations.
- **Arbitration order** is not predicted cycle by cycle. The round-robin bound, one-hot grant and grant hold are checked by `nic_arb_sva` on every arbiter instance.
- **S_ACCEPT = 16** is not reachable in this configuration (AMB-13: 2 ID threads × 4 issued per manager = 8); TS-05c reaches the effective limit of 8, and C_XB_CNT_FULL is reported as a waived cover.
- **X/Z checks:** Verilator is 2-state, so the X assertions (WDATA on strobed bytes included) only bite on a 4-state simulator. TS-11 covers this with Icarus: `bash scripts/run_x4.sh dut_bugs/fixed_rtl` (and `bash scripts/run_x4.sh` for the shipped RTL) runs the generated flat bench `tests/x4/nic_x4_tb.sv` in eleven runs (strict, as_shipped, reset_only with every register initializer stripped, the no_reset negative control, and seven TS-12 containment runs: one per subordinate port with the requests the MAS forbids on it, plus a modifiable WRAP write on port 2) and exits non-zero unless every verdict is as expected. On the shipped RTL the containment runs of the direct ports 0/1/5 are expected to fail (an AxSIZE = 7 read drives that port's own RVALID to X; it comes from the shipped `axi_crossbar_rd.v`, which the BUG-005 / BUG-010 fixes change, and is recorded with those bugs). Logs go to `build/x4/<tag>/`; CI stage `nic:x4` stores the output as `results/evidence/x4.txt`.
- **Memory preload:** never-written target memory reads as `init_byte(addr)` (an address hash in `tb/nic_pkg.sv`), which the responders and the reference model share, so reads of untouched bytes are predicted exactly. `+NIC_PRELOAD=<file>` sets chosen bytes (`<hex address> <hex byte> ...` per line, `#` comments; example `tests/preload/example.hex`) and `+NIC_INIT_SEED=<hex>` changes the hash for all other bytes, e.g. `bash scripts/run.sh nic_smoke_test 1 fixed +NIC_PRELOAD=tests/preload/example.hex +NIC_INIT_SEED=a7`.
- **Responder ID noise:** with `m_id_upper_noise = 1` (TS-05, and randomly on or off per seed in TS-09) the responders drive random non-zero BID/RID bits above bit 6, which a correct fabric ignores (RM "ID management": only the low 7 bits route the response). C_RSP_ID_UPPER shows it happened.
- **Cross-bin exclusions:** Verilator 5.049 records `binsof`-selected illegal/ignore cross cells as ordinary bins, so the per-run percentages include them. `cov/fcov_exclusions.txt` lists those cells with the reason, and `scripts/fcov_union.py` removes them from the goal set when it merges every run's bins (the shipped `fcov_union.txt` evidence).
