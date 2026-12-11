# weighted-round-robin-arbiter: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| (pending) | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v1.zip` | — | — | First entry: UVM + port/white-box SVA + coverage, N=32 and N=4; BUG-001 (asynchronous reset). Local: fixed RTL 25/25, shipped 15/25 |
| (pending) | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v2.zip` | — | — | v2: adds `scripts/mutate.sh` and the mutation results (10/10 killed, including BUG-001 restored). Testbench unchanged from v1 |
| 2026-12-05 22:24 CST | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v3.zip` | bd2b5be8-6e7d-4d7c-8773-5f9049d2ec60 | 94.1 | v3 (from v1 scorecard 82.5): first-eligible, no-idle-grant and work-conservation SVA; per-requestor liveness bound; sampled-reset assertions plus live WB_SYNC_RST; reset/hold/wait/refill coverage with observed-grant credit bins and illegal cells; TS-09 worst-case wait; five N configs. Local: fixed 58/58, shipped 10/58 (48 fail, all BUG-001), mutation 11/11. |
| (pending) | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v4.zip` (351,311 B, 39 files) | — | — | v4 from the v3 scorecard (94.1): every finding addressed (bound table, TS-10 4-state, PRIORITY_W 2/5 configs, TS-11 parameter negatives, timing constants checked in tb_top, relaxed A_HOLD_NO_ACK, illegal cp_obs_req bins, hold_to_other bin, output-blind predictor) plus run evidence. Local: fixed RTL 81/81 over 7 configs (TS-09 max_wait = bound in every config), shipped RTL 4/17 at N=32 (all failures BUG-001), mutation 11/11, SVA covers 34/34 |
| 2026-12-07 | b442530 | `dist/weighted-round-robin-arbiter-entry-v5.zip` (364,356 B, 51 entries) | 87352118-830d-4eba-8a88-c5d24766aad7 | 95.6 | v5: hybrid randomised tests, M12 (refill vs same-cycle priority update), mutation table with black-box column. Cloud (GitHub Actions): fixed 116/116 over 9 configs plus TS-10 and negative, TS-11 2/2 rejected, shipped 7/24 at N=32 (all failures BUG-001), mutation 12/12 with 11/12 also caught by scoreboard or illegal bins |
| 2026-12-09 10:58 CST | (see git log) | `dist/weighted-round-robin-arbiter-entry-v6.zip` | 9712acb3-38c2-45ad-b973-9504813afa21 | 94.3 | v6: AMB-09 switch, CHK-PARAM ID_BITS, single driver thread, mon_cb sampling, white-box covergroup |
| 2026-12-09 22:37 CST | (see git log) | `dist/weighted-round-robin-arbiter-entry-v7.zip` | 6cc24409-c9d9-40fc-a41e-042f167a01f5 | 97.6 | v7: pin-derived coverage tracker, wait/hold crosses, three random seeds per config |
| 2026-12-10 10:59 CST | (see git log) | `dist/weighted-round-robin-arbiter-entry-v8.zip` | 1eb8099b-68bb-4432-b38d-01649a99522a | 96.1 | v8: ten-configuration regression, feature model |
| 2026-12-10 22:38 CST | eb04f23 | `dist/weighted-round-robin-arbiter-entry-v9.zip` | 4250568c-287b-4fb3-a7dc-733092ab09fe | 98.0 | v9: formal reset proof, tighter coverage. Pass 1 rated 97.1; re-grade (stale README counts and evidence misread) raised it to 98.0, best on this sample. Findings from both passes drive v10 (ledger: shipped RTL under both spec readings, PW=1/PW=3 configs, multi-N 4-state bench, coverage context from the predictor) |
| (not yet submitted) | 4571812 + packaging commit | `dist/weighted-round-robin-arbiter-entry-v10.zip` (437,689 B) | - | - | v10 for every v9 finding: coverage context from the predictor snapshot (tracker removed), PW=1 and PW=3 configurations with full exclusions, 4-state bench at N = 4, 8, 32, feature model moved to feature_model/, trace cross-check. GitHub Actions run 48737767352 (fixed RTL split into 7 jobs): fixed 219/219, shipped 22/41, mutation 12/12, formal as expected, TS-11 4/4, coverage 100 % in all 12 configurations. |

## Scorecard feedback
(paste rater findings here and map each to a code/test change)

### v5 scorecard (95.6): per-finding ledger for v6
Dimensions: testplan 94.4, drv-mon 94.7, sb-pred 96, SVA 100, FCOV 88, testcases 97.1. Every finding, with what changed and where:

| # | Dim | Sev | Finding | v6 change | Where |
|---|---|---|---|---|---|
| 1 | TP | Major | Pointer/grant hold on an un-acked grant is an unlogged interpretation | AMB-09 row with decision record (MAS §5, §6.2, §6.3, §7.1), override switch `WRR_AMB09_PTR_ON_UNACKED` read by predictor, WB_PTR_HOLD and A_HOLD_NO_ACK; waiver W-02; `amb_switch.sh` proves the switch is live | testplan §1.1, §1.5; tb/wrr_sva_pkg.sv, tb/wrr_predictor.sv, sva/wrr_wb_sva.sv, sva/wrr_if_sva.sv, scripts/amb_switch.sh |
| 2 | TP | Minor | prio_id ≥ N waiver claims CHK-PARAM enforcement that does not exist | CHK-PARAM checks ID_BITS == $clog2(N); TS-11 case `neg_id4` (N=8, ID_BITS=4); waiver text corrected | tb/tb_top.sv, tb/wrr_pkg.sv (`WRR_ID_BITS`), scripts/param_neg.sh, testplan §3.1/§3.2 |
| 3 | TP / TC | Minor | Configuration count 7 vs 9; §1.2 table missing CW rows | "nine" everywhere; §1.2 rows CFG-8-CW5 (119) and CFG-64-PW5-CW16 (2079) | testplan §0, §1.2, §4.1; README |
| 4 | TP | Minor | §14.2 per-requestor refill wording not logged | AMB-03 extended with (b) and a decision record; waiver W-04 | testplan §1.1, §1.5 |
| 5 | TP | Minor | No per-test rationale for directed/random | Method-rationale table, one row per TS | testplan §4 |
| 6 | DM | Major | idle_guard races drive_cycle at edge+ACK_DLY_NS | idle_guard/busy removed; one thread owns every pin, `try_next_item` + explicit `drive_idle()` | tb/wrr_agent.sv |
| 7 | DM | Minor | Monitor samples pins instead of mon_cb | Monitor now samples through `mon_cb` by default. Root cause found: Verilator 5.049 builds clocking-block sampling only when the interface scope refers to the block; `wrr_if` now does, through CHK-MON-CB, which compares every `mon_cb` sample with the pins at the edge. `+define+WRR_MON_PINS` keeps the pin path; TIMING_OK and CHK-MON-RACE kept | tb/wrr_agent.sv, tb/wrr_if.sv, testplan §5, README |
| 8 | SB | Minor | CHK-FAIR ignores the AMB-08 override | start_round gates the new-value weight on `UPT_REFILL_USES_NEW` | tb/wrr_scoreboard.sv |
| 9 | SB | Obs | AMB-02 ruling pending | Spec-owner question table §1.5 (W-01) | testplan §1.5 |
| 10 | SVA | Minor | A_KNOWN requires gnt_id known with no grant | Split: A_KNOWN (gnt_w) + A_KNOWN_ID (gnt_id while gnt_w != 0) + C_NO_GRANT; CHK-GNT-X and X4_KNOWN aligned | sva/wrr_if_sva.sv, tb/wrr_scoreboard.sv, tests/x4state/wrr_x4_tb.sv |
| 11 | SVA | Minor | WB_SYNC_RST is simulation-only and scheduling-dependent | Scheduling assumptions written next to it; formal-friendly WB_SYNC_RST_F (`$global_clock`, `+define+WRR_FORMAL`, not run locally) | sva/wrr_wb_sva.sv |
| 12 | SVA | Minor | No boundary cover for WB_CREDIT_MAX | WC_CREDIT_AT_MAX[i] | sva/wrr_wb_sva.sv |
| 13 | SVA | Note | A_KNOWN* structural on 2-state Verilator | Unchanged: TS-10 on Icarus runs the X4_* equivalents (no 4-state UVM simulator available) | README "Not validated" |
| 14 | FCOV | Minor | Hold-length counter spans a moved held grant | hold_run restarts when obs_id changes (event `hold_moved`) | cov/wrr_coverage.sv |
| 15 | FCOV | Minor | No illegal bin for no-grant with an eligible requestor | `cg_cycle.cp_elig_ungranted` illegal bin `no_grant_while_eligible` (credit_snap) | cov/wrr_coverage.sv |
| 16 | FCOV | Minor | FCOV dump only in report_phase | `dump_fcov()` from tb_top `final` when the report phase did not run | cov/wrr_coverage.sv, tb/tb_top.sv |
| 17 | FCOV | Minor | DUT-internal state only from predictor snapshot | Bound white-box covergroup `cg_wb_state` on pointer_r / credit_r | sva/wrr_wb_sva.sv |
| 18 | TC | Minor | REQ-PERF-01/02 traced one way | Added to TS-01/02/03/05/08 REQ columns | testplan §4 |
| 19 | TC | Minor | Mutation stops at first failing test | `MATRIX=1 scripts/mutate.sh` runs every test on every mutant; matrix in results/evidence | scripts/mutate.sh |
