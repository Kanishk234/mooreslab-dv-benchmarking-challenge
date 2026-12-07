# serial-data-receiver: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| 2026-12-04 22:22 CST | (fill after commit) | `dist/serial-data-receiver-entry-v1.zip` | 01e865bb-d277-4fa7-b194-b367401539d9 | 93.4 | First entry: UVM + SVA + coverage, BUG-001/BUG-002. Local: fixed RTL 17/17, shipped 0/17, mutation 11/11 |
| 2026-12-05 22:23 CST | (fill after commit) | `dist/serial-data-receiver-entry-v2.zip` (53,974 B, 30 files) | 389c94be-e336-4143-95f0-45c202dc809a | 94.6 | v2 from the v1 scorecard (93.4): per-group FCOV dumps incl. cg_fsm, reset width/break×gap crosses, occurrence coverage on cg_out, wait_high exclusion removed; antecedent covers for every WB implication, port-level A_VALID_FRAME_DONE/A_DONE_ONLY_VALID with spec-FSM tracker, %m+values messages, doc template; monitor publishes stop-error frame before reset; SB spacing/reset-flush/accounting checks, predictor report; SVA failures in UVM verdict, CHK-COVER-REQ, TS-08 floor 20; testplan TS columns, AMB owner/status, closure targets, REQ-OUT-03 4-state plan. Local: fixed 17/17, shipped 0/17, mutation 11/11 |
| (pending) | (fill after commit) | `dist/serial-data-receiver-entry-v3.zip` | — | — | v3 from the v2 scorecard (94.6): TS-10 4-state X sign-off on Icarus with M9 negative control, STOP-arc coverage, self-bound checkers, WB_ENC_CONTRACT, CHK-SB-XDATA, explicit TS-08/09 traceability, bundled MAS. Local: fixed 32/32, shipped 0/32, mutation 11/11, SVA covers 27/27 |
| 2026-12-06 22:31 CST | (fill after commit) | `dist/serial-data-receiver-entry-v4.zip` (317,762 B, 44 files) | b810558a-6ff1-4a03-af47-3501cacc1b94 | 98.8 | v4 from the v2 scorecard (94.6) plus review: AMB-01/02/04-07 closed with decision records and an AMB-04 reading switch (`amb_check.sh`); input framer models WAIT_STOP after a parity error; CHK-SB-XDONE; driver idles between items; cp_pe_wait; BUG-002 evidence isolated (M11); run evidence shipped in results/evidence/. Local: fixed 32/32, shipped 0/32, mutation 11/11, SVA covers 27/27, cg_fsm 100% |

## Scorecard feedback
(paste rater findings here and map each to a code/test change)

### v4 scorecard (98.8, rank 2/24 overall, 1/6 on the sample)
Dimensions: testplan 100, drv-mon 100, sb-pred 100, SVA 97.4 (A4 = 3: black-box/white-box STOP rule overlap), FCOV 96.8 (F7 = 3: no outcome x gap cross; F13 = 3: cp_data_valid / cp_stop_arc missing from testplan section 6), testcases 100. Every finding (16 Minor/Info) is addressed in v5: WB_STOP_GOOD/BAD narrowed to the state transition, x_outcome_vs_gap, per-cross cell table, cg_reset 12 positions, AMB sign-off record, AMB04-ALT warning, actual-side CHK-SB-ACCOUNT, scoreboard column in mutation, single-writer pins, TS-10 NOT-RUN counted as failure, TS-06 exact count 10, TS-08 floor 55.
