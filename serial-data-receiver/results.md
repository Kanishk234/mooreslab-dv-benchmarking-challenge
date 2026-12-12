# serial-data-receiver: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| 2026-12-04 22:22 CST | (fill after commit) | `dist/serial-data-receiver-entry-v1.zip` | 01e865bb-d277-4fa7-b194-b367401539d9 | 93.4 | First entry: UVM + SVA + coverage, BUG-001/BUG-002. Local: fixed RTL 17/17, shipped 0/17, mutation 11/11 |
| 2026-12-05 22:23 CST | (fill after commit) | `dist/serial-data-receiver-entry-v2.zip` (53,974 B, 30 files) | 389c94be-e336-4143-95f0-45c202dc809a | 94.6 | v2 from the v1 scorecard (93.4): per-group FCOV dumps incl. cg_fsm, reset width/break×gap crosses, occurrence coverage on cg_out, wait_high exclusion removed; antecedent covers for every WB implication, port-level A_VALID_FRAME_DONE/A_DONE_ONLY_VALID with spec-FSM tracker, %m+values messages, doc template; monitor publishes stop-error frame before reset; SB spacing/reset-flush/accounting checks, predictor report; SVA failures in UVM verdict, CHK-COVER-REQ, TS-08 floor 20; testplan TS columns, AMB owner/status, closure targets, REQ-OUT-03 4-state plan. Local: fixed 17/17, shipped 0/17, mutation 11/11 |
| (pending) | (fill after commit) | `dist/serial-data-receiver-entry-v3.zip` | — | — | v3 from the v2 scorecard (94.6): TS-10 4-state X sign-off on Icarus with M9 negative control, STOP-arc coverage, self-bound checkers, WB_ENC_CONTRACT, CHK-SB-XDATA, explicit TS-08/09 traceability, bundled MAS. Local: fixed 32/32, shipped 0/32, mutation 11/11, SVA covers 27/27 |
| 2026-12-06 22:31 CST | (fill after commit) | `dist/serial-data-receiver-entry-v4.zip` (317,762 B, 44 files) | b810558a-6ff1-4a03-af47-3501cacc1b94 | 98.8 | v4 from the v2 scorecard (94.6) plus review: AMB-01/02/04-07 closed with decision records and an AMB-04 reading switch (`amb_check.sh`); input framer models WAIT_STOP after a parity error; CHK-SB-XDONE; driver idles between items; cp_pe_wait; BUG-002 evidence isolated (M11); run evidence shipped in results/evidence/. Local: fixed 32/32, shipped 0/32, mutation 11/11, SVA covers 27/27, cg_fsm 100% |
| (pending) | (fill after commit) | `dist/serial-data-receiver-entry-v5.zip` (320,715 B, 55 entries) | — | — | v5 from the v4 scorecard (98.8): SVA A4 overlap resolved, FCOV outcome × gap cross and testplan §6 rows for cp_data_valid / cp_stop_arc; mutation table gains a scoreboard-alone column (9/11). Local: fixed 32/32, shipped 0/32, 11/11 killed, 27/27 SVA covers, AMB-04 check as expected. |
| 2026-12-07 | b442530 | `dist/serial-data-receiver-entry-v6.zip` (326,997 B, 55 entries) | 6540f745-476b-42b1-8163-0a67e63dda54 | 98.1 | v6 from the v5 scorecard (97.2): TS-06 redesigned as independent error/control pairs with an exact 13-byte golden check (CHK-SB-GOLDEN), 4-state input check CHK-SB-XIN, A_KNOWN split by `done`, outcome/spacing coverage as point-level bins (cp_prev_gap, cp_break_gap, cp_after_spacing, cp_out_data) because Verilator ignores cross-level ignore bins. Cloud (GitHub Actions): fixed 32/32, shipped 0/32, mutation 11/11 and scoreboard-alone 11/11 (+SB_ONLY), AMB-04 check as expected, TS-10 4-state passed |
| 2026-12-11 00:42 CST | a254ddc | `dist/serial-data-receiver-entry-v12.zip` (375,265 B) | a198ebdf-cdbc-4861-8197-56e9a7942d95 | 99.3 (appeal 98.8; 99.3 stands) | v12 from the v11 scorecard (98.4, appeal 99.0): X hold check on out_byte between done pulses, §16.2 error-flag claim rewritten as proxy-only, README counts from evidence, glitch coverage, seed sweep |
| 2026-12-11 11:00 CST | 32ecd31 | `dist/serial-data-receiver-entry-v13.zip` (389,183 B) | b7b87a5f-d5f4-49a1-ad7c-2c79bbc8e682 | 98.8 (no appeal: findings accurate; 99.4 still best) | v13 for the v12 losses (A23, A28, T7): REQ/test trace cross-check (scripts/check_trace.py), MAS errata ISSUE-001/002 with amb case G, feature model moved to feature_model/, reset-in-done coverage, monitor-side glitch observation. GitHub Actions run 48737767352: fixed 32/32, shipped 0/32, mutation 12/12 (scoreboard alone 12/12), amb A-G as expected, coverage 347/347. |

## Scorecard feedback
(paste rater findings here and map each to a code/test change)

### v4 scorecard (98.8, rank 2/24 overall, 1/6 on the sample)
Dimensions: testplan 100, drv-mon 100, sb-pred 100, SVA 97.4 (A4 = 3: black-box/white-box STOP rule overlap), FCOV 96.8 (F7 = 3: no outcome x gap cross; F13 = 3: cp_data_valid / cp_stop_arc missing from testplan section 6), testcases 100. Every finding (16 Minor/Info) is addressed in v5: WB_STOP_GOOD/BAD narrowed to the state transition, x_outcome_vs_gap, per-cross cell table, cg_reset 12 positions, AMB sign-off record, AMB04-ALT warning, actual-side CHK-SB-ACCOUNT, scoreboard column in mutation, single-writer pins, TS-10 NOT-RUN counted as failure, TS-06 exact count 10, TS-08 floor 55.

### v6 scorecard (98.1): per-finding ledger for v7
Dimensions: testplan 95.7, drv-mon 100, sb-pred 100, SVA 98, FCOV 97.6, testcases 100.

| # | Dim | Sev | Finding | v7 change | Where |
|---|---|---|---|---|---|
| 1 | TP | Major | AMB-05 `out_byte` hold reading unchecked | A_OUT_STABLE under `+AMB05_HOLD`, run by `amb_check.sh` case E; OBS-001 conditional finding; AMB-05 decision record | sva/serial_if_sva.sv, scripts/amb_check.sh, dut_bugs/OBS-001_*.md, testplan §1.2 |
| 2 | TP | Minor | AMB-02 §12.1 throughput reading not a waiver | Waiver W-02 | testplan §1.3 |
| 3 | TP | Minor | Documents name identifiers that do not exist | Renamed to cp_prev_gap / cp_break_gap / cp_after_spacing; `scripts/check_docs.sh` lint (0 missing) | testplan, scripts/check_docs.sh |
| 4 | TP | Minor | Spec-owner sign-off pending | §1.3 waivers W-01..W-05 with rationale, dependent checks, reopen trigger | testplan §1.3 |
| 5 | SB / TC | Minor | regression_summary says 9/11 scoreboard-alone; stale FCOV | Regenerated from the v7 cloud evidence | results/regression_summary.md |
| 6 | DM | Info | X reset in the framer | Framer and monitor treat X/Z reset as reset | tb/serial_agent.sv |
| 7 | SB | Minor | CHK-SB-SPACING role unclear | Documented as secondary diagnostic | tb/serial_scoreboard.sv |
| 8 | SB | Minor | Predictor X handling vs framer | CHK-SB-XIN reset-aware (silent before the first known reset) | tb/serial_predictor.sv |
| 9 | SVA | Minor | No cover for out_byte changing | C_OUT_CHANGED | sva/serial_if_sva.sv |
| 10 | SVA | Minor | SB_ONLY runs could be mistaken for sign-off | UVM warning banner + TEST line tag | tests/serial_tests.sv |
| 11 | FCOV | Minor | Testplan names coverpoints that do not exist | See #3 | testplan §6 |
| 12 | FCOV | Minor | cp_out_data wording implies correctness | Reworded: occurrence only, correctness by CHK-SB-DATA | cov/serial_coverage.sv |
| 13 | FCOV | Minor | cp_data quarter bins overlap named values | Quarters exclude the named values | cov/serial_coverage.sv |
| 14 | TC | Minor | REQ-OUT-03 outside UVM | 4-state UVM paragraph with command (`SER_LATE_RST`) and known gap | testplan §4.1, scripts/build.sh `DEFINES` |
| 15 | TC | Minor | Mutation uses 6 of 9 tests | TESTS = all 9 | scripts/mutate.sh |
| 16 | TC | Minor | TS-08 has no resets | SER_RESET kind in line noise, reset at any bit 0..10 | tests/serial_seq_lib.sv |

| 2026-12-12 00:43 CST | f9dab15 | `dist/serial-data-receiver-entry-v14.zip` (401,470 B) | `c16b1145-0412-4cd2-afec-0a0ce4ee4013` | 98.8 initial; 99.0 after re-grade (appeal: the feature-model mirror the raters called missing is in the archive). Best stays v13/v12 99.4. Losses: A6 (unratified AMB-01/04/05 readings enforced as closed), F3 (coverage module wrote checker state), F7 (WAIT_STOP dwell not attributed to cause), T7 (TS-07 REQ-FRM-01 not in Related_Feature). All fixed in v15 | v14 for the v13 losses (A23 stale §6.1 counts; F4, F12, F3) and every Minor: scripts/check_cov_table.py (cross table and quoted bin totals vs fcov_union), outside_frame glitch bin (12/12), CHK-SB-FRAMING moved into the scoreboard, hold reference never reseeded from the DUT, spacing resync after MISSING/UNEXPECTED, SVA checks the arc before a reset (seen-reset gating), driver skew parameter + GLITCH-WINDOW guard, feature priorities + MAS index (21 sections), per-test evidence record. Cloud run 48835621377: fixed 32/32, shipped 0/32 (expected), FCOV union 348/348, mutation and SB-only as before |
| 2026-12-12 14:35 CST | d0222e8 | `dist/serial-data-receiver-entry-v15.zip` (416,930 B) | `3ab23b08-2525-48a1-a5c0-05102f8c3ce1` | queued. v15: TS-07 split into TS-07/07b/07c, spec-impossible coverage bins made illegal_bins, evidence from CI run 49017093262 (38/38 fixed, 12/12 mutants, 357/357 bins). |
