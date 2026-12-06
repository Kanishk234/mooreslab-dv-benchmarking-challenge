# Weighted Round-Robin Arbiter (`weighted_round_robin`): Verification Test Plan

Source of truth: **WRR-MAS-001 v1.2** (`spec/weighted_round_robin_mas.pdf`), referred to below as "MAS §n".
DUT parameters: N (number of requestors, a power of 2 from 4 to 64, default 32), PRIORITY_W (default 4), CREDIT_W (default 8), and ID_BITS = log2(N).

Trace direction: **REQ → stimulus (TS) → observation (monitor) → check (CHK / SVA) → coverage (COV)**. Paths are relative to `entry/`.

## 0. Configurations

MAS §3 ("4 to 64 requestors") and §15 ("N must be a power of 2") define the legal range. `scripts/regress.sh` builds one executable per configuration, selected with `+define+WRR_N=<n>`. Every bin edge in the coverage model and every bound in the checks derives from N and PRIORITY_W, so the same source serves all five configurations.

| Config | N | PRIORITY_W / CREDIT_W | Build tag | Tests run | Why |
|---|---|---|---|---|---|
| CFG-32 | 32 | 4 / 8 | `<tag>` | full list: directed (seed 1) + random × SEEDS | MAS §15 default |
| CFG-4 | 4 | 4 / 8 | `<tag>_n4` | full list: directed (seed 1) + random × SEEDS | Smallest N. Matches the 4-bit §17 scenario tables. Wrap and "all requesting" are reached quickly. |
| CFG-8 | 8 | 4 / 8 | `<tag>_n8` | full list, seed 1 | Small N where N/4 > 1, so every `cp_dist` bin is distinct |
| CFG-16 | 16 | 4 / 8 | `<tag>_n16` | full list, seed 1 | Mid-range ID_BITS |
| CFG-64 | 64 | 4 / 8 | `<tag>_n64` | full list, seed 1 | Largest N (MAS §12.4). Longest scan and the largest starvation bound. |
| CFG-8-PW2 | 8 | 2 / 8 | `<tag>_n8_pw2` | full list, seed 1 | Narrowest useful weight: CREDIT_MAX = 4, so rounds are short and refills frequent. Bins and bounds re-derive from PRIORITY_W. |
| CFG-8-PW5 | 8 | 5 / 8 | `<tag>_n8_pw5` | full list, seed 1 | Wider weight than the MAS default: CREDIT_MAX = 32 (still < 2^CREDIT_W). |

PRIORITY_W = 4 / CREDIT_W = 8 are the MAS values (§6.1, §6.2, §12.3). CFG-8-PW2 and CFG-8-PW5 vary the weight width through `+define+WRR_PRIORITY_W`, keeping CREDIT_W = 8; the overflow corner (CREDIT_W ≤ PRIORITY_W, refill 2^PW does not fit) is rejected by CHK-PARAM and exercised as a negative case by TS-11. Non-power-of-two N is out of the MAS range and is also rejected by CHK-PARAM (TS-11).

## 1. Requirements

| ID | Requirement | MAS ref |
|---|---|---|
| REQ-GNT-01 | `gnt_w` is one-hot or zero. | §5, §7.2 |
| REQ-GNT-02 | `gnt_id` is the binary index of the set bit of `gnt_w`. | §5, §16.1 |
| REQ-GNT-03 | Only a requestor with `req[i] = 1` **and** `credit[i] > 0` is granted. | §6.3 |
| REQ-GNT-04 | Grant outputs are combinational from the current state and `req`. They are valid in the same cycle and never X/Z after reset. | §5 timing, §4.1 |
| REQ-RR-01 | After an acked grant to i, the pointer becomes (i+1) mod N. | §6.3 |
| REQ-RR-02 | Work conservation: there is no grant-free cycle while any requestor is eligible, and a grant-free cycle happens exactly when none is. | §6.3, §8 REPLENISH, §12.1 |
| REQ-RR-03 | First-eligible selection: the scan starts at the pointer, wraps modulo N, and grants the first requestor with `req && credit > 0`. | §6.3 |
| REQ-CRD-01 | An acked grant decrements the winner's credit by exactly 1. | §6.2, §14.2 |
| REQ-CRD-02 | Credits change only on an acked grant or a refill. An unaccepted grant (ack = 0) leaves credits and pointer unchanged, so the grant is held. | §6.2 "decremented only ... upon ack=1" |
| REQ-CRD-03 | When no requestor is eligible, there is no grant that cycle, and every credit is set to prio + 1 at the edge. The next cycle grants any request (refill latency 2). | §6.2, §12.2, §14.2 |
| REQ-WGT-01 | A requestor that keeps requesting receives exactly prio + 1 grants per refill period (proportional bandwidth). | §3, §14.2 |
| REQ-LIVE-01 | Bounded wait (zero starvation): a requestor that keeps requesting is granted within STARVE_BOUND progressing cycles (§1.2). | §3, §4.1, §14.2 |
| REQ-PRI-01 | `prio_upt` writes `prio` into `prio_reg[prio_id]` at the edge. No other entry changes. | §6.1, §11.1 |
| REQ-PRI-02 | Priority updates may coincide with ack and with a refill without hazard. A refill in the same cycle uses the new value. `prio_id < N`. | §5 timing, §6.1, §16.1, §17 C/E |
| REQ-RST-01 | A synchronous active-high reset sets prio = 0, credit = 1 and pointer = 0. | §5, §10.2, §10.3 |
| REQ-RST-02 | The reset is **synchronous**. A change of `rst` between clock edges changes no state, and a pulse that covers no rising edge has no effect. | §5 "Active-high synchronous reset", §10.2, §18.1 |
| REQ-ACK-01 | `ack` without a grant has no effect beyond the refill that the no-grant cycle performs anyway. | §16.2 ("illegal_ack" is left to integrators) |

### 1.1 Spec ambiguities and resolutions

| ID | Ambiguity | Resolution | Owner | Status |
|---|---|---|---|---|
| AMB-01 | The §17 scenario tables mix conventions. Read literally as "ack accepts the grant in the same row", Scenario A row 1 contradicts §6.2. Scenario D's cycle 0 needs an unstated pointer of 1. Its rows 1–3 grant #0 while #1 still has credit, which contradicts §6.3. | The tables are read as: inputs sampled at the row's edge, grant shown after that edge. Under this reading A, B, C and E agree with §6.2/§6.3 and are replayed in TS-01. Scenario D is replayed in TS-01 with the pointer established at 1 by one accepted grant to #0. Cycle 0 (#1 wins) is then checked cycle-exact. In place of rows 1–3, the weighted 3 : 9 : 2 split over two full rounds is checked (CHK-FAIR). | Verification (this entry) | Resolved. D replayed with the documented deviation. |
| AMB-02 | §7.1 step 5 says "Always increment pointer after decision", and §14.2 mentions "pointer advancement even during refill". §6.3 defines a pointer move only for a match. | The pointer moves only on an acked grant (§6.3) and is unchanged on a refill. Both readings satisfy REQ-LIVE-01, so the choice does not affect starvation. | Spec owner (MooresLab RTL design team, MAS §1.3) | **Open; implementation choice checked.** WB_PTR_HOLD and the predictor encode "unchanged". The shipped RTL agrees: its `pointer_n = idx+1` on the refill path evaluates to `pointer_r`. If the spec owner chooses "advance on refill", WB_PTR_HOLD and one line of `wrr_predictor` change. |
| AMB-03 | §14.2 says "priority = 0 do not get replenished", but §6.2/§7.1/§8.2 refill to prio + 1. | Refill to prio + 1, so prio 0 refills to 1, as stated four times. | Verification (this entry) | Resolved. Covered by `cg_grant.cp_prio_rel.zero_single`. |
| AMB-04 | The value of `gnt_id` when there is no grant is not specified. | `gnt_id` is not compared when `gnt_w == 0`. A_KNOWN still requires it to be known. | Verification (this entry) | Resolved. |
| AMB-05 | The RTL comment says `prio_upt` cannot coincide with ack, but MAS §5/§6.1/§17 C explicitly allow it. | MAS wins: TS-05 drives updates with ack. | Verification (this entry) | Resolved. |
| AMB-06 | §4.3 lists four source files, but the bundle ships one (`weighted_round_robin.sv`). | Informational only. | Verification (this entry) | Closed. |

### 1.2 Starvation bound (REQ-LIVE-01)

A *progressing* cycle is one in which the arbiter can change state: an acked grant, or a grant-free (refill) cycle. Hold cycles (grant shown, `ack = 0`) are excluded, because the environment may stall the arbiter indefinitely (MAS §6.2: credit is consumed only "upon ack=1"). Take a requestor *i* that holds `req[i]` high:

1. **If *i* has credit,** every grant to some *j ≠ i* goes to the first eligible requestor from the pointer, so *j* lies before *i* in scan order. The new pointer *j+1* is therefore still at or before *i*. *i* is granted within **N − 1** grants (MAS §6.3, §14.2 "no starvation due to pointer advancement").
2. **If *i* has no credit,** it is not eligible. No refill can happen while another requestor is eligible (MAS §6.2 "replenished when no eligible requestor is found"). The other N − 1 requestors can spend at most their current credits. Each holds at most 2^PRIORITY_W credits, the largest refill value prio_max + 1 (MAS §6.2, §14.2). Credits only change at refills, which cannot happen here, so priority updates during the wait cannot add any. That is at most **(N − 1) · 2^PW** grants.
3. Then comes **one** refill cycle (MAS §12.2, "credit refill: 2" cycles of latency). After it, *i* has credit ≥ 1 and case 1 applies.

**STARVE_BOUND = (N − 1) · 2^PW + 1 + (N − 1)** progressing cycles. This is `wrr_pkg::STARVE_BOUND`, also used in `wrr_if_sva`.

Derived constants per regressed configuration (`wrr_pkg.sv`: CREDIT_MAX = 2^PW, STARVE_BOUND = (N − 1)·CREDIT_MAX + 1 + (N − 1); TS-09 target = (N − 1)·CREDIT_MAX + 1):

| N | PRIORITY_W | CREDIT_MAX | STARVE_BOUND (A_LIVE, CHK-STARVE, `cg_wait.starved`) | TS-09 exact worst wait (CHK-WORST-WAIT) |
|---|---|---|---|---|
| 4 | 4 | 16 | 52 | 49 |
| 8 | 4 | 16 | 120 | 113 |
| 16 | 4 | 16 | 256 | 241 |
| 32 | 4 | 16 | 528 | 497 |
| 64 | 4 | 16 | 1072 | 1009 |
| 8 | 2 | 4 | 36 | 29 |
| 8 | 5 | 32 | 232 | 225 |

TS-09 measured 49 at N = 4 (target 49, bound 52). A_LIVE (per requestor, generate loop), CHK-STARVE (scoreboard, pins only) and the `cg_wait` illegal bin `starved` all enforce it.

TS-09 constructs the worst case that the RTL's pointer rule can reach: (N − 1) · 2^PW + 1. This is the bound less the N − 1 term, because the requestor that was skipped is the one the pointer reaches first after the refill. CHK-WORST-WAIT requires the observed maximum to equal exactly that value, so the test cannot pass vacuously.

### 1.3 Reset-glitch semantics (REQ-RST-02)

The driver produces a 2 ns pulse at +4..+6 ns within a 10 ns cycle. It never covers a rising edge. The pulse ends by restoring the commanded `rst` level, and it is skipped when a real reset is commanded in that cycle, so a glitch can never cancel a commanded reset. `wrr_if` detects the pulse at pin level (`rst_seen_hi`). The monitor reports it as `wrr_cycle_item.rst_glitch` for coverage (`cg_reset.cp_kind.glitch`). Three mechanisms check it:
- **WB_SYNC_RST**: on every `rst` change away from a clock edge, the state 1 ps later must equal the state at the change. This is live during reset.
- **CHK-GNT-W**: the predictor ignores glitches, so any state disturbance shows as a wrong grant later.
- **A_HOLD_NO_ACK** and **CHK-FAIR**: these catch lost credits.

### 1.4 X/Z plan (REQ-GNT-04)

| Item | Check | Where |
|---|---|---|
| Grant outputs out of reset | A_KNOWN (SVA), CHK-GNT-X (scoreboard). The monitor copies the pins into 4-state `logic` fields so that X is not lost. | sva/wrr_if_sva.sv, tb/wrr_scoreboard.sv |
| Inputs out of reset | A_KNOWN_IN (`req`, `ack`, `prio_upt`), A_KNOWN_UPT (`prio_id`, `prio` while `prio_upt`) | sva/wrr_if_sva.sv |
| `rst` itself, always | A_KNOWN_RST | sva/wrr_if_sva.sv |
| X injection (4-state, executed) | TS-10 on Icarus Verilog 12 (`scripts/run_x4.sh`): inputs X during reset (allowed), then X4_KNOWN / X4_STATE_KNOWN / X4_RST_STATE / X4_GRANT out of reset; `rst` X mid-run, then recovery. Fixed RTL passes; the negative control (pointer reset removed) is caught; the shipped RTL fails X4_PRE_X because its asynchronous reset (BUG-001) clears the state at time 0, before any clock edge. Not covered by TS-10: X on `req[i]` out of reset (an environment violation, flagged by A_KNOWN_IN on a 4-state simulator running the UVM flow). Earlier plan text: drive `req`/`ack`/`prio_*` to X during reset (allowed) and check no failure. Then drive `req[i]=X` out of reset and expect A_KNOWN_IN, plus A_KNOWN/CHK-GNT-X if X reaches the outputs. Release `rst` with `credit_r` forced to X and expect A_KNOWN. | TS-10 (not implemented; see README limitations) |

Verilator is a 2-state simulator, so X cannot be represented. The X checks above are present and wired, but they cannot fire locally. The reset-value checks (WB_RST_VALUES, WB_RST_PTR, A_RST_STATE) carry the "known after reset" requirement on the local tool.

## 2. Environment

| Role | Component | File |
|---|---|---|
| Driver | `wrr_driver`: drives `req` and the priority sideband 1 ns after the edge. A reactive ack responder reads the settled grant at +4 ns and accepts it (or not, by mode) in the same cycle. Also drives the sync reset and reset glitches strictly between edges, restoring the commanded `rst` afterwards. | tb/wrr_agent.sv |
| Monitor | `wrr_monitor`: samples every pin at each rising edge (values settled before the edge), with 4-state grant fields, plus the pin-level glitch flag | tb/wrr_agent.sv, tb/wrr_if.sv |
| Predictor | `wrr_predictor`: cycle-accurate credit/pointer/priority model written from the MAS (CREDIT_W from the package). Also publishes the model state of the *observed* winner for coverage. | tb/wrr_predictor.sv |
| Scoreboard | `wrr_scoreboard`: per-cycle grant compare, X check, independent fairness and starvation checkers, worst-case wait measurement | tb/wrr_scoreboard.sv |
| Port SVA | `wrr_if_sva` (instantiated in `tb_top`) | sva/wrr_if_sva.sv |
| White-box SVA | `wrr_wb_sva`, bound into the DUT. It uses the debug-visible state of MAS §14.1/§18.3 (`credit_r`, `prio_reg`, `pointer_r`). | sva/wrr_wb_sva.sv |
| Coverage | `wrr_cycle_cg`, `wrr_grant_cg`, `wrr_prio_cg`, `wrr_reset_cg`, `wrr_hold_cg`, `wrr_wait_cg`, `wrr_refill_cg` | cov/wrr_coverage.sv |
| Tests | `wrr_*_test` / sequences | tests/ |

## 3. Checks

### 3.1 Scoreboard (transaction level)

| Check | Fails when | Where |
|---|---|---|
| CHK-GNT-X | `gnt_w`/`gnt_id` carry X/Z out of reset | wrr_scoreboard.sv |
| CHK-PARAM | N not a power of two in 4..64, or CREDIT_W too narrow for the largest refill 2^PRIORITY_W (time-0 fatal) | tb_top.sv; TS-11 |
| CHK-GNT-W | `gnt_w` ≠ model grant in any cycle (wrong winner, missing grant, spurious grant) | wrr_scoreboard.sv |
| CHK-GNT-ID | `gnt_id` ≠ model winner while a grant is shown | wrr_scoreboard.sv |
| CHK-FAIR | A requestor that requested for a whole refill period received a count ≠ prio + 1. Computed from the pins and an observed-priority shadow only, not from the model. | wrr_scoreboard.sv |
| CHK-STARVE | A requestor waited STARVE_BOUND + 1 progressing cycles (§1.2) | wrr_scoreboard.sv |
| CHK-WORST-WAIT | (TS-09) the longest observed wait ≠ the constructed worst case (N − 1)·2^PW + 1 | wrr_scoreboard.sv |
| CHK-NONVACUOUS | Too few acked grants or fairness rounds were checked | wrr_scoreboard.sv |

### 3.2 Assertions

No property uses `disable iff (rst)`. Next-state properties put the **sampled** `!rst` in their antecedent, so a cycle followed by a reset is still checked. WB_SYNC_RST and WB_RST_* stay live during reset. Messages print `%m` and `$sampled` values.

| Assertion | Requirement | Fails when | Paired cover(s) |
|---|---|---|---|
| A_GNT_ONEHOT | REQ-GNT-01 | more than one grant | C_GRANT, C_MULTI_REQ |
| A_GNT_ID | REQ-GNT-02 | `gnt_w[gnt_id] == 0` while granting | C_GRANT |
| A_GNT_REQ | REQ-GNT-03 | grant to a non-requestor | C_GNT_PARTIAL |
| A_WORK_CONSERVE | REQ-RR-02 | no grant although a requestor that provably has credit (pin-level `credit_known`) is requesting | C_WORK_CONSERVE, C_NO_KNOWN_CRED |
| A_GNT_AFTER_REFILL | REQ-CRD-03 | a request not granted in the cycle after a no-grant cycle | C_AFTER_REFILL, C_REFILL_REQ |
| A_HOLD_NO_ACK | REQ-CRD-02 | the grant changed after a cycle without ack while `req` stayed the same | C_HOLD, C_HOLD_RST |
| A_RST_STATE | REQ-RST-01 | the first grant after reset is not the lowest-numbered requestor | C_RST_RELEASE, C_RST_UNDER_LOAD |
| A_LIVE[i] | REQ-LIVE-01 | requestor i waited more than STARVE_BOUND progressing cycles | C_LIVE_WAITED[i], C_GNT_IDX[i] |
| A_KNOWN / A_KNOWN_IN / A_KNOWN_UPT / A_KNOWN_RST | REQ-GNT-04 | X/Z on outputs or inputs (§1.4) | C_GRANT, C_UPT_KNOWN |
| A_PRIO_ID_RANGE | REQ-PRI-02 | out-of-range priority write. Generated only when N ≠ 2^ID_BITS; otherwise it cannot fail and is replaced by C_PRIO_ID_MAX. | C_PRIO_ID_MAX |
| WB_FIRST_ELIGIBLE | REQ-RR-03, REQ-GNT-03 | the grant ≠ the first `req && credit != 0` at or after `pointer_r` | WC_FIRST_ELIG_SCAN, WC_FIRST_ELIG_WRAP, WC_SKIPPED[i] |
| WB_NO_GRANT_IDLE | REQ-RR-02 | a grant-free cycle while some requestor is eligible | WC_NO_ELIG_REQ, WC_REFILL_IDLE |
| WB_PTR_ADVANCE | REQ-RR-01 | the pointer ≠ winner + 1 after an acked grant | WC_GNT_ACK[i], WC_PTR_WRAP |
| WB_PTR_HOLD | REQ-CRD-02, AMB-02 | the pointer moved without an acked grant | WC_GNT_HOLD[i], WC_NO_ELIG_REQ |
| WB_PTR_RANGE | MAS §16.1 | `pointer_r ≥ N`. Generated only when N ≠ 2^ID_BITS; otherwise replaced by WC_PTR_MAX. | WC_PTR_MAX |
| WB_RST_PTR / WB_RST_VALUES[i] | REQ-RST-01 | pointer, priority or credit not at its reset value after a sampled reset | WC_RST_PTR_BUSY, WC_RST_BUSY[i] |
| WB_SYNC_RST | REQ-RST-02 | state changed within 1 ps of a mid-cycle `rst` change (asynchronous reset or glitch sensitivity) | WC_RST_MIDCYCLE |
| WB_ELIGIBLE[i] | REQ-GNT-03 | granted with zero credit | WC_GNT_ACK[i] |
| WB_CREDIT_DEC[i] | REQ-CRD-01 | an acked grant did not consume exactly one credit | WC_GNT_ACK[i], WC_LAST_CRED[i] |
| WB_CREDIT_KEEP[i] | REQ-CRD-02 | credit changed for a requestor that was not the acked winner, outside a refill | WC_GNT_HOLD[i] |
| WB_REFILL[i] | REQ-CRD-03, REQ-PRI-02 | the refill value ≠ prio + 1 (using a same-cycle update) | WC_REFILL_UPT[i], WC_NO_ELIG_REQ |
| WB_PRIO_WRITE[i] | REQ-PRI-01 | an update landed in the wrong entry, or an entry changed without an update | WC_PRIO_UPT[i] |
| WB_CREDIT_MAX[i] | MAS §15 | credit > 2^PW | WC_LAST_CRED[i] |

## 4. Tests

Every test passes only if all of the following hold: the simulator exits 0; no UVM_ERROR or UVM_FATAL occurs; no SVA fails (each failure also increments `wrr_pkg::n_sva_fail`, which `wrr_base_test` adds to the verdict); the non-vacuity floors are met (CHK-NONVACUOUS); and every named coverage event in the test's required list was reached (CHK-COVER, `wrr_coverage::hit`). The Pass column lists the test-specific part of that criterion. Each test also prints its stimulus in Verilator's own seed-reproducible form.

| TS | Test | Type | Priority | Spec | REQ | Stimulus | Checks | Coverage (CHK-COVER required events) | Pass (floors) |
|---|---|---|---|---|---|---|---|---|---|
| TS-01 | `wrr_smoke_test` | Smoke (directed) | P1 | §17 A–E | GNT-01..04, RR-02, CRD-02..03, WGT-01, PRI-01..02, RST-01 | MAS §17 Scenarios A, B, C, D (pointer established; see AMB-01) and E on requestors 0–3 | CHK-GNT-W/ID, CHK-FAIR, A_HOLD_NO_ACK, WB_REFILL | hold, refill_req, upt_with_ack, upt_hold, reset_to_grant | ≥60 grants, ≥5 fairness rounds |
| TS-02 | `wrr_weight_sweep_test` | Directed | P1 | §6.2, §14.2 | GNT-01..04, RR-01..03, CRD-01, CRD-03, WGT-01, RST-01 | Every priority value 0..15. Four requestors straddle the wrap (N-2, N-1, 0, 1) with four different weights, saturated, about 3 rounds each. | CHK-FAIR, WB_CREDIT_DEC, WB_FIRST_ELIGIBLE | wrap, prio_zero_grant, prio_max_grant, refill_req | ≥2000 grants, ≥64 rounds |
| TS-03 | `wrr_saturate_test` | Directed + random | P1 | §3, §14.2 | GNT-01..04, RR-01..03, CRD-01, WGT-01, LIVE-01 | All N requesting with random weights, then alternating 0/15 weights | CHK-FAIR, CHK-STARVE, A_LIVE | all_req_grant, prio_max_grant, prio_zero_grant | ≥5000 grants, ≥64 rounds |
| TS-04 | `wrr_backpressure_test` | Directed + random | P1 | §6.2 | GNT-01..04, RR-02..03, CRD-02 | Random subsets with random ack (10–90 %). Then held grants where the **requestor actually granted** (read from `gnt_w`) withdraws, the grant moves, and the grantee returns with its credit intact. | A_HOLD_NO_ACK, WB_CREDIT_KEEP, WB_PTR_HOLD, CHK-GNT-W | hold, long_hold, hold_to_other | ≥300 grants |
| TS-05 | `wrr_prio_update_test` | Directed + random | P1 | §5, §6.1, §17 C/E | GNT-01..04, RR-02, CRD-01, CRD-03, WGT-01, PRI-01..02 | An update every cycle. Updates aimed at the winner. An update on a refill cycle for every value v, then exactly v+1 grants. | WB_REFILL, WB_PRIO_WRITE, CHK-FAIR | upt_refill, upt_hits_winner, upt_with_ack | ≥1000 grants, ≥16 rounds |
| TS-06 | `wrr_reset_test` | Directed + random | P1 | §5, §10.2, §10.3 | GNT-01..04, RR-02, RST-01..02 | Resets at random points with requests, forced ack and an update. Reset in each context, single- and multi-cycle. A glitch in each context, plus 20 more. | A_RST_STATE, WB_RST_*, WB_SYNC_RST, CHK-GNT-W | rst_ctx_idle / grant_ack / grant_hold / refill, rst_multi, glitch, upt_during_reset, reset_to_grant | ≥200 grants |
| TS-07 | `wrr_corner_test` | Directed | P2 | §16.2, §6.3 | GNT-01..04, RR-01..02, CRD-02..03, ACK-01 | Ack while idle; single requestor at every index; wrap N-1 → 0; all requesting; long idle; held forever. Each load class held, accepted until refill, then reset. | CHK-GNT-W, WB_PTR_HOLD, WB_CREDIT_KEEP, A_GNT_AFTER_REFILL | ack_no_gnt, wrap, all_req_grant, idle, long_hold | ≥50 grants |
| TS-08 | `wrr_random_test` | Random (seeded) | P2 | §5, §6.1–§6.3, §10.2, §14.2, §16.2 | GNT-01..04, RR-01..03, CRD-01..03, WGT-01, LIVE-01, PRI-01..02, RST-01, ACK-01 | Random mix: load 0/1/2–4/random, ack modes, 30 % updates, 2 % resets | CHK-GNT-W/ID, CHK-FAIR, CHK-STARVE, every A_* (sva/wrr_if_sva.sv) and WB_* (sva/wrr_wb_sva.sv) assertion | hold, refill_req, reset, upt_with_ack | ≥1000 grants |
| TS-08b | `wrr_random_glitch_test` | Random (seeded) | P2 | §10.2 | RST-02 plus every TS-08 REQ | TS-08 plus 1 % reset glitches | WB_SYNC_RST, CHK-GNT-W | TS-08 events + glitch | ≥1000 grants |
| TS-09 | `wrr_worst_wait_test` | Directed | P1 | §4.1, §6.2, §6.3, §14.2 | GNT-01..04, RR-02..03, LIVE-01 | All weights at maximum. #0 spends its credits alone, then all N request. Repeated with random 0–2-cycle stalls. | CHK-WORST-WAIT (exact), CHK-STARVE, A_LIVE, WB_FIRST_ELIGIBLE | worst_wait, hold | longest wait == (N−1)·2^PW+1; ≥2·(N−1)·2^PW grants |
| TS-10 | `scripts/run_x4.sh` (Icarus Verilog 12, 4-state) | Sign-off (directed) | P1 | §5 timing, §6.2, §6.3, §10.2, §10.3 | GNT-01, GNT-02, GNT-04, RR-01, CRD-02, CRD-03, PRI-01, RST-01 | `tests/x4state/wrr_x4_tb.sv`, N=4. Phase 1: power-up straight into a 2-cycle reset with `req`/`ack`/`prio_upt` X. Then all four requesting: grants 0,1, a 2-cycle hold, 2,3, a refill with an update prio[2]=2, then 0,1,2,3,2,2, refill, 3. Phase 2: `rst` X for 5 cycles mid-run, then a real reset and the same round. | X4_KNOWN (= A_KNOWN), X4_STATE_KNOWN (pointer, credits, weights), X4_RST_STATE (= A_RST_STATE), X4_GRANT (exact sequence) | X4_PRE_X > 0 (state really X before reset) | Zero X4_* failures, 26/26 progressing cycles, `TS10 PASSED`. Negative control `run_x4.sh --negative` (pointer reset removed) must fail. See §1.4 |
| TS-11 | `scripts/param_neg.sh` | Negative (elaboration) | P2 | §3, §6.2, §15 | CFG (parameter legality) | Builds N=12 (not a power of two) and PRIORITY_W=8 with CREDIT_W=8 (refill 256 overflows) | CHK-PARAM (`tb_top.sv`, time 0) | — | Both builds stop with a CHK-PARAM fatal before any stimulus |

Priority: P1 = must pass for sign-off on every configuration; P2 = regression breadth; P3 = needs a tool feature that is not available locally.

### 4.1 Seed budget and closure targets

| Item | Target | How it is measured |
|---|---|---|
| Directed tests (TS-01..07, TS-09) | 100 % pass at seed 1 on all 5 configurations (40 runs per RTL) | `regress.sh` |
| Random tests (TS-08, TS-08b) | 100 % pass over SEEDS = 1 2 3 at N=32 and N=4, and seed 1 at N=8/16/64 (18 runs per RTL). Sign-off budget: `SEEDS="$(seq 1 20)"` at N=32 and N=4 before a release. | `regress.sh` |
| Assertions | 0 failures on `fixed_rtl`; every assertion's paired cover hit in the regression | `%Error` count and `wrr_pkg::n_sva_fail` per log; the `SVA-COVER <label> hits=<n>` lines each test prints, unioned over the regression (README lists any cover never hit) |
| Functional coverage | Every covergroup above 0 samples in every test that targets it. Union of the full regression ≥ 95 % per group on the reference RTL; the remaining bins are explained in the README. CHK-COVER events: 100 % of the required events per test. | `FCOV <group> samples= pct=` lines; CHK-COVER |
| Checker efficacy | 100 % of mutants killed (`mutate.sh`) | `MUTATION SCORE` line |
| Bugs | Every failure on the shipped RTL traced to a documented bug (BUG-001) | README results |

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-GNT-01/02 | TS-01..TS-09 (every test); also TS-10 | A_GNT_ONEHOT, A_GNT_ID, CHK-GNT-W/ID | cg_grant.cp_gid, x_gid_acked |
| REQ-GNT-03 | TS-01..TS-09 (every test) | A_GNT_REQ, WB_ELIGIBLE, WB_FIRST_ELIGIBLE, CHK-GNT-W | cg_grant.cp_credit (`illegal_bins zero`, sampled on the **observed** grant), cp_credit_rel |
| REQ-GNT-04 | TS-01..TS-09 (every test); TS-10 (Icarus, 4-state: X4_KNOWN, X4_STATE_KNOWN) | CHK-GNT-W (same-cycle compare), CHK-GNT-X, A_KNOWN, A_KNOWN_IN, A_KNOWN_UPT, A_KNOWN_RST | cg_cycle.cp_event |
| REQ-RR-01 | TS-02, TS-03, TS-07, TS-08; also TS-10 | WB_PTR_ADVANCE, CHK-GNT-W | cg_grant.cp_dist, cp_wrap; WC_PTR_WRAP |
| REQ-RR-02 | TS-01..TS-09 (every test; TS-07 targets the idle/refill corners) | A_WORK_CONSERVE, WB_NO_GRANT_IDLE, CHK-GNT-W | cg_cycle.cp_load_event (refill[] only with credits spent); WC_NO_ELIG_REQ |
| REQ-RR-03 | TS-02, TS-03, TS-04, TS-09; also TS-08 | WB_FIRST_ELIGIBLE, CHK-GNT-W | cg_grant.cp_dist, cp_wrap; WC_FIRST_ELIG_SCAN/WRAP, WC_SKIPPED[i] |
| REQ-CRD-01 | TS-02, TS-03, TS-05; also TS-08 | WB_CREDIT_DEC, CHK-GNT-W, CHK-FAIR | cg_grant.cp_credit (last_credit … max), cp_prio_rel |
| REQ-CRD-02 | TS-01, TS-04, TS-07; also TS-08, TS-10 | A_HOLD_NO_ACK, WB_CREDIT_KEEP, WB_PTR_HOLD | cg_cycle.cp_event grant_hold, cp_event_seq hold_then_ack / long_hold; cg_hold |
| REQ-CRD-03 | TS-01, TS-02, TS-05, TS-08; also TS-07, TS-10 | A_GNT_AFTER_REFILL, WB_REFILL, CHK-GNT-W | cg_cycle.cp_event refill_req / idle, cp_event_seq refill_to_ack / grant_to_refill; cg_refill |
| REQ-WGT-01 | TS-01 (D), TS-02, TS-03, TS-05; also TS-08 | CHK-FAIR | cg_grant.cp_prio_rel (first/mid/last of round per weight class) |
| REQ-LIVE-01 | TS-03, TS-08, **TS-09** | A_LIVE[i], CHK-STARVE, CHK-WORST-WAIT | cg_wait.cp_wait (worst_case bin, `illegal_bins starved`); C_LIVE_WAITED[i] |
| REQ-PRI-01 | TS-01, TS-05; also TS-08, TS-10 | WB_PRIO_WRITE, CHK-GNT-W (via refill values) | cg_prio.cp_id, cp_value; WC_PRIO_UPT[i] |
| REQ-PRI-02 | TS-01 (C, E), TS-05; also TS-08 | WB_REFILL (same-cycle update), A_PRIO_ID_RANGE / C_PRIO_ID_MAX | cg_prio.cp_with_ack, x_value_refill; cg_cycle.cp_upt_event, cp_upt_win |
| REQ-RST-01 | TS-01, TS-02, TS-06, TS-08; also TS-10 | A_RST_STATE, WB_RST_VALUES, WB_RST_PTR, CHK-GNT-W | cg_cycle.cp_event reset, cp_load_event reset[], cp_event_seq reset_to_ack / back_to_back_rst; cg_reset.cp_kind single/multi, cp_ctx |
| REQ-RST-02 | TS-06, TS-08b | **WB_SYNC_RST**, CHK-GNT-W (the model ignores the glitch), A_HOLD_NO_ACK, CHK-FAIR | cg_reset.cp_kind.glitch, x_kind_ctx (glitch × each context), cp_upt.dropped_update, cp_ack.ack_ignored; WC_RST_MIDCYCLE |
| REQ-ACK-01 | TS-07, TS-08 | CHK-GNT-W, WB_PTR_HOLD, WB_CREDIT_KEEP | cg_cycle.cp_ack_no_gnt |

## 6. Coverage model

Sampling: every covergroup samples in `wrr_coverage::write()`, once per clock, from the predictor's item for that edge. Grant bins use the **observed** `gnt_w`/`gnt_id` looked up in model state, so an illegal bin fires on DUT behaviour, not on the model's own choice. Bin edges derive from N, PRIORITY_W, CREDIT_MAX and STARVE_BOUND. Reset is a named bin everywhere. Verilator ignores `binsof` selections, so crosses that need pruning are folded into single coverpoints whose named bins are the legal cells and whose illegal bins are the impossible ones. `report_phase` prints `FCOV <group> samples=<n> pct=<p>` per group.

| Group (sample event) | Content | Why |
|---|---|---|
| `wrr_cycle_cg` (every cycle) | `cp_event` (idle / grant_ack / grant_hold / refill_req / reset). `cp_event_seq` transitions: refill → ack/hold, reset → ack/hold, hold → ack, hold ×4, grant ×4, grant → refill, hold → reset, reset ×2. `cp_nreq` (0, 1, 2..N-2, N-1, N). `cp_load_event` (legal load × outcome cells only, reset row named). `cp_upt_event` (update in each kind of cycle, including `upt_during_reset`). `cp_upt_win`, `cp_ack_no_gnt`. | Arbiter modes under every load; the update/ack/refill interactions of §5 and §17 |
| `wrr_grant_cg` (each grant shown) | `cp_gid` (each of N), `cp_dist` (0, 1..N/4, N/4+1..N-2, N-1), `cp_wrap`, `cp_credit` (1, 2, 3..2^PW−1, 2^PW; illegal 0 and > 2^PW), `cp_prio` (0, low, high, max), `cp_credit_rel` (first/mid/last of round, single credit; illegal zero and credit > prio+1), `cp_prio_rel` (weight class × round position, legal cells only), `x_gid_acked` | Rotation and wrap; credit boundaries; the prio × credit space with impossible cells pruned |
| `wrr_prio_cg` (each update) | `cp_id` (each of N), `cp_value` (each of 2^PW), `cp_with_ack`, `cp_refill`, `x_value_refill` | Every register and value, including a pending value consumed by a refill |
| `wrr_reset_cg` (each reset or glitch) | `cp_kind` (single-cycle, multi-cycle, glitch), `cp_ctx` (idle / grant_ack / grant_hold / refill), `cp_upt.dropped_update`, `cp_ack.ack_ignored`, `x_kind_ctx` | REQ-RST-01/02: reset from every state, and glitch immunity in every state |
| `wrr_hold_cg` (end of a held grant) | `cp_hold` (1, 2–3, 4–15, 16+ cycles) | Back-pressure duration |
| `wrr_wait_cg` (each acked grant) | `cp_wait` (0, within one pass, within one round, worst case; illegal > STARVE_BOUND), `cp_waiter` | REQ-LIVE-01 latency distribution, including the TS-09 worst case |
| `wrr_refill_cg` (each refill after the first) | `cp_spacing` (back-to-back, ≤ N, ≤ N·2^PW, longer) | Refill frequency from sparse to saturated load |

## 7. What could go wrong, and what catches it

| Failure mode | Caught by | Mutant |
|---|---|---|
| Credit not decremented, or decremented without ack | WB_CREDIT_DEC / WB_CREDIT_KEEP, A_HOLD_NO_ACK, CHK-FAIR, CHK-GNT-W | M05, M06 |
| Refill uses the stale priority when an update coincides (the `$test$plusargs("bug")` path in the RTL) | WB_REFILL, CHK-GNT-W, CHK-FAIR (TS-05 refill-cycle updates) | M04 (related) |
| Pointer not advanced, advanced to the wrong index, or not wrapped | WB_PTR_ADVANCE, WB_FIRST_ELIGIBLE, CHK-GNT-W, cp_wrap | M03, M10 |
| Scan skips an eligible requestor (not work-conserving) | WB_NO_GRANT_IDLE, A_WORK_CONSERVE, WB_FIRST_ELIGIBLE, CHK-GNT-W | M11 |
| Grant to a zero-credit or non-requesting requestor | WB_ELIGIBLE, WB_FIRST_ELIGIBLE, A_GNT_REQ, `cp_credit` illegal zero | M02 |
| Grant stuck or lost after a refill | A_GNT_AFTER_REFILL, CHK-GNT-W | – |
| Weight not honoured (off by one: prio vs prio+1) | CHK-FAIR, CHK-GNT-W | M04 |
| Requestor starved | A_LIVE, CHK-STARVE, CHK-WORST-WAIT | – |
| Asynchronous instead of synchronous reset | WB_SYNC_RST, TS-06 glitches (CHK-GNT-W) (BUG-001) | M01 |
| Wrong reset values | WB_RST_VALUES, A_RST_STATE | M08 |
| `gnt_id` inconsistent with `gnt_w` | A_GNT_ID, CHK-GNT-ID | M09 |
| Priority update ignored | WB_PRIO_WRITE, CHK-GNT-W | M07 |
