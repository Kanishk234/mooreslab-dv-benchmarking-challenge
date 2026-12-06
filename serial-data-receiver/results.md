# serial-data-receiver: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| (pending) | (fill after commit) | `dist/serial-data-receiver-entry-v1.zip` | — | — | First entry: UVM + SVA + coverage, BUG-001/BUG-002. Local: fixed RTL 17/17, shipped 0/17, mutation 11/11 |
| 2026-12-05 22:23 CST | (fill after commit) | `dist/serial-data-receiver-entry-v2.zip` (53,974 B, 30 files) | 389c94be-e336-4143-95f0-45c202dc809a | grading | v2 from the v1 scorecard (93.4): per-group FCOV dumps incl. cg_fsm, reset width/break×gap crosses, occurrence coverage on cg_out, wait_high exclusion removed; antecedent covers for every WB implication, port-level A_VALID_FRAME_DONE/A_DONE_ONLY_VALID with spec-FSM tracker, %m+values messages, doc template; monitor publishes stop-error frame before reset; SB spacing/reset-flush/accounting checks, predictor report; SVA failures in UVM verdict, CHK-COVER-REQ, TS-08 floor 20; testplan TS columns, AMB owner/status, closure targets, REQ-OUT-03 4-state plan. Local: fixed 17/17, shipped 0/17, mutation 11/11 |

## Scorecard feedback
(paste rater findings here and map each to a code/test change)
