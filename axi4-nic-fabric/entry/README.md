# AXI4 NIC Fabric (`axi_nic_fabric_top`): UVM verification entry

A self-checking SystemVerilog/UVM environment for the Moores Lab "axi4-nic-fabric" sample, a 6-subordinate × 3-manager AXI4 interconnect (axi_nic_fabric MAS Rev 1.0). It contains:
- six AXI4 initiator agents, one per subordinate port, sized to each port's data width;
- three reactive AXI4 target agents on a shared memory model, with random back-pressure, latency, reordering across IDs, R-beat interleaving across IDs, an exclusive-access monitor (EXOKAY), and SLVERR / per-beat SLVERR / target-DECERR regions;
- a scoreboard written from the address map, the ID rules and AXI A3.4. It checks routing, ID extension, attribute forwarding, byte-exact write and read data on every port (including the up-sized ports 2/3/4), responses, ordering and drain;
- per-port SVA (handshake, X, reset, per-ID response eligibility, RLAST/WLAST framing, burst legality, window, liveness, covers on every channel), Tier-2 checkers bound into the crossbar (round-robin arbiter bound, accept-counter underflow/overflow), nine covergroups and 12 tests.

Document map: `testplan.md` holds requirements, ambiguities, checks, tests, traceability and coverage. `dut_bugs/` holds nine confirmed RTL bug reports (BUG-001..009), one per defect, and `dut_bugs/fixed_rtl/`, a copy of the shipped RTL with only those nine fixes applied (each marked `[FIX BUG-00n]`). The fixed copy serves as the reference that shows the environment passes on correct RTL.

## Contents

| Path | What it is |
|---|---|
| `spec/` | The sample's own specification, copied unchanged from the benchmark bundle (`axi_nic_fabric_MAS.pdf`, `axi_nic_fabric_RM.md`, `axi_nic_fabric_registers.xml`); every MAS § reference in this entry points here |
| `testplan.md` | Requirements (REQ-*), ambiguities (AMB-*), checks (CHK-*/A_*), tests (TS-*), traceability, coverage, failure-mode table |
| `tb/nic_axi_if.sv` | One AXI4 interface at the maximum widths (512-bit data, 18-bit ID); unused upper bits are tied off in `tb_top` |
| `tb/nic_ctl_if.sv` | Clock, synchronous active-high reset, cycle counter |
| `tb/nic_items.sv` | Transaction item (with per-beat data/strobes and scoreboard bookkeeping) and per-handshake observation item |
| `tb/nic_agents.sv` | Initiator driver (independent AW/W/AR threads, reset-aware delays and gaps, W may lead AW, random BREADY/RREADY), target responder (memory, latency, reorder, R interleave, exclusive monitor, error regions), monitor (with stall counts), agents |
| `tb/nic_scoreboard.sv` | Outstanding-transaction tracking per port, manager-side matching, reference memory, all CHK-* checks |
| `tb/nic_pkg.sv` | Configuration constants, address decode `route()`, AXI beat address function `beat_bytes()` |
| `tb/nic_env.sv`, `nic_env_cfg.sv`, `tb_top.sv`, `files.f` | Environment, configuration (back-pressure, latency, test floors), top, filelist |
| `tb/gen_dut_conn.sh`, `tb/nic_dut_conn.svh` | Generator and generated port map from the 9 interfaces to the DUT's flat ports |
| `sva/nic_port_sva.sv` | Per-port AXI4 assertions and covers (instantiated for every port in `tb_top`) |
| `sva/nic_xbar_sva.sv` | Tier-2 checkers bound by module name into every `arbiter` and `axi_crossbar_addr` |
| `cov/nic_coverage.sv` | Route / burst / width / strobe / attribute / response / error / timing covergroups (reset group in `nic_scoreboard.sv`); one `FCOV` line per group in each log |
| `tests/nic_seq_lib.sv`, `tests/nic_tests.sv` | Virtual sequences and tests (TS-01..TS-10, TS-05b) |
| `tests/directed.list`, `tests/random.list` | Regression lists |
| `scripts/build.sh`, `run.sh`, `regress.sh` | Build, single test, regression |
| `dut_bugs/BUG-00*.md` | Bug reports: spec reference, RTL location, reproduction command, expected vs actual |
| `dut_bugs/fixed_rtl/` | Shipped RTL plus the nine fixes (BUG-001..009); `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` |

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

## Results (Verilator 5.049; GitHub Actions run 47997459804, same scripts as locally)

Regression = the 13 directed tests in `tests/directed.list` at seed 1 plus `nic_random_test`, `nic_width_test` and `nic_id_test` at seeds 2–5 (25 runs). Logs: `results/evidence/regress_fixed.txt`, `regress_baseline.txt`.

| RTL | Command | Result |
|---|---|---|
| `dut_bugs/fixed_rtl` (shipped + BUG-001..009 fixes) | `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` | **25 / 25 pass** |
| `../sample/rtl` (shipped) | `bash scripts/regress.sh ../sample/rtl baseline` | **12 / 25 pass, 13 fail** (route, burst, err, stress, bp, reset, excl, ilv, random ×5) |

On the shipped RTL, every failure maps to one of the nine confirmed bugs. The smoke, width, ID and arbitration tests pass on both. `A_R_AFTER_AR` never fires on either RTL.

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

### Functional coverage (bin-level union)

`python3 scripts/fcov_union.py build/fixed` sums every covergroup bin over the 25 fixed-RTL runs (`results/evidence/fcov_union.txt`): **378 / 378 goal bins hit (100 %)**. Illegal and ignore bins are not goals; the 7 cross cells Verilator records as ordinary bins are excluded by `cov/fcov_exclusions.txt`, each with its reason. Per-run `FCOV` lines are in `results/evidence/fcov.txt`.

### Checker efficacy (mutation testing)

`bash scripts/mutate.sh` applies one fault at a time to a copy of `dut_bugs/fixed_rtl` and runs the test list against it (`results/evidence/mutation.txt`): **13 / 13 killed**. M9–M13 each restore one reported bug (BUG-001, 007, 002, 008, 009) on top of the otherwise fixed RTL, so each of those bugs is shown to be caught on its own.

| Mutant | Fault | Killed by | Checks that fired (count) |
|---|---|---|---|
| M1 | AWQOS not forwarded to M0 | `nic_smoke_test` | CHK-ATTR (6) |
| M2 | wrong port field in M0 AWID extension | `nic_smoke_test` | CHK-ROUTE (6), A_B_ID_ELIG (5), SEQ-TIMEOUT (3) |
| M3 | decode-error reads answer SLVERR instead of DECERR | `nic_route_test` | CHK-RESP (4), illegal coverage bin (1) |
| M4 | decode-error writes answer OKAY instead of DECERR | `nic_route_test` | CHK-RESP (1), illegal coverage bin (1) |
| M5 | round robin degraded to fixed priority | `nic_arb_test` | A_ARB_RR_BOUND (163), A_ARB_RR_ORDER (39) |
| M6 | R skid buffer returns the wrong RID after a stall | `nic_route_test` | CHK-RDATA (20), SEQ-TIMEOUT (24), A_RLAST_FRAME (5) |
| M7 | up-sizer merge path ignores WSTRB | `nic_err_test` | CHK-M-WSTRB (19) |
| M8 | up-sizer EXPAND branch inverts AWPROT | `nic_smoke_test` | CHK-ATTR (9) |
| M9 | BUG-001 restored: FIXED write beats step the lane address | `nic_err_test` | CHK-M-WSTRB (32), CHK-WDATA-AMB (17) |
| M10 | BUG-007 restored: WRAP write beats do not wrap at the window boundary | `nic_burst_test` | CHK-M-WSTRB (97), CHK-RDATA (73), CHK-WDATA (33) |
| M11 | BUG-002 restored: FIXED read beats step the lane address | `nic_burst_test` | CHK-RDATA (201) |
| M12 | BUG-008 restored: WRAP read beats do not wrap at the window boundary | `nic_burst_test` | CHK-RDATA (160) |
| M13 | BUG-009 restored: unmapped request not held behind an older same-ID transaction | `nic_err_test` | CHK-DECERR-ORDER (3), CHK-RESP (1), illegal coverage bin (1) |

Twelve of the thirteen are caught by a transaction-level scoreboard check (CHK-*). M5 is an arbitration-fairness fault, which the plan assigns to the arbiter assertions (arbitration order is not predicted cycle by cycle; see the limitations below).

Build: about 5 minutes and 4.9 GB peak with `BUILD_JOBS=1`. Each test runs in 10–60 s.

## What is not verified locally / known limitations

- **Merged bursts on ports 2/3/4** (AMB-01): only address, burst type and sideband are compared at the manager for modifiable full-width INCR bursts. Data is checked byte-exact end to end.
- **Exclusive access** (AMB-03): the scoreboard checks pass-through of the target's EXOKAY/OKAY and the memory effect; it does not re-model reservations.
- **Arbitration order** is not predicted cycle by cycle. The round-robin bound, one-hot grant and grant hold are checked by `nic_arb_sva` on every arbiter instance.
- **Thread counters** of `axi_crossbar_addr` are not bound (only the per-port accept counter).
- **X/Z checks:** Verilator is 2-state.
- **Cross-bin exclusions:** Verilator 5.049 records `binsof`-selected illegal/ignore cross cells as ordinary bins, so the per-run percentages include them. `cov/fcov_exclusions.txt` lists those cells with the reason, and `scripts/fcov_union.py` removes them from the goal set when it merges every run's bins (the shipped `fcov_union.txt` evidence).
