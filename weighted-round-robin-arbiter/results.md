# weighted-round-robin-arbiter: submission log

| Date | Commit | Archive | Scorecard | Score | Notes |
|---|---|---|---|---|---|
| (pending) | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v1.zip` | — | — | First entry: UVM + port/white-box SVA + coverage, N=32 and N=4; BUG-001 (asynchronous reset). Local: fixed RTL 25/25, shipped 15/25 |
| (pending) | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v2.zip` | — | — | v2: adds `scripts/mutate.sh` and the mutation results (10/10 killed, including BUG-001 restored). Testbench unchanged from v1 |
| 2026-12-05 22:24 CST | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v3.zip` | bd2b5be8-6e7d-4d7c-8773-5f9049d2ec60 | 94.1 | v3 (from v1 scorecard 82.5): first-eligible, no-idle-grant and work-conservation SVA; per-requestor liveness bound; sampled-reset assertions plus live WB_SYNC_RST; reset/hold/wait/refill coverage with observed-grant credit bins and illegal cells; TS-09 worst-case wait; five N configs. Local: fixed 58/58, shipped 10/58 (48 fail, all BUG-001), mutation 11/11. |
| (pending) | (fill after commit) | `dist/weighted-round-robin-arbiter-entry-v4.zip` (351,311 B, 39 files) | — | — | v4 from the v3 scorecard (94.1): every finding addressed (bound table, TS-10 4-state, PRIORITY_W 2/5 configs, TS-11 parameter negatives, timing constants checked in tb_top, relaxed A_HOLD_NO_ACK, illegal cp_obs_req bins, hold_to_other bin, output-blind predictor) plus run evidence. Local: fixed RTL 81/81 over 7 configs (TS-09 max_wait = bound in every config), shipped RTL 4/17 at N=32 (all failures BUG-001), mutation 11/11, SVA covers 34/34 |

## Scorecard feedback
(paste rater findings here and map each to a code/test change)
