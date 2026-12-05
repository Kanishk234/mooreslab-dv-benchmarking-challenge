# Weighted Round-Robin Arbiter (`weighted_round_robin`) — Verification Test Plan

Source of truth: **WRR-MAS-001 v1.2** (`spec/weighted_round_robin_mas.pdf`), referred to below as "MAS §n".
DUT parameters: N (requestors, power of 2, 4..64, default 32), PRIORITY_W (4), CREDIT_W (8), ID_BITS = log2(N).
Configurations verified: **N=32/PW=4** (defaults, every test) and **N=4/PW=4** (smallest N, a subset of tests).

Trace direction: **REQ → stimulus (TS) → observation (monitor) → check (CHK / SVA) → coverage (COV)**. Paths are relative to `entry/`.

## 1. Requirements

| ID | Requirement | MAS ref |
|---|---|---|
| REQ-GNT-01 | `gnt_w` is one-hot or zero. | §5, §7.2 |
| REQ-GNT-02 | `gnt_id` is the binary index of the set bit of `gnt_w`. | §5, §16.1 |
| REQ-GNT-03 | Only a requestor with `req[i] = 1` **and** `credit[i] > 0` is granted. | §6.3 |
| REQ-GNT-04 | Grant outputs are combinational from the current state and `req`, valid in the same cycle, and never X after reset. | §5 timing, §9.1 stage 0, §4.1 |
| REQ-RR-01 | The scan starts at the round-robin pointer and wraps modulo N. The first eligible requestor wins, and after an acked grant to i the pointer becomes (i+1) mod N. | §6.3, §7.1 |
| REQ-CRD-01 | An acked grant decrements the winner's credit by exactly 1. | §6.2, §4.1, §14.2 |
| REQ-CRD-02 | Credits change only on an acked grant or a refill. An unaccepted grant (ack = 0) leaves credits and pointer unchanged, so the grant is held. | §6.2 "decremented only ... upon ack=1" |
| REQ-CRD-03 | When no requestor is eligible, there is no grant that cycle, and every credit is set to prio + 1 at the edge. The next cycle grants any request (worst-case latency 2). | §6.2, §7.1 step 4, §8.2, §9.2, §12.2 |
| REQ-WGT-01 | A requestor that keeps requesting receives exactly prio + 1 grants per refill period (proportional bandwidth). | §3, §14.2 |
| REQ-WGT-02 | No starvation: a requestor that keeps requesting is granted within a bounded number of arbitration cycles. | §3, §4.1, §14.2 |
| REQ-PRI-01 | `prio_upt` writes `prio` into `prio_reg[prio_id]` at the edge. No other entry changes. | §6.1, §11.1 |
| REQ-PRI-02 | Priority updates may coincide with ack and with a refill without hazard. A refill in the same cycle uses the new value. `prio_id < N`. | §5 timing, §6.1, §11.1, §16.1, §17 C/E |
| REQ-RST-01 | Synchronous active-high reset sets prio = 0, credit = 1, pointer = 0. | §5, §10.2, §10.3 |
| REQ-RST-02 | Reset is **synchronous**: a reset pulse that covers no rising edge has no effect. | §5 "Active-high synchronous reset", §10.2 |
| REQ-ACK-01 | `ack` without a grant has no effect. | §16.2 ("illegal_ack" left to integrators) |

### 1.1 Spec ambiguities and resolutions

| ID | Ambiguity | Resolution |
|---|---|---|
| AMB-01 | The §17 scenario tables mix conventions. Read literally as "ack accepts the grant in the same row", Scenario A row 1 contradicts §6.2. | The tables are read as: inputs sampled at the row's edge, grant shown after that edge. Under this reading A, B, C and E agree with §6.2/§6.3. They are replayed in TS-01. Scenario D depends on an unstated pointer and is not replayed. |
| AMB-02 | §7.1 step 5 says "Always increment pointer after decision", and §14.2 mentions "pointer advancement even during refill". §6.3 defines a pointer move only for a match. | The pointer moves only on an acked grant (§6.3) and is unchanged on a refill. This is checked by WB_PTR_HOLD and the predictor. |
| AMB-03 | §14.2 says "priority = 0 do not get replenished", but §6.2/§7.1/§8.2 refill to prio + 1. | Refill to prio + 1, so prio 0 refills to 1 (stated four times). Covered by cp_prio zero in COV-GNT. |
| AMB-04 | `gnt_id` value when there is no grant is not specified. | Not checked when `gnt_w == 0`. |
| AMB-05 | The RTL comment says `prio_upt` cannot coincide with ack, but MAS §5/§6.1/§17 C explicitly allow it. | MAS wins: TS-05 drives updates with ack. |
| AMB-06 | §4.3 lists four source files. The bundle ships one (`weighted_round_robin.sv`). | Informational only. |

## 2. Environment

| Role | Component | File |
|---|---|---|
| Driver | `wrr_driver`: req and priority sideband 1 ns after the edge; reactive ack responder that reads the settled grant at +4 ns and accepts it (or not, by mode) in the same cycle; sync reset; reset glitches strictly between edges | tb/wrr_agent.sv |
| Monitor | `wrr_monitor`: samples every pin at each rising edge (values settled before the edge) | tb/wrr_agent.sv |
| Predictor | `wrr_predictor`: cycle-accurate credit/pointer/priority model from the MAS | tb/wrr_predictor.sv |
| Scoreboard | `wrr_scoreboard`: per-cycle grant compare, independent fairness and starvation checkers | tb/wrr_scoreboard.sv |
| Port SVA | `wrr_if_sva` | sva/wrr_if_sva.sv |
| White-box SVA | `wrr_wb_sva`, bound into the DUT. It uses the debug-visible state of MAS §8.1 (`credit_r`, `prio_reg`, `pointer_r`). | sva/wrr_wb_sva.sv |
| Coverage | `wrr_cycle_cg`, `wrr_grant_cg`, `wrr_prio_cg` | cov/wrr_coverage.sv |
| Tests | `wrr_*_test` / sequences | tests/ |

## 3. Checks

| Check | Fails when | Where |
|---|---|---|
| CHK-GNT-W | `gnt_w` ≠ model grant in any cycle (wrong winner, missing grant, spurious grant) | wrr_scoreboard.sv |
| CHK-GNT-ID | `gnt_id` ≠ model winner while a grant is shown | wrr_scoreboard.sv |
| CHK-FAIR | A requestor that requested for a whole refill period received a count ≠ prio + 1. Computed from pins and an observed-priority shadow only, not from the model. | wrr_scoreboard.sv |
| CHK-STARVE | A requestor waited more than N·2^PW + N + 4 progressing cycles | wrr_scoreboard.sv |
| CHK-NONVACUOUS | Too few acked grants or fairness rounds checked | wrr_scoreboard.sv |
| A_GNT_ONEHOT / A_GNT_ID / A_GNT_REQ | REQ-GNT-01/02/03 at the ports | sva/wrr_if_sva.sv |
| A_GNT_AFTER_REFILL | A request not granted in the cycle after a no-grant cycle | sva/wrr_if_sva.sv |
| A_HOLD_NO_ACK | Grant changed after a cycle without ack while `req` stayed the same | sva/wrr_if_sva.sv |
| A_RST_STATE | The first grant after reset is not the lowest-numbered requestor | sva/wrr_if_sva.sv |
| A_PRIO_ID_RANGE / A_KNOWN | Out-of-range priority write (environment rule); X on outputs | sva/wrr_if_sva.sv |
| WB_PTR_RANGE / WB_PTR_ADVANCE / WB_PTR_HOLD / WB_RST_PTR | Pointer out of range, wrong advance, moved without an acked grant, not 0 after reset | sva/wrr_wb_sva.sv |
| WB_RST_VALUES / WB_ELIGIBLE / WB_CREDIT_DEC / WB_CREDIT_KEEP / WB_REFILL / WB_PRIO_WRITE / WB_CREDIT_MAX | Per-requestor credit and priority bookkeeping (generate loop over N) | sva/wrr_wb_sva.sv |

Each port and white-box group has antecedent covers (C_*, WC_*).

## 4. Tests

| TS | Test | Stimulus | Min. acked grants / fairness rounds |
|---|---|---|---|
| TS-01 | `wrr_smoke_test` | MAS §17 Scenarios A, B, C, E on requestors 0–3 | 30 / 4 |
| TS-02 | `wrr_weight_sweep_test` | Every priority value 0..15. Four requestors straddling the wrap (N-2, N-1, 0, 1) with four different weights, saturated, always acked, about 3 rounds each | 2000 / 64 |
| TS-03 | `wrr_saturate_test` | All N requesting, random weights, then alternating 0/15 weights, 3000 cycles each | 5000 / 64 |
| TS-04 | `wrr_backpressure_test` | Random request subsets, random ack 10–90 %, held grants, and the granted requestor withdrawing while held | 300 / – |
| TS-05 | `wrr_prio_update_test` | An update every cycle (sparse requests, frequent refills); updates aimed at the winner; an update landing exactly on a refill cycle for every value v, followed by exactly v+1 grants | 1000 / 16 |
| TS-06 | `wrr_reset_test` | Sync resets at random points with requests, forced ack and a priority update in the reset cycle; then 20 reset glitches strictly between edges | 200 / – |
| TS-07 | `wrr_corner_test` | Ack while idle, single requestor at every index, wrap N-1 → 0, all requesting, long idle, held forever without ack | 50 / – |
| TS-08 | `wrr_random_test` (seeded) | Random mix: load 0/1/2–4/random, ack modes, 30 % priority updates, 2 % resets | 1000 / – |
| TS-08b | `wrr_random_glitch_test` (seeded) | TS-08 plus 1 % reset glitches | 1000 / – |

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-GNT-01/02 | all | A_GNT_ONEHOT, A_GNT_ID, CHK-GNT-W/ID | cg_grant.cp_gid |
| REQ-GNT-03 | all | A_GNT_REQ, WB_ELIGIBLE, CHK-GNT-W | cg_grant.cp_credit (`illegal_bins zero`) |
| REQ-GNT-04 | all | CHK-GNT-W (same-cycle compare), A_KNOWN | cg_cycle.cp_event |
| REQ-RR-01 | TS-02, TS-03, TS-07, TS-08 | CHK-GNT-W, WB_PTR_ADVANCE, WB_PTR_RANGE | cg_grant.cp_dist, cp_wrap |
| REQ-CRD-01 | TS-02, TS-03, TS-05 | WB_CREDIT_DEC, CHK-GNT-W, CHK-FAIR | cg_grant.cp_credit (last_credit … max) |
| REQ-CRD-02 | TS-01, TS-04, TS-07 | A_HOLD_NO_ACK, WB_CREDIT_KEEP, WB_PTR_HOLD | cg_cycle.cp_event grant_hold |
| REQ-CRD-03 | TS-01, TS-02, TS-05, TS-08 | A_GNT_AFTER_REFILL, WB_REFILL, CHK-GNT-W | cg_cycle.cp_event refill_req / idle; x_load_event |
| REQ-WGT-01 | TS-02, TS-03, TS-05 | CHK-FAIR | cg_grant.x_prio_credit |
| REQ-WGT-02 | TS-03, TS-08 | CHK-STARVE | cg_cycle.cp_nreq many/all |
| REQ-PRI-01 | TS-01, TS-05 | WB_PRIO_WRITE, CHK-GNT-W (via refill values) | cg_prio.cp_id, cp_value |
| REQ-PRI-02 | TS-01 (C, E), TS-05 | WB_REFILL (same-cycle update), A_PRIO_ID_RANGE | cg_prio.cp_with_ack, x_value_refill; cg_cycle.x_upt_event, cp_upt_win |
| REQ-RST-01 | TS-01, TS-02, TS-06, TS-08 | A_RST_STATE, WB_RST_VALUES, WB_RST_PTR, CHK-GNT-W | cg_cycle.cp_event reset |
| REQ-RST-02 | TS-06, TS-08b | CHK-GNT-W (the model ignores the glitch), A_HOLD_NO_ACK, CHK-FAIR | — (directed) |
| REQ-ACK-01 | TS-06, TS-07, TS-08 | CHK-GNT-W, WB_PTR_HOLD, WB_CREDIT_KEEP | cg_cycle.cp_ack_no_gnt |

## 6. Coverage model

| Group (event) | Content | Why |
|---|---|---|
| `wrr_cycle_cg` (every cycle) | `cp_event` (idle / grant_ack / grant_hold / refill_req / reset), `cp_nreq` (0, 1, 2–3, 4..N/2, …, N), `cp_upt`, `x_upt_event` (update during each kind of cycle), `cp_upt_win`, `cp_ack_no_gnt`, `x_load_event` (with impossible combinations excluded) | Arbiter modes under every load; the update/ack/refill interactions of §5 and §17 |
| `wrr_grant_cg` (each grant) | `cp_gid` (each of N), `cp_dist` (scan distance from the pointer), `cp_wrap`, `cp_credit` (1, 2, 3–15, 16; `illegal_bins zero`), `cp_prio`, `x_prio_credit` | Round-robin rotation and wrap; credit boundaries (last credit, full 16) |
| `wrr_prio_cg` (each update) | `cp_id` (each of N), `cp_value` (each of 2^PW), `cp_with_ack`, `cp_refill`, `x_value_refill` | Every register and value, including a pending value consumed by a refill |

## 7. What could go wrong, and what catches it

| Failure mode | Caught by |
|---|---|
| Credit not decremented / decremented without ack | WB_CREDIT_DEC / WB_CREDIT_KEEP, A_HOLD_NO_ACK, CHK-FAIR, CHK-GNT-W |
| Refill uses the stale priority when an update coincides (`$test$plusargs("bug")` path in the RTL) | WB_REFILL, CHK-GNT-W, CHK-FAIR (TS-05 refill-cycle updates) |
| Pointer not advanced, advanced to the wrong index, or not wrapped | WB_PTR_ADVANCE, CHK-GNT-W, cp_wrap |
| Grant to a zero-credit or non-requesting requestor | WB_ELIGIBLE, A_GNT_REQ |
| Grant stuck or lost after a refill | A_GNT_AFTER_REFILL, CHK-GNT-W |
| Weight not honored (off-by-one prio vs prio+1) | CHK-FAIR, CHK-GNT-W |
| Asynchronous instead of synchronous reset | TS-06 glitches: CHK-GNT-W, WB checks (BUG-001) |
| Wrong reset values | WB_RST_VALUES, A_RST_STATE |
