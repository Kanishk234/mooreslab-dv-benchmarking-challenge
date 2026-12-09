# Weighted Round-Robin Arbiter (`weighted_round_robin`): Verification Test Plan

Source of truth: **WRR-MAS-001 v1.2** (`spec/weighted_round_robin_mas.pdf`), referred to below as "MAS §n".
DUT parameters: N (number of requestors, a power of 2 from 4 to 64, default 32), PRIORITY_W (default 4), CREDIT_W (default 8), and ID_BITS = log2(N).

Trace direction: **REQ → stimulus (TS) → observation (monitor) → check (CHK / SVA) → coverage (COV)**. Paths are relative to `entry/`.

## 0. Configurations

MAS §3 ("4 to 64 requestors") and §15 ("N must be a power of 2") define the legal range. `scripts/regress.sh` builds one executable per configuration, selected with `+define+WRR_N=<n>`. Every bin edge in the coverage model and every bound in the checks derives from N and PRIORITY_W, so the same source serves all **ten** regressed configurations: five values of N at PRIORITY_W = 4 (CFG-4..CFG-64), PRIORITY_W = 2 and 5 at N = 8 (CFG-8-PW2, CFG-8-PW5), PRIORITY_W = 2 at a second N (CFG-32-PW2), and the two CREDIT_W corners (CFG-8-CW5, CFG-64-PW5-CW16). Every configuration runs the directed tests at seed 1 and each random test over SEEDS = 1 2 3 (three seeds per configuration). The same count of ten is used in §1.2, §4.1 and the README.

| Config | N | PRIORITY_W / CREDIT_W | Build tag | Tests run | Why |
|---|---|---|---|---|---|
| CFG-32 | 32 | 4 / 8 | `<tag>` | full list: directed (seed 1) + random × SEEDS | MAS §15 default |
| CFG-4 | 4 | 4 / 8 | `<tag>_n4` | full list: directed (seed 1) + random × SEEDS | Smallest N. Matches the 4-bit §17 scenario tables. Wrap and "all requesting" are reached quickly. |
| CFG-8 | 8 | 4 / 8 | `<tag>_n8` | directed (seed 1) + random × SEEDS | Small N where N/4 > 1, so every `cp_dist` bin is distinct |
| CFG-16 | 16 | 4 / 8 | `<tag>_n16` | directed (seed 1) + random × SEEDS | Mid-range ID_BITS |
| CFG-64 | 64 | 4 / 8 | `<tag>_n64` | directed (seed 1) + random × SEEDS | Largest N (MAS §12.4). Longest scan and the largest starvation bound. |
| CFG-8-PW2 | 8 | 2 / 8 | `<tag>_n8_pw2` | directed (seed 1) + random × SEEDS | Narrowest useful weight: CREDIT_MAX = 4, so rounds are short and refills frequent. Bins and bounds re-derive from PRIORITY_W. |
| CFG-8-PW5 | 8 | 5 / 8 | `<tag>_n8_pw5` | directed (seed 1) + random × SEEDS | Wider weight than the MAS default: CREDIT_MAX = 32 (still < 2^CREDIT_W). |
| CFG-8-CW5 | 8 | 4 / 5 | `<tag>_n8_pw4_cw5` | directed (seed 1) + random × SEEDS | Tightest legal credit width: the largest refill 2^PW = 16 needs exactly PW + 1 = 5 bits (MAS §6.2, §15). An off-by-one in credit width or refill arithmetic overflows here. |
| CFG-32-PW2 | 32 | 2 / 8 | `<tag>_n32_pw2_cw8` | directed (seed 1) + random × SEEDS | A non-default weight width at a second N, so the PRIORITY_W-derived bins and bounds are not only exercised at N = 8 (STARVE_BOUND 155). |
| CFG-64-PW5-CW16 | 64 | 5 / 16 | `<tag>_n64_pw5_cw16` | directed (seed 1) + random × SEEDS | Largest N with the widest regressed weight and a credit counter wider than the default (STARVE_BOUND 2079). |

PRIORITY_W = 4 / CREDIT_W = 8 are the MAS values (§6.1, §6.2, §12.3). CFG-8-PW2 and CFG-8-PW5 vary the weight width through `+define+WRR_PRIORITY_W`, keeping CREDIT_W = 8; the overflow corner (CREDIT_W ≤ PRIORITY_W, refill 2^PW does not fit) is rejected by CHK-PARAM and exercised as a negative case by TS-11. Non-power-of-two N is out of the MAS range and is also rejected by CHK-PARAM (TS-11). PRIORITY_W = 1 is legal in the MAS but outside the DV-supported range: with only weights 0 and 1 (CREDIT_MAX = 2) the zero / low / high / max weight classes and the credit two / mid / max bins collapse onto each other, so the coverage model would not mean what §6 says. CHK-PARAM rejects it with a message naming waiver W-07 (§1.5), TS-11 builds it as a negative case, and W-07 records what supporting it would take.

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
| REQ-PERF-01 | One grant per cycle is possible: with requestors eligible and ack = 1, consecutive cycles each carry an acked grant, the refill cycle being the only grant-free cycle. | §12.1 |
| REQ-PERF-02 | Grant latency (AMB-10): an eligible requestor is granted in the cycle it requests (stage 0 is combinational, latency 1 in the §9.2/§12.2 counting), and a requestor whose credit is spent is granted no earlier than after one refill cycle (latency 2). The §9.2 two-cycle worst case is the arbitration pipeline latency, not the wait under contention; that wait is REQ-LIVE-01 (STARVE_BOUND). | §9.1, §9.2, §12.2 |
| REQ-RST-01 | A synchronous active-high reset sets prio = 0, credit = 1 and pointer = 0. | §5, §10.2, §10.3 |
| REQ-RST-02 | The reset is **synchronous**. A change of `rst` between clock edges changes no state, and a pulse that covers no rising edge has no effect. | §5 "Active-high synchronous reset", §10.2, §18.1 |
| REQ-ACK-01 | `ack` without a grant has no effect beyond the refill that the no-grant cycle performs anyway. | §16.2 ("illegal_ack" is left to integrators) |

### 1.1 Spec ambiguities and resolutions

| ID | Ambiguity | Resolution | Owner | Status |
|---|---|---|---|---|
| AMB-01 | The §17 scenario tables mix conventions. Read literally as "ack accepts the grant in the same row", Scenario A row 1 contradicts §6.2. Scenario D's cycle 0 needs an unstated pointer of 1. Its rows 1–3 grant #0 while #1 still has credit, which contradicts §6.3. | The tables are read as: inputs sampled at the row's edge, grant shown after that edge. Under this reading A, B, C and E agree with §6.2/§6.3 and are replayed in TS-01. Scenario D is replayed in TS-01 with the pointer established at 1 by one accepted grant to #0. Cycle 0 (#1 wins) is then checked cycle-exact. In place of rows 1–3, the weighted 3 : 9 : 2 split over two full rounds is checked (CHK-FAIR). | Verification (this entry) | Resolved. D replayed with the documented deviation. |
| AMB-02 | §7.1 step 5 says "Always increment pointer after decision" (steps 3/4 are match and no-match), its diagram labels the arc `pointer_n++`, and §14.2 mentions "pointer advancement even during refill". §6.3 defines the move as "Pointer moves to (i + 1) % N", where i is the requestor found by the scan; on a refill no i exists. | The pointer moves only on an accepted grant and is unchanged on a refill. **This departs from the literal wording of §7.1 step 5 and §14.2.** **Decision record:** (1) the texts conflict for the refill cycle: §7.1/§14.2 say the pointer advances, §6.3 gives the target (i + 1) % N, which needs a found i. (2) Rule applied: §6.3 is the definition of the grant generator; with no i the only target it defines is "no move". (3) Consequence (corrected in this revision): the choice **does** change the starvation bound. If the pointer also advanced on a refill, the first post-refill scan would start at j + 2 instead of j + 1 (j = last pre-refill winner), so up to N − 1 requestors instead of N − 2 can precede the waiting one: STARVE_BOUND would be one cycle larger, (N − 1)·2^PW + 1 + (N − 1) (§1.2 step 3). (4) The shipped RTL implements the chosen reading (`pointer_n = idx + 1` on the refill path evaluates to `pointer_r`), so no reported bug depends on it. **Override path:** compile with `+define+WRR_AMB02_PTR_ADV_ON_REFILL=1` (`tb/wrr_sva_pkg.sv`). That one switch changes the predictor's refill branch, WB_PTR_REFILL (expects pointer + 1), and STARVE_BOUND in `wrr_pkg` and `wrr_if_sva` (so A_LIVE, CHK-STARVE, the `cg_wait` bins and the CHK-WORST-WAIT target follow). Not automatic under the override: TS-09's construction would need the victim placed at j + 1 to stay tight, the §1.2 bound table, and the README results; the shipped RTL would then fail WB_PTR_REFILL and need a bug report. | DV decision (spec owner, MAS §1.3, may override) | **Closed (DV decision), spec-owner ruling requested.** One switch, listed artefacts. |
| AMB-03 | Two §14.2 sentences conflict with the refill rule of §6.2/§7.1 step 4/§8.2 ("credits are replenished when no eligible requestor is found", all at once): (a) "priority = 0 do not get replenished", while §6.2/§7.1/§8.2 refill to prio + 1; (b) "Each requestor is credited with prio + 1 tokens when its credit reaches 0", which reads as a **per-requestor** refill triggered by that requestor's own credit reaching 0. | (a) Refill to prio + 1, so prio 0 refills to 1, as stated four times. (b) The refill is **global** and happens only in a cycle with no eligible requestor; §14.2 (b) is read as stating the refill *amount* (prio + 1 tokens), not its trigger. **Decision record for (b):** (1) conflict: §14.2 (b) per-requestor at credit 0 vs §6.2 "Behavior", §7.1 step 4 and the §8.2 REPLENISH state, all global and conditioned on no eligible requestor. (2) Rule applied: the sub-block definition (§6.2) and the data-flow steps (§7.1) define the behaviour; §14.2 is a summary section. (3) Consequence of the literal (b) reading: a requestor would be refilled as soon as it spends its last credit, so every requesting requestor would always be eligible, refill cycles would never occur, and the arbiter would degrade to plain round robin, contradicting §14.2's own first sentence ("grants proportional to its priority weight"). (4) The shipped RTL implements the global reading. | DV decision (spec owner may override) | **Closed (DV decision).** (a) covered by `cg_grant.cp_prio_rel.zero_single`. (b) checked by WB_CREDIT_KEEP (no credit change outside an acked grant or a no-eligible cycle), WB_REFILL (refill only when `gnt_w == 0`), the predictor's refill branch and CHK-FAIR (weighted shares). No switch for either: (a) literal would let a weight-0 requestor be granted once and never again, contradicting §4.1 zero starvation (override would need REQ-LIVE-01 restricted to prio > 0, refill value 0 in the predictor and WB_REFILL, and `cp_prio_rel.zero_single` removed); (b) literal would remove weighting altogether (override would replace the predictor's refill branch with a per-requestor refill at credit 0, drop WB_REFILL's `gnt_w == 0` antecedent, and retire CHK-FAIR). |
| AMB-04 | The value of `gnt_id` when there is no grant is not specified. | `gnt_id` is a don't-care when `gnt_w == 0`: it is neither compared (CHK-GNT-ID) nor X-checked. A_KNOWN checks `gnt_w` every cycle out of reset; A_KNOWN_ID, CHK-GNT-X and X4_KNOWN check `gnt_id` only while `gnt_w != 0`. C_NO_GRANT counts the cycles where `gnt_id` is not checked. | Verification (this entry) | Resolved. |
| AMB-05 | The RTL comment says `prio_upt` cannot coincide with ack, but MAS §5/§6.1/§17 C explicitly allow it. | MAS wins: TS-05 drives updates with ack. | Verification (this entry) | Resolved. |
| AMB-06 | §4.3 lists four source files, but the bundle ships one (`weighted_round_robin.sv`). | Informational only. | Verification (this entry) | Closed. |
| AMB-07 | Largest N: §3 gives "4 to 64 requestors" and §12.4 says it "works efficiently up to N = 64", while §19 says it "does not scale well beyond 128 requestors". | N = 64 is the largest configuration verified and allowed. §3 states the legal range; §12.4 and §19 are scaling remarks, and §19's 128 is a performance limit, not a supported configuration. CHK-PARAM (`tb_top.sv`) rejects N > 64 at time 0. Override (N = 128 supported): widen CHK-PARAM and add a CFG-128 build; every bin and bound already derives from N. | DV decision (spec owner may override) | **Closed (DV decision).** |
| AMB-08 | A prio_upt to requestor i in the same cycle as a refill: the refill could use i's old or new weight. §5 and §11.1 say updates may happen "at any time" without hazard; the RTL contains both behaviours (the `+bug` plusarg selects the old value). | The refill uses the new value (REQ-PRI-02), the reading under which an update takes effect without a lost round. Override: `+define+WRR_UPT_REFILL_USES_NEW=0` changes the predictor and WB_REFILL together. Mutant M12 forces the old-value path on the fixed RTL and must be killed. | DV decision (spec owner may override) | **Closed (DV decision).** |
| AMB-09 | Pointer and grant on an **unaccepted** grant (grant shown, `ack = 0`). §6.3 says "If found, gnt_id = i and gnt_w[i] = 1. Pointer moves to (i + 1) % N for next cycle", and §7.1 step 5 says "Always increment pointer after decision"; neither mentions `ack`. §6.2 says "Credit decremented only for the granted requestor upon ack=1" and §5 defines `ack` as "Acknowledgment that current grant was accepted". | The pointer **and** the credit change only on an accepted grant (`ack = 1`); on an unaccepted grant nothing changes, so the same requestor is granted again next cycle as long as it still requests (the grant is held). **Decision record:** (1) Conflict: read literally, §6.3/§7.1 move the pointer on every grant, accepted or not, while §6.2 ties the credit to `ack`. (2) Rule applied: a grant that was not accepted did not happen as far as arbitration state is concerned. §5 defines `ack` as acceptance of the *current* grant, and §6.2 already makes the credit wait for it; moving the pointer without the credit would let an un-acked grant cost the requestor its turn while keeping its credit, which neither text describes. Pointer and credit are therefore updated together, on `ack`. (3) Consequence: the grant is held through back-pressure (A_HOLD_NO_ACK) and the starvation bound counts only progressing cycles (§1.2). Under the literal reading a requestor stalled by its consumer would lose its turn every cycle and the pointer would sweep during stalls. (4) The shipped RTL implements the chosen reading (`if (ack \|\| (gnt_w == 0))` gates every state update, `weighted_round_robin.sv:165`); no reported bug depends on it. **Override path:** `+define+WRR_AMB09_PTR_ON_UNACKED=1` (`tb/wrr_sva_pkg.sv`): the predictor's hold branch moves the pointer to (i + 1) % N with the credit kept, WB_PTR_HOLD then expects that pointer, and A_HOLD_NO_ACK is disabled. Not automatic under the override: the §1.2 bound (hold cycles would become progressing), TS-04's hold scenarios, mutant M06 (would become a different fault class) and the README results; the shipped RTL would fail WB_PTR_HOLD and need a bug report. | DV decision (spec owner, MAS §1.3, may override) | **Closed (DV decision), spec-owner ruling requested.** One switch, listed artefacts. |
| AMB-10 | §9.2 / §12.2 give a worst-case grant latency of 2 cycles. Read as an end-to-end bound on how long any requestor waits, it is unreachable by any weighted arbiter: under contention a requestor waits while up to N − 1 others spend up to 2^PW credits each (§6.2, §6.3), so the wait grows with N and PRIORITY_W (§1.2). | The 2-cycle figure is the **arbitration latency** of one decision: the grant is combinational in the cycle the inputs arrive (latency 1, CHK-GNT-W compares in that same cycle), and a requestor whose credit is spent is granted after exactly one refill cycle (latency 2, A_GNT_AFTER_REFILL). The wait **under contention** is a separate requirement, REQ-LIVE-01, bounded by STARVE_BOUND (§1.2). Coverage mapping: `cg_wait.cp_wait.immediate` (wait 0 = latency 1) and `cg_cycle.cp_event_seq` refill_to_ack / refill_to_hold (latency 2) close the §9.2 reading; `cp_wait` within_pass, within_round, worst_case and at_bound measure the contention wait against STARVE_BOUND, with `illegal_bins starved` above it. Waiver W-08. | Verification (this entry); spec owner (Q in W-08) | Waived (W-08) |
| AMB-11 | §16.1 lists the property `req != 0 -> gnt_w != 0`. Taken literally it fails on every refill cycle: when every requesting requestor has spent its credit, §6.2 / §7.1 step 4 require a cycle with no grant (the refill), and the shipped RTL does exactly that. | The literal form is not asserted, since it would fail on correct behaviour. It is replaced by two properties that together give the progress §16.1 intends: A_WORK_CONSERVE (a requestor with req = 1 and credit > 0 means a grant this cycle) and A_GNT_AFTER_REFILL (a no-grant cycle followed by req != 0 means a grant in the next cycle), so a requesting arbiter never goes two cycles without a grant. WB_NO_GRANT_IDLE checks the same rule on the RTL registers. Waiver W-09. | Verification (this entry); spec owner (Q in W-09) | Waived (W-09) |

### 1.2 Starvation bound (REQ-LIVE-01)

A *progressing* cycle is one in which the arbiter can change state: an acked grant, or a grant-free (refill) cycle. Hold cycles (grant shown, `ack = 0`) are excluded, because the environment may stall the arbiter indefinitely (MAS §6.2: credit is consumed only "upon ack=1"). Take a requestor *i* that holds `req[i]` high:

1. **If *i* has credit,** every grant to some *j ≠ i* goes to the first eligible requestor from the pointer, so *j* lies before *i* in scan order. The new pointer *j+1* is therefore still at or before *i*. *i* is granted within **N − 1** grants (MAS §6.3, §14.2 "no starvation due to pointer advancement").
2. **If *i* has no credit,** it is not eligible. No refill can happen while another requestor is eligible (MAS §6.2 "replenished when no eligible requestor is found"). The other N − 1 requestors can spend at most their current credits. Each holds at most 2^PRIORITY_W credits, the largest refill value prio_max + 1 (MAS §6.2, §14.2). Credits only change at refills, which cannot happen here, so priority updates during the wait cannot add any. That is at most **(N − 1) · 2^PW** grants.
3. Then comes **one** refill cycle (MAS §12.2, "credit refill: 2" cycles of latency). After it, *i* has credit ≥ 1 and case 1 applies, with a sharper count: a refill leaves the pointer unchanged (AMB-02), so it sits at *j + 1*, where *j ≠ i* is the last requestor granted before the refill. Only requestors strictly between *j* and *i* in scan order can be granted before *i*, and there are at most **N − 2** of them (all except *i* and *j*). If no grant at all happened before the refill, the wait is at most 1 + (N − 1) = N cycles, which is smaller.

**STARVE_BOUND = (N − 1) · 2^PW + 1 + (N − 2)** progressing cycles. This is `wrr_pkg::STARVE_BOUND`, also used in `wrr_if_sva`. The bound is tight: TS-09 constructs a wait of exactly this length.

Derived constants per regressed configuration (`wrr_pkg.sv`: CREDIT_MAX = 2^PW, STARVE_BOUND = (N − 1)·CREDIT_MAX + 1 + (N − 2); TS-09 target = STARVE_BOUND):

| N | PRIORITY_W | CREDIT_MAX | STARVE_BOUND (A_LIVE, CHK-STARVE, `cg_wait.starved`) | TS-09 constructed wait (CHK-WORST-WAIT, = bound) |
|---|---|---|---|---|
| 4 | 4 | 16 | 51 | 51 |
| 8 | 4 | 16 | 119 | 119 |
| 16 | 4 | 16 | 255 | 255 |
| 32 | 4 | 16 | 527 | 527 |
| 64 | 4 | 16 | 1071 | 1071 |
| 8 | 2 | 4 | 35 | 35 |
| 8 | 5 | 32 | 231 | 231 |
| 32 (CFG-32-PW2) | 2 | 4 | 155 | 155 |
| 8 (CFG-8-CW5, CREDIT_W = 5) | 4 | 16 | 119 | 119 |
| 64 (CFG-64-PW5-CW16, CREDIT_W = 16) | 5 | 32 | 2079 | 2079 |

CREDIT_W does not enter the bound (it only has to hold CREDIT_MAX, which CHK-PARAM enforces), so CFG-8-CW5 has the same bound as CFG-8. The table covers all ten regressed configurations.

A_LIVE (per requestor, generate loop), CHK-STARVE (scoreboard, pins only) and the `cg_wait` illegal bin `starved` all enforce the bound; `cg_wait.at_bound` covers the tight case.

TS-09 constructs the tight case with victim #0 and every weight at maximum: #0 spends its credits alone (pointer → 1); all requestors except #1 then request, so #2..#N−1 spend (N − 2)·2^PW credits while #0 waits; #1 joins and spends 2^PW (last winner #1, pointer → 2); the refill follows; #2..#N−1 are granted once each, then #0. That is (N − 1)·2^PW + 1 + (N − 2) progressing cycles, and CHK-WORST-WAIT requires the observed maximum to equal it exactly, so the test cannot pass vacuously and the bound is shown to be reachable. A second pass inserts random ack = 0 stalls, which must not count.

### 1.3 Reset-glitch semantics (REQ-RST-02)

The driver produces a 2 ns pulse at +4..+6 ns within a 10 ns cycle. It never covers a rising edge. The pulse ends by restoring the commanded `rst` level, and it is skipped when a real reset is commanded in that cycle, so a glitch can never cancel a commanded reset. `wrr_if` detects the pulse at pin level (`rst_seen_hi`). The monitor reports it as `wrr_cycle_item.rst_glitch` for coverage (`cg_reset.cp_kind.glitch`). Three mechanisms check it:
- **WB_SYNC_RST**: on every `rst` change away from a clock edge, the state 1 ps later must equal the state at the change. This is live during reset.
- **CHK-GNT-W**: the predictor ignores glitches, so any state disturbance shows as a wrong grant later.
- **A_HOLD_NO_ACK** and **CHK-FAIR**: these catch lost credits.

### 1.4 X/Z plan (REQ-GNT-04)

| Item | Check | Where |
|---|---|---|
| Grant outputs out of reset | A_KNOWN, A_KNOWN_ID (SVA), CHK-GNT-X (scoreboard); `gnt_id` only while a grant is shown (AMB-04). The monitor copies the pins into 4-state `logic` fields so that X is not lost. | sva/wrr_if_sva.sv, tb/wrr_scoreboard.sv |
| Inputs out of reset | A_KNOWN_IN (`req`, `ack`, `prio_upt`), A_KNOWN_UPT (`prio_id`, `prio` while `prio_upt`) | sva/wrr_if_sva.sv |
| `rst` itself, always | A_KNOWN_RST | sva/wrr_if_sva.sv |
| X injection (4-state, executed) | TS-10 on Icarus Verilog 14 (`scripts/run_x4.sh`): inputs X during reset (allowed), then X4_KNOWN / X4_STATE_KNOWN / X4_RST_STATE / X4_GRANT out of reset; `rst` X mid-run, then recovery. X4_KNOWN stands in for A_KNOWN and CHK-GNT-X on this bench (Icarus has no UVM or concurrent SVA). Fixed RTL passes; the negative control (pointer reset removed) is caught; the shipped RTL fails X4_PRE_X because its asynchronous reset (BUG-001) clears the state at time 0, before any clock edge. Phase 3 injects X on `req`, `ack` and the `prio_id`/`prio` payload (with `prio_upt` = 1) out of reset, one cycle each; X4_IN_X (= A_KNOWN_IN / A_KNOWN_UPT, CHK-IN-X) must detect exactly those 3 cycles, and a real reset must restore the grant sequence. | tests/x4state/wrr_x4_tb.sv, scripts/run_x4.sh |

Verilator is a 2-state simulator, so the UVM-flow X checks (A_KNOWN*, CHK-GNT-X) cannot fire in the Verilator regression; TS-10 runs their X4_* equivalents on Icarus. In the Verilator flow the reset-value checks (WB_RST_VALUES, WB_RST_PTR, A_RST_STATE) carry the "known after reset" requirement.

### 1.5 Spec-owner questions and waivers

Every DV decision that departs from, or chooses between, literal MAS wordings is listed here once, with the question the spec owner is asked, the switch that implements the other answer, and what the shipped RTL does. Until a ruling arrives, each decision stands as a waiver of the literal wording it overrides. `scripts/amb_switch.sh` flips each switch on the fixed RTL and requires it to fail only on the checks listed here (plus CHK-GNT-W, the scoreboard's view of the same divergence); local result: 3 / 3 as expected.

| Waiver | Question for the spec owner | Entry's decision (default) | Switch for the other answer | Shipped RTL | Checks that change under the switch |
|---|---|---|---|---|---|
| W-01 (AMB-02) | Does the pointer advance on a refill cycle (§7.1 step 5, §14.2) or only on a grant (§6.3)? | Only on an accepted grant | `+define+WRR_AMB02_PTR_ADV_ON_REFILL=1` | Matches the decision | Predictor refill branch, WB_PTR_REFILL, STARVE_BOUND (A_LIVE, CHK-STARVE, `cg_wait`, CHK-WORST-WAIT) |
| W-02 (AMB-09) | Does the pointer move on a grant that is not acknowledged (§6.3, §7.1 step 5) or only with the credit on `ack` (§6.2)? | Only on `ack` (grant held) | `+define+WRR_AMB09_PTR_ON_UNACKED=1` | Matches the decision | Predictor hold branch, WB_PTR_HOLD, A_HOLD_NO_ACK (disabled) |
| W-03 (AMB-08) | A priority update in a refill cycle: does that refill use the new or the old weight? | New weight | `+define+WRR_UPT_REFILL_USES_NEW=0` | Default path matches; the RTL's `+bug` path is the other answer (mutant M12) | Predictor refill value, WB_REFILL, CHK-FAIR round weight |
| W-04 (AMB-03) | Weight 0: refilled to 1 (§6.2/§7.1/§8.2) or never (§14.2)? Refill trigger: global when no one is eligible (§6.2) or per requestor at credit 0 (§14.2)? | prio + 1 for every weight; global refill | None (each literal reading contradicts another MAS requirement; override cost listed in AMB-03) | Matches the decision | Listed in AMB-03 |
| W-05 (AMB-07) | Is N = 128 a supported configuration (§19) or is 64 the maximum (§3, §12.4)? | 64 is the maximum | Widen CHK-PARAM, add CFG-128 | n/a | CHK-PARAM only; all bins and bounds derive from N |
| W-06 (AMB-04) | Is `gnt_id` defined when `gnt_w == 0`? | Don't-care: not compared, not X-checked | None needed (checks would add a compare) | Drives 0 | A_KNOWN_ID, CHK-GNT-ID, CHK-GNT-X |
| W-07 (scope) | Must PRIORITY_W = 1 (weights 0 and 1) be supported, or is 2 the smallest weight width in use? | Not supported by this entry: CHK-PARAM rejects it (TS-11 case `neg_pw1`) | Support needs a PW = 1 bin set in `cov/wrr_coverage.sv` (weight classes zero / max only, credit bins 1 / 2), the CHK-PARAM line removed, and a CFG-8-PW1 build | Compiles at PW = 1 (not regressed) | CHK-PARAM; coverage weight / credit classes |
| W-08 (AMB-10) | Is the §9.2 / §12.2 "2-cycle worst case" the per-decision arbitration latency, or an end-to-end wait bound? | Per-decision latency (1 cycle with credit, 2 across a refill); contention wait bounded by STARVE_BOUND | None: an end-to-end 2-cycle bound fails on any correct weighted arbiter with N > 2 | Matches the decision | REQ-PERF-02 checks (CHK-GNT-W same-cycle, A_GNT_AFTER_REFILL); `cg_wait` bins as mapped in AMB-10 |
| W-09 (AMB-11) | Is §16.1 `req != 0 -> gnt_w != 0` meant literally (it fails on refill cycles) or as "progress within one refill"? | Progress: A_WORK_CONSERVE + A_GNT_AFTER_REFILL | None (the literal form fails on the MAS §6.2 refill cycle) | Matches the decision | A_WORK_CONSERVE, A_GNT_AFTER_REFILL, WB_NO_GRANT_IDLE |

## 2. Environment

| Role | Component | File |
|---|---|---|
| Driver | `wrr_driver`: drives `req` and the priority sideband 1 ns after the edge. A reactive ack responder reads the settled grant at +4 ns and accepts it (or not, by mode) in the same cycle. Also drives the sync reset and reset glitches strictly between edges, restoring the commanded `rst` afterwards. | tb/wrr_agent.sv |
| Monitor | `wrr_monitor`: samples every pin at each rising edge (values settled before the edge), with 4-state grant fields, plus the pin-level glitch flag | tb/wrr_agent.sv, tb/wrr_if.sv |
| Predictor | `wrr_predictor`: cycle-accurate credit/pointer/priority model written from the MAS (CREDIT_W from the package). Also publishes the model state of the *observed* winner for coverage. | tb/wrr_predictor.sv |
| Scoreboard | `wrr_scoreboard`: per-cycle grant compare, X check, independent fairness and starvation checkers, worst-case wait measurement | tb/wrr_scoreboard.sv |
| Port SVA | `wrr_if_sva` (self-bound with `bind weighted_round_robin`, port names only) | sva/wrr_if_sva.sv |
| White-box SVA | `wrr_wb_sva`, bound into the DUT. It uses the debug-visible state of MAS §14.1/§18.3 (`credit_r`, `prio_reg`, `pointer_r`). | sva/wrr_wb_sva.sv |
| Coverage | `wrr_cycle_cg`, `wrr_grant_cg`, `wrr_prio_cg`, `wrr_reset_cg`, `wrr_hold_cg`, `wrr_wait_cg`, `wrr_refill_cg` | cov/wrr_coverage.sv |
| Tests | `wrr_*_test` / sequences | tests/ |

## 3. Checks

### 3.1 Scoreboard (transaction level)

| Check | Fails when | Where |
|---|---|---|
| CHK-GNT-X | `gnt_w`/`gnt_id` carry X/Z out of reset | wrr_scoreboard.sv |
| CHK-RST-X | `rst` is X/Z in a sampled cycle (the model is resynchronised to reset so one X does not cascade) | wrr_predictor.sv |
| CHK-IN-X | `req`, `ack` or `prio_upt` is X/Z out of reset | wrr_predictor.sv |
| CHK-PARAM | N not a power of two in 4..64, ID_BITS ≠ $clog2(N), or CREDIT_W too narrow for the largest refill 2^PRIORITY_W (time-0 fatal) | tb_top.sv; TS-11 |
| CHK-MON-CB | A `mon_cb` (#1step) sample differs from the pin value at the same rising edge: the monitor would see something other than what the DUT captured | tb/wrr_if.sv; every test |
| CHK-GNT-W | `gnt_w` ≠ model grant in any cycle (wrong winner, missing grant, spurious grant) | wrr_scoreboard.sv |
| CHK-GNT-ID | `gnt_id` ≠ model winner while a grant is shown | wrr_scoreboard.sv |
| CHK-FAIR | A requestor that requested for a whole refill period received a count ≠ prio + 1. Computed from the pins and an observed-priority shadow only, not from the model. Held grants do not exempt a round (credits change only on ack or refill, so the count is exact under any ack pattern); only the requestor dropping `req`, a priority write to it, or a reset exempts it. | wrr_scoreboard.sv |
| CHK-STARVE | A requestor waited STARVE_BOUND + 1 progressing cycles (§1.2) | wrr_scoreboard.sv |
| CHK-WORST-WAIT | (TS-09) the longest observed wait ≠ STARVE_BOUND, the tight worst case TS-09 constructs | wrr_scoreboard.sv |
| CHK-NONVACUOUS | Too few acked grants or fairness rounds were checked | wrr_scoreboard.sv |
| CHK-DRAIN | At end of test (every sequence ends with `drain()`, req = 0) a requestor is still waiting, a grant is still shown, or no cycle was observed | wrr_scoreboard.sv |

### 3.2 Assertions

No property uses `disable iff (rst)`. Next-state properties put the **sampled** `!rst` in their antecedent, so a cycle followed by a reset is still checked. WB_SYNC_RST and WB_RST_* stay live during reset. Messages print `%m` and `$sampled` values.

| Assertion | Requirement | Fails when | Paired cover(s) |
|---|---|---|---|
| A_GNT_ONEHOT | REQ-GNT-01 | more than one grant, in any cycle after the first reset edge (reset cycles included, `init_done`) | C_GRANT, C_MULTI_REQ, C_ALL_REQ (all N requesting, accepted), C_GNT_IN_RST |
| A_GNT_ID | REQ-GNT-02 | `gnt_w[gnt_id] == 0` while granting, reset cycles included (`init_done`) | C_GRANT, C_GNT_IN_RST |
| A_GNT_REQ | REQ-GNT-03 | grant to a non-requestor, reset cycles included (`init_done`) | C_GNT_PARTIAL, C_GNT_IN_RST |
| (cover) C_ACK_NO_GNT | REQ-ACK-01 | (cover only) `ack` with no grant: MAS §16.2 leaves "illegal_ack" to integrators and this contract allows it; its effect is checked by WB_PTR_REFILL, WB_REFILL and CHK-GNT-W | — |
| A_WORK_CONSERVE | REQ-RR-02 | no grant although a requestor that provably has credit (pin-level `credit_known`) is requesting | C_WORK_CONSERVE, C_NO_KNOWN_CRED |
| A_GNT_AFTER_REFILL | REQ-CRD-03 | a request not granted in the cycle after a no-grant cycle | C_AFTER_REFILL, C_REFILL_REQ |
| A_HOLD_NO_ACK | REQ-CRD-02 | the grant changed after a cycle without ack, although the held winner still requests and no request bit rose | C_HOLD, C_HOLD_RST, C_HOLD_WITHDRAW (winner withdrew: the grant may move) |
| A_RST_STATE | REQ-RST-01 | the first grant after reset is not the lowest-numbered requestor | C_RST_RELEASE, C_RST_UNDER_LOAD |
| A_LIVE[i] | REQ-LIVE-01 | requestor i waited more than STARVE_BOUND progressing cycles | C_LIVE_WAITED[i], C_GNT_IDX[i] |
| A_KNOWN / A_KNOWN_ID / A_KNOWN_IN / A_KNOWN_UPT / A_KNOWN_RST | REQ-GNT-04 | X/Z on outputs or inputs (§1.4); `gnt_id` only while `gnt_w != 0` (A_KNOWN_ID, AMB-04). These run only on a 4-state simulator; in the local flow TS-10's X4_KNOWN / X4_STATE_KNOWN (Icarus) stand in for them | C_GRANT, C_UPT_KNOWN, C_RST_KNOWN_HI |
| A_PRIO_ID_RANGE | REQ-PRI-02 | out-of-range priority write. Generated only when N ≠ 2^ID_BITS; otherwise it cannot fail and is replaced by C_PRIO_ID_MAX. **Waiver:** MAS §15 requires N to be a power of two, so in every legal configuration `prio_id` cannot exceed N − 1 and the MAS §16.1 out-of-range case is unreachable; CHK-PARAM rejects the configurations where it could occur: a non-power-of-two N, and ID_BITS ≠ $clog2(N) (TS-11 case `neg_id4`, N = 8 with ID_BITS = 4, where `prio_id` could name requestors 8..15). | C_PRIO_ID_MAX |
| WB_FIRST_ELIGIBLE | REQ-RR-03, REQ-GNT-03 | the grant ≠ the first `req && credit != 0` at or after `pointer_r` | WC_FIRST_ELIG_SCAN, WC_FIRST_ELIG_WRAP, WC_SKIPPED[i] |
| WB_FIRST_ELIGIBLE_RST | REQ-RR-03, REQ-GNT-03 | a grant shown while `rst` is high (after the first reset edge) is not the first eligible requestor. A grant during reset is not required (MAS §5/§10.2 leave it open) | WC_GNT_IN_RST |
| WB_NO_GRANT_IDLE | REQ-RR-02 | a grant-free cycle while some requestor is eligible | WC_NO_ELIG_REQ, WC_REFILL_IDLE |
| WB_PTR_ADVANCE | REQ-RR-01 | the pointer ≠ winner + 1 after an acked grant | WC_GNT_ACK[i], WC_PTR_WRAP |
| WB_PTR_HOLD | REQ-CRD-02, AMB-09 | the pointer moved on a held (unaccepted) grant (under the AMB-09 switch: pointer ≠ gnt_id + 1) | WC_GNT_HOLD[i] |
| WB_PTR_REFILL | REQ-CRD-02, AMB-02 | the pointer after a refill ≠ pointer (+1 under the AMB-02 switch) | WC_NO_ELIG_REQ, WC_REFILL_IDLE |
| WB_PTR_RANGE | MAS §16.1 | `pointer_r ≥ N`. Generated only when N ≠ 2^ID_BITS; otherwise replaced by WC_PTR_MAX. | WC_PTR_MAX |
| WB_RST_PTR / WB_RST_VALUES[i] | REQ-RST-01 | pointer, priority or credit not at its reset value after a sampled reset | WC_RST_PTR_BUSY, WC_RST_BUSY[i] |
| WB_SYNC_RST | REQ-RST-02 | state changed within 1 ps of a mid-cycle `rst` change (asynchronous reset or glitch sensitivity). Simulation form; its scheduling assumptions are written next to it. WB_SYNC_RST_F is the clocked, formal-friendly equivalent (`$global_clock`: state is `$steady_gclk` except at a rising clk edge), compiled with `+define+WRR_FORMAL` for a formal tool; not run in this entry | WC_RST_MIDCYCLE |
| WB_ELIGIBLE[i] | REQ-GNT-03 | granted with zero credit, reset cycles included (`init_done`) | WC_GNT_ACK[i], WC_GNT_IN_RST |
| WB_CREDIT_DEC[i] | REQ-CRD-01 | an acked grant did not consume exactly one credit | WC_GNT_ACK[i], WC_LAST_CRED[i] |
| WB_CREDIT_KEEP[i] | REQ-CRD-02 | credit changed for a requestor that was not the acked winner, outside a refill | WC_GNT_HOLD[i] |
| WB_REFILL[i] | REQ-CRD-03, REQ-PRI-02 | the refill value ≠ prio + 1 (using a same-cycle update) | WC_REFILL_UPT[i], WC_NO_ELIG_REQ |
| WB_PRIO_WRITE[i] | REQ-PRI-01 | an update landed in the wrong entry, or an entry changed without an update | WC_PRIO_UPT[i], C_UPT_ACK (port level: update in the same cycle as an accepted grant, MAS §17 C) |
| WB_CREDIT_MAX[i] | MAS §15 | credit > 2^PW | WC_CREDIT_AT_MAX[i] (credit == 2^PW, the bound itself), WC_LAST_CRED[i] |

## 4. Tests

Every test passes only if all of the following hold: the simulator exits 0; no UVM_ERROR or UVM_FATAL occurs; no SVA fails (each failure also increments `wrr_sva_pkg::n_sva_fail`, which `wrr_base_test` adds to the verdict); the non-vacuity floors are met (CHK-NONVACUOUS); and every named coverage event in the test's required list was reached (CHK-COVER, `wrr_coverage::hit`). The Pass column lists the test-specific part of that criterion. Each test also prints its stimulus in Verilator's own seed-reproducible form.

| TS | Test | Type | Priority | Spec | REQ | Stimulus | Checks | Coverage (CHK-COVER required events) | Pass (floors) |
|---|---|---|---|---|---|---|---|---|---|
| TS-01 | `wrr_smoke_test` | Smoke (directed) | P1 | §17 A–E | GNT-01..04, RR-02, CRD-02..03, WGT-01, PRI-01..02, RST-01, PERF-02 | MAS §17 Scenarios A, B, C, D (pointer established; see AMB-01) and E on requestors 0–3, run as sub-scenarios TS-01a..TS-01e (table below), each after its own reset and behind a `SCENARIO-BEGIN <X> (TS-01x)` log marker; `+SCENARIO=<A..E>` runs one alone. A and B write their priorities while a grant to #3 is held (no refill), so credits keep their reset value 1, as §17 assumes | CHK-GNT-W/ID, CHK-FAIR, A_HOLD_NO_ACK, WB_REFILL | hold, refill_req, upt_with_ack, upt_hold, reset_to_grant | ≥60 grants, ≥5 fairness rounds |
| TS-02 | `wrr_weight_sweep_test` | Directed | P1 | §6.2, §14.2 | GNT-01..04, RR-01..03, CRD-01, CRD-03, WGT-01, RST-01, PERF-01..02 | Every priority value 0..2^PW−1 (0..15 at PW4). Four requestors straddle the wrap (N-2, N-1, 0, 1) with four different weights, saturated, about 3 rounds each. | CHK-FAIR, WB_CREDIT_DEC, WB_FIRST_ELIGIBLE | wrap, prio_zero_grant, prio_max_grant, refill_req | ≥ 9·2^PW·(2^PW+1) grants (2448 at PW4, 180 at PW2, 9504 at PW5; ¾ of the driven cycles), ≥64 rounds |
| TS-03 | `wrr_saturate_test` | Directed + random | P1 | §3, §14.2 | GNT-01..04, RR-01..03, CRD-01, WGT-01, LIVE-01, PERF-01 | All N requesting with random weights, then alternating 0/15 weights | CHK-FAIR, CHK-STARVE, A_LIVE | all_req_grant, prio_max_grant, prio_zero_grant | ≥5000 grants, ≥64 rounds |
| TS-04 | `wrr_backpressure_test` | Directed + random | P1 | §6.2 | GNT-01..04, RR-02..03, CRD-02 | Random subsets with random ack (10–90 %). Then held grants where the **requestor actually granted** (read from `gnt_w`) withdraws, the grant moves, and the grantee returns with its credit intact; then six grants held 16-24 cycles before acceptance (COV-TMP-HOLD very_long) | A_HOLD_NO_ACK, WB_CREDIT_KEEP, WB_PTR_HOLD, CHK-GNT-W | hold, long_hold, hold_to_other | ≥300 grants |
| TS-05 | `wrr_prio_update_test` | Directed + random | P1 | §5, §6.1, §17 C/E | GNT-01..04, RR-02, CRD-01, CRD-03, WGT-01, PRI-01..02, PERF-02 | An update every cycle. Updates aimed at the winner. An update on a refill cycle for every value v, then exactly v+1 grants. | WB_REFILL, WB_PRIO_WRITE, CHK-FAIR | upt_refill, upt_hits_winner, upt_with_ack | ≥1000 grants, ≥16 rounds |
| TS-06 | `wrr_reset_test` | Directed + random | P1 | §5, §10.2, §10.3 | GNT-01..04, RR-02, RST-01..02 | Resets at random points with requests, forced ack and an update. Reset in each context, single- and multi-cycle. A glitch in each context, plus 20 more. | A_RST_STATE, WB_RST_*, WB_SYNC_RST, CHK-GNT-W | rst_ctx_idle / grant_ack / grant_hold / refill, rst_multi, glitch, upt_during_reset, reset_to_grant | ≥200 grants |
| TS-07 | `wrr_corner_test` | Directed | P2 | §16.2, §6.3 | GNT-01..04, RR-01..02, CRD-02..03, ACK-01 | Ack while idle; single requestor at every index; wrap N-1 → 0; all requesting; long idle; held forever. Seven named scenarios (TS-07a..TS-07g, table below), each preceded by a `CORNER-BEGIN <name>` log marker; `+CORNER=<name>` runs one alone for triage. Each load class held, accepted until refill, then reset. | CHK-GNT-W, WB_PTR_HOLD, WB_CREDIT_KEEP, A_GNT_AFTER_REFILL | ack_no_gnt, wrap, all_req_grant, idle, long_hold | ≥50 grants |
| TS-08 | `wrr_random_test` | Random (seeded) | P2 | §5, §6.1–§6.3, §10.2, §14.2, §16.2 | GNT-01..04, RR-01..03, CRD-01..03, WGT-01, LIVE-01, PRI-01..02, RST-01, ACK-01, PERF-01..02 | Random mix: load 0/1/2–4/random, ack modes, 30 % updates, 2 % resets | CHK-GNT-W/ID, CHK-FAIR, CHK-STARVE, every A_* (sva/wrr_if_sva.sv) and WB_* (sva/wrr_wb_sva.sv) assertion | hold, refill_req, reset, upt_with_ack | ≥1000 grants |
| TS-08b | `wrr_random_glitch_test` | Random (seeded) | P2 | §10.2 | RST-02 plus every TS-08 REQ | TS-08 mix on its own random stream (the sequence thread is reseeded with a salt, so it never replays TS-08 at the same seed), plus 1 % reset glitches | WB_SYNC_RST, CHK-GNT-W | TS-08 events + glitch | ≥1000 grants |
| TS-09 | `wrr_worst_wait_test` | Directed | P1 | §4.1, §6.2, §6.3, §14.2 | GNT-01..04, RR-02..03, LIVE-01 | All weights at maximum, victim #0 (§1.2 construction): #0 spends its credits alone; all but #1 request while #2..#N−1 spend theirs; #1 joins and spends its credits last; refill; #2..#N−1 once each; then #0. Repeated with random 0–2-cycle stalls; the same construction rotated to victim N-2 (high half: COV-WAIT-WHO at_bound × hi); then, for victims 0 and N-2, variants (TS-09a..TS-09d, table below) where after the refill only the victim and k ∈ {0, N-3} following requestors keep requesting, so the wait is (N-1)·CREDIT_MAX + 1 + k: past every other requestor's credits but short of the bound (cp_wait worst_case) | CHK-WORST-WAIT (exact), CHK-STARVE, A_LIVE, WB_FIRST_ELIGIBLE, WB_PTR_HOLD | worst_wait, hold; cg_wait.at_bound | longest wait == STARVE_BOUND = (N−1)·2^PW + 1 + (N−2); ≥2·(N−1)·2^PW grants |
| TS-10 | `scripts/run_x4.sh` (Icarus Verilog 14, 4-state) | Sign-off (directed) | P1 | §5 timing, §6.2, §6.3, §10.2, §10.3 | GNT-01, GNT-02, GNT-04, RR-01, CRD-02, CRD-03, PRI-01, RST-01 | `tests/x4state/wrr_x4_tb.sv`, N=4. Phase 1: power-up straight into a 2-cycle reset with `req`/`ack`/`prio_upt` X. Then all four requesting: grants 0,1, a 2-cycle hold, 2,3, a refill with an update prio[2]=2, then 0,1,2,3,2,2, refill, 3. Phase 2: `rst` X for 5 cycles mid-run, then a real reset and the same round. Phase 3: X on the inputs out of reset (one cycle each of X `req`, X `ack`, X `prio_id`/`prio` with `prio_upt` = 1), output checks suspended until a real reset, then the same round again. | X4_KNOWN (= A_KNOWN), X4_STATE_KNOWN (pointer, credits, weights), X4_RST_STATE (= A_RST_STATE), X4_GRANT (exact sequence), X4_IN_X (= A_KNOWN_IN / A_KNOWN_UPT) | X4_PRE_X > 0 (state really X before reset); X4_IN_X detections = 3 = injected cycles | Zero X4_* failures, 39/39 progressing cycles, exactly 3 input-X detections (none outside phase 3), `TS10 PASSED`. Negative control `run_x4.sh --negative` (pointer reset removed) must fail. See §1.4 |
| TS-11 | `scripts/param_neg.sh` | Negative (elaboration) | P2 | §3, §6.2, §15 | CFG (parameter legality) | Builds four illegal or unsupported sets: N=12 (not a power of two), PRIORITY_W=8 with CREDIT_W=8 (refill 256 overflows), N=8 with ID_BITS=4 (ID_BITS ≠ $clog2(N)) and PRIORITY_W=1 (below the supported minimum, W-07) | CHK-PARAM (`tb_top.sv`, time 0) | — | All four builds stop with a CHK-PARAM fatal before any stimulus (`PARAM-NEG: 4 rejected as expected, 0 not`) |

Priority: P1 = must pass for sign-off on every configuration; P2 = regression breadth; P3 = needs a tool feature that is not available locally.

**Sub-scenarios.** TS-01, TS-07 and TS-09 bundle several scenarios in one run. Each has its own ID, log marker and pass floor, so a failure is attributed to one scenario (the check message carries the cycle, and the last marker before it names the scenario). A sub-scenario passes when no check fires between its marker and the next one (every CHK-*, A_* and WB_* check is live in every cycle, so any error fails the whole test and the marker before it names the culprit) and its own required evidence below is present; the test-level floors in the table above apply on top.

| Sub-ID | Scenario (marker) | What it shows | Own pass criterion |
|---|---|---|---|
| TS-01a | §17 A (`SCENARIO-BEGIN A`) | weights written while a grant is held keep credit 1; refill to 5:5 | 0 errors in its window; a held grant then a refill (events hold, refill_req) |
| TS-01b | §17 B (`SCENARIO-BEGIN B`) | mid-stream update of #2 to 8 while a grant is held | 0 errors in its window; event upt_hold |
| TS-01c | §17 C (`SCENARIO-BEGIN C`) | priority update in the same cycle as ack | 0 errors in its window; event upt_with_ack |
| TS-01d | §17 D (`SCENARIO-BEGIN D`) | weighted ratio 3 : 9 : 2 per round after the pointer is established | 0 errors in its window; CHK-FAIR closes the rounds (test floor ≥ 5 fairness rounds) |
| TS-01e | §17 E (`SCENARIO-BEGIN E`) | dynamic weight update under load | 0 errors in its window; event reset_to_grant at its start |
| TS-07a..g | `CORNER-BEGIN` idle_ack, single, wrap, all_req, long_idle, held, load_classes | one corner each (§16.2, §6.3) | 0 errors in its window; idle_ack: ack_no_gnt; wrap: wrap; all_req: all_req_grant; long_idle: idle; held: long_hold |
| TS-09a | victim #0, no stalls | tight bound reached exactly | longest wait == STARVE_BOUND |
| TS-09b | victim #0, random 0–2-cycle stalls | stalls are not counted as progress | longest wait still == STARVE_BOUND |
| TS-09c | victim N−2 | the bound is reached for a high-half victim | cg_wait at_bound × hi |
| TS-09d | victims 0 and N−2, k ∈ {0, N−3} followers | waits past every other credit but short of the bound | cg_wait worst_case (lo and hi) |

**Why each test is directed, random or both (method rationale).** Directed where the scenario is a specific sequence the spec names or a bound must be hit exactly; random where the space is a cross of independent choices that directed lists cannot enumerate; both where a directed skeleton guarantees the corner and random fills the space around it.

| TS | Method | Rationale |
|---|---|---|
| TS-01 | Directed | The MAS §17 scenarios are fixed cycle tables; they are replayed exactly, so random stimulus adds nothing. |
| TS-02 | Directed | Every priority value 0..2^PW−1 must be visited with a known share to compare against (CHK-FAIR); an enumeration is complete and shorter than a random search. |
| TS-03 | Directed + random | Saturation (all N requesting) is a fixed load, but the weight mix is random so many weight vectors are compared; the 0/15 alternation is directed because it is the largest share contrast. |
| TS-04 | Directed + random | Random ack percentages cover the back-pressure space; the directed part places held grants on the requestor actually granted and withdraws the others, which random ack rarely produces. |
| TS-05 | Directed + random | Updates coinciding with ack, with a refill and with the winner are timing coincidences that random rarely lines up; they are forced, and random updates fill the rest. |
| TS-06 | Directed + random | Reset in each named context (idle, grant-ack, grant-hold, refill) and single/multi-cycle/glitch kinds are forced; their timing within the run is random. |
| TS-07 | Directed | Each corner (ack while idle, single requestor at every index, wrap N−1 → 0, all requesting, long idle) is one exact sequence. |
| TS-08 / TS-08b | Random (seeded) | Load, weights, ack, updates and resets are independent; their cross is too large for a list. Seeds are logged and replayable. |
| TS-09 | Directed | The starvation bound must be reached exactly (CHK-WORST-WAIT requires equality), which needs the §1.2 construction; random stimulus does not reach it. |
| TS-10 | Directed | 4-state X injection at fixed points (during reset, `rst` X mid-run) with an expected grant list; Icarus has no constrained random here. |
| TS-11 | Directed (negative) | Four named illegal or unsupported parameter sets; each must be rejected before stimulus. |

### 4.1 Seed budget and closure targets

| Item | Target | How it is measured |
|---|---|---|
| Directed tests (TS-01..07, TS-09) | 100 % pass at seed 1 on all 10 configurations | `regress.sh` |
| Hybrid tests (TS-03..TS-06, `tests/hybrid.list`) | Their random portions (weights, loads, ack patterns, reset points) also run over SEEDS = 1 2 3 at N=32 and N=4. Those draws are scalar choices inside a directed skeleton and use `$urandom_range` on the sequence's seeded thread (reproducible per seed); the fully random tests TS-08 / TS-08b draw every item field, including the dense load pattern, through `randomize() with` constraints | `regress.sh` |
| Random tests (TS-08, TS-08b) | 100 % pass over SEEDS = 1 2 3 on every one of the 10 configurations (2 tests × 3 seeds × 10 = 60 runs per RTL). Three seeds per configuration is the regression floor; the sign-off budget before a release is `SEEDS="$(seq 1 20)"` on every configuration. | `regress.sh` |
| Assertions | 0 failures on `fixed_rtl`; every assertion's paired cover hit in the regression | `%Error` count and `wrr_sva_pkg::n_sva_fail` per log; the `SVA-COVER <label> hits=<n>` lines each test prints, unioned over the regression (README lists any cover never hit) |
| Functional coverage | Every covergroup above 0 samples in every test that targets it. Union of the full regression ≥ 95 % per group on the reference RTL; the remaining bins are explained in the README. CHK-COVER events: 100 % of the required events per test. | `FCOV <group> samples= pct=` lines per test; the union is measured at bin level by `scripts/fcov_union.py`, which merges every run's covergroup bins per configuration (`results/evidence/fcov_union.txt`: `FCOV-UNION <cfg> <group> bins_hit= pct=` plus each unhit bin by name); CHK-COVER |
| Checker efficacy | 100 % of mutants killed (`mutate.sh`) | `MUTATION SCORE` line |
| Bugs | Every failure on the shipped RTL traced to a documented bug (BUG-001) | README results |

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-GNT-01/02 | TS-01..TS-09 (every test); also TS-10 | A_GNT_ONEHOT, A_GNT_ID, CHK-GNT-W/ID | cg_grant.cp_gid, x_gid_acked |
| REQ-GNT-03 | TS-01..TS-09 (every test) | A_GNT_REQ, WB_ELIGIBLE, WB_FIRST_ELIGIBLE, CHK-GNT-W | cg_grant.cp_credit and cp_credit_rel (tracked credit of the **observed** winner), cg_wb_req.cp_req_credit |
| REQ-GNT-04 | TS-01..TS-09 (every test); TS-10 (Icarus, 4-state: X4_KNOWN, X4_STATE_KNOWN) | CHK-GNT-W (same-cycle compare), CHK-GNT-X, A_KNOWN, A_KNOWN_IN, A_KNOWN_UPT, A_KNOWN_RST | cg_cycle.cp_event |
| REQ-RR-01 | TS-02, TS-03, TS-07, TS-08; also TS-10 | WB_PTR_ADVANCE, CHK-GNT-W | cg_grant.cp_dist, cp_wrap; WC_PTR_WRAP |
| REQ-RR-02 | TS-01..TS-09 (every test; TS-07 targets the idle/refill corners) | A_WORK_CONSERVE, WB_NO_GRANT_IDLE, CHK-GNT-W | cg_cycle.cp_load_event (refill[] only with credits spent); WC_NO_ELIG_REQ |
| REQ-RR-03 | TS-02, TS-03, TS-04, TS-09; also TS-08 | WB_FIRST_ELIGIBLE, CHK-GNT-W | cg_grant.cp_dist, cp_wrap; WC_FIRST_ELIG_SCAN/WRAP, WC_SKIPPED[i] |
| REQ-CRD-01 | TS-02, TS-03, TS-05; also TS-08 | WB_CREDIT_DEC, CHK-GNT-W, CHK-FAIR | cg_grant.cp_credit (last_credit … max), cp_prio_rel |
| REQ-CRD-02 | TS-01, TS-04, TS-07; also TS-08, TS-10 | A_HOLD_NO_ACK, WB_CREDIT_KEEP, WB_PTR_HOLD | cg_cycle.cp_event grant_hold, cp_event_seq hold_then_ack / long_hold; cg_hold |
| REQ-CRD-03 | TS-01, TS-02, TS-05, TS-08; also TS-07, TS-10 | A_GNT_AFTER_REFILL, WB_REFILL, CHK-GNT-W | cg_cycle.cp_event refill_req / idle, cp_event_seq refill_to_ack / grant_to_refill; cg_refill |
| REQ-WGT-01 | TS-01 (D), TS-02, TS-03, TS-05; also TS-08 | CHK-FAIR | cg_grant.cp_prio_rel (first/mid/last of round per weight class) |
| REQ-LIVE-01 | TS-03, TS-08, **TS-09** | A_LIVE[i], CHK-STARVE, CHK-WORST-WAIT | cg_wait.cp_wait (worst_case and at_bound bins, `illegal_bins starved`); C_LIVE_WAITED[i] |
| REQ-PRI-01 | TS-01, TS-05; also TS-08, TS-10 | WB_PRIO_WRITE, CHK-GNT-W (via refill values) | cg_prio.cp_id, cp_value; WC_PRIO_UPT[i] |
| REQ-PRI-02 | TS-01 (C, E), TS-05; also TS-08 | WB_REFILL (same-cycle update), A_PRIO_ID_RANGE / C_PRIO_ID_MAX | cg_prio.cp_with_ack, x_value_refill; cg_cycle.cp_upt_event, cp_upt_win |
| REQ-RST-01 | TS-01, TS-02, TS-06, TS-08; also TS-10 | A_RST_STATE, WB_RST_VALUES, WB_RST_PTR, CHK-GNT-W | cg_cycle.cp_event reset, cp_load_event reset[], cp_event_seq reset_to_ack / back_to_back_rst; cg_reset.cp_kind single/multi, cp_ctx |
| REQ-RST-02 | TS-06, TS-08b | **WB_SYNC_RST**, CHK-GNT-W (the model ignores the glitch), A_HOLD_NO_ACK, CHK-FAIR | cg_reset.cp_kind.glitch, x_kind_ctx (glitch × each context), cp_upt.dropped_update, cp_ack.ack_ignored; WC_RST_MIDCYCLE |
| REQ-PERF-01 | TS-02, TS-03, TS-08 | A_WORK_CONSERVE, WB_NO_GRANT_IDLE, CHK-GNT-W (a missing grant in an eligible cycle is a same-cycle mismatch) | cg_cycle.cp_event_seq grant_burst, cp_load_event grant_ack[] |
| REQ-PERF-02 | TS-01, TS-02, TS-05, TS-08 | CHK-GNT-W (grant compared in the same cycle as the inputs), A_GNT_AFTER_REFILL | cg_cycle.cp_event_seq refill_to_ack / refill_to_hold |
| REQ-ACK-01 | TS-07, TS-08 | CHK-GNT-W, WB_PTR_HOLD, WB_CREDIT_KEEP | cg_cycle.cp_ack_no_gnt |

## 6. Coverage model

Sampling: every class-based covergroup samples in `wrr_coverage::write()`, once per clock. It reads only the **observed pins** (the monitor item); nothing from the predictor's model is sampled. The round-position context some bins need (each requestor's credit, the weight it was refilled from, the pointer) comes from the coverage component's own tracker, rebuilt from the pins: it applies the observed grant, ack, no-grant (refill) cycles and priority writes with the MAS §6.2 / §6.3 / §10.2 update rules, so a predictor error can neither hide nor create a hit. Nothing is sampled before the first reset sampled high. Illegal bins are kept only for rules the pins alone decide: multi-hot `gnt_w`, `gnt_id` not matching `gnt_w`, a grant to a non-requestor, a wait beyond STARVE_BOUND. Rules that need credit state (grant with no credit, no grant while someone is eligible, credit above its refill value) are correctness checks owned by the scoreboard (CHK-GNT-W, exact compare with the predictor) and the white-box SVA (WB_ELIGIBLE, WB_FIRST_ELIGIBLE, WB_NO_GRANT_IDLE, WB_CREDIT_MAX), not coverage bins. Bin edges derive from N, PRIORITY_W, CREDIT_MAX and STARVE_BOUND. Reset is a named bin everywhere. Verilator ignores `binsof` selections, so crosses that need pruning are folded into single coverpoints whose named bins are the legal cells. `report_phase` prints `FCOV <group> samples=<n> pct=<p>` per group; the bound groups print `FCOV-WB <group> samples=<n> pct=<p>`.

| Group (sample event) | COV IDs | Content | Why |
|---|---|---|---|
| `wrr_cycle_cg` (every cycle) | COV-CYC (-EVENT, -TRANS, -LOAD, -LOADxEV, -UPT, -UPTWIN, -ILLACK, -SHAPE, -IDMATCH) | `cp_event` (idle / grant_ack / grant_hold / refill_req / reset). `cp_event_seq` transitions: refill → ack/hold, reset → ack/hold, hold → ack, hold ×4, grant ×4, grant → refill, hold → reset, reset ×2. `cp_nreq` (0, 1, 2..N-2, N-1, N). `cp_load_event` (legal load × outcome cells only, reset row named). `cp_upt_event` (update in each kind of cycle, including `upt_during_reset`). `cp_upt_win`, `cp_ack_no_gnt`. `cp_gnt_shape` (none / one-hot; `illegal_bins multi_hot`), `cp_gnt_id_match` (`illegal_bins mismatch`). Every bin is classified from the observed `gnt_w`, never from the predictor's expected winner. | Arbiter modes under every load; the update/ack/refill interactions of §5 and §17 |
| `wrr_grant_cg` (each grant shown) | COV-GNT (-ID, -SCAN, -WRAP, -CREDIT, -PRIO, -REL, -ACK, -PRIOxREL, -REQ, -MOVE) | `cp_gid` (each of N), `cp_dist` (0, 1..N/4, N/4+1..N-2, N-1), `cp_wrap`, `cp_credit` (tracked credit of the granted requestor: 1, 2, 3..2^PW−1, 2^PW), `cp_prio` (0, low, high, max), `cp_credit_rel` (first/mid/last of round, single credit), `cp_prio_rel` (weight class × round position, legal cells only), `x_gid_acked` | Rotation and wrap; credit boundaries; the prio × credit space with impossible cells pruned |
| `wrr_prio_cg` (each update) | COV-PRIO (-ID, -VAL, -ACK) | `cp_id` (each of N), `cp_value` (each of 2^PW), `cp_with_ack`, `cp_refill`, `x_value_refill` | Every register and value, including a pending value consumed by a refill |
| `wrr_reset_cg` (each reset or glitch) | COV-RST | `cp_kind` (single-cycle, multi-cycle, glitch), `cp_ctx` (idle / grant_ack / grant_hold / refill), `cp_upt.dropped_update`, `cp_ack.ack_ignored`, `x_kind_ctx` | REQ-RST-01/02: reset from every state, and glitch immunity in every state |
| `wrr_hold_cg` (end of a held grant) | COV-TMP-HOLD, COV-HOLD-LEN, COV-TMP-HOLDxLOAD | `cp_hold` (1, 2–3, 4–15, 16+ cycles), `cp_load` (requestors when the hold ends: one, few, all_but_one, all), `x_hold_load` = cp_hold × cp_load (16 cells) | Back-pressure duration under light and full load: a long hold with every requestor waiting is the case that stretches everyone else's wait |
| `wrr_wait_cg` (each acked grant) | COV-TMP-WAIT, COV-WAIT-WHO, COV-WAITxWEIGHT | `cp_wait` (0, within one pass, within one round, worst case, at_bound = the tight STARVE_BOUND; illegal > STARVE_BOUND), `cp_waiter` (lo/hi half), `x_wait_who` = cp_wait × cp_waiter, `cp_wclass` (the waiter's own weight class), `cp_wait_weight` (folded wait class × weight class: immediate, within_pass and within_round each × zero / low / high / max, plus one beyond_round row for worst_case + at_bound, which TS-09 reaches with a fixed all-max weight pattern) | REQ-LIVE-01 latency distribution, including the TS-09 worst case; the bound does not depend on the waiter's weight, and the cross shows waits of every length for every weight class. AMB-10 maps `immediate` to the §9.2 one-cycle latency |
| `wrr_refill_cg` (each refill after the first) | COV-TMP-REFILL | `cp_spacing` (back-to-back, ≤ N, ≤ N·2^PW, longer) | Refill frequency from sparse to saturated load |
| `wb_state_cg` / `cg_wb_state` (each rising edge out of reset; bound into the DUT by `sva/wrr_wb_sva.sv`) | COV-WB-PTR, -MOVE, -XMOVE, -STEP | `cp_pointer` (every pointer position 0..N−1), `cp_credit_first` / `cp_credit_last` (credit of requestors 0 and N−1: 0, 1, 2..2^PW−1, 2^PW), `cp_ptr_move` (refill / hold / move), `cp_ptr_cls` (pointer at first / inner / last position); crosses `x_ptr_move` = pointer class × move, `x_credit_first_move` / `x_credit_last_move` = wrap neighbours' credit × move; `cp_ptr_step` (register transition between consecutive cycles: hold, +1, wrap N−1 → 0, jump, jump across N−1) | DUT-internal state binned from the RTL registers themselves, independent of the class-based tracker. What each kind of cycle does to the pointer at the wrap boundary, and the pointer's actual register transitions |
| `wb_req_cg` / `cg_wb_req` (each rising edge out of reset, once per requestor; bound) | COV-WB-REQ, -PRIO, -CSTEP | `cp_req_credit` (folded requestor × credit level: spent / last credit / two or more, 3·N bins, so every requestor's counter is seen at every level), `cp_prio_cls` (weight class held in `prio_reg`: zero / low / high / max), `cp_credit_step` (credit_r transition between consecutive cycles: kept, spent (−1), refilled from zero (0 → prio+1), reloaded while not zero) | Per-requestor credit coverage on the RTL counters (not only the wrap neighbours), the weight registers, and the refill transition 0 → prio+1 |

Additions in this revision: the class-based groups read a pin-derived tracker instead of the predictor's state, and the credit-state illegal bins moved to the scoreboard and SVA (sampling note above); `cg_hold` and `cg_wait` gained the load and weight crosses; the bound white-box model gained crosses, pointer and credit transitions, per-requestor credit levels, the `prio_reg` class and sample counts (`cg_wb_req`). The hold-length tracker (`cg_hold`) restarts when the held grant moves to another requestor (event `hold_moved`), so one hold run never spans two requestors. The FCOV lines are also printed from a `final` block (`wrr_coverage::dump_fcov`) when the UVM report phase does not run.

## 7. What could go wrong, and what catches it

| Failure mode | Caught by | Mutant |
|---|---|---|
| Credit not decremented, or decremented without ack; state (pointer, credit) advanced on an unaccepted grant (AMB-09) | WB_CREDIT_DEC / WB_CREDIT_KEEP, WB_PTR_HOLD, A_HOLD_NO_ACK, CHK-FAIR, CHK-GNT-W | M05, M06 |
| Refill uses the stale priority when an update coincides (the `$test$plusargs("bug")` path in the RTL) | WB_REFILL, CHK-GNT-W, CHK-FAIR (TS-05 refill-cycle updates) | M12 (exact), M04 (related) |
| Pointer not advanced, advanced to the wrong index, or not wrapped | WB_PTR_ADVANCE, WB_FIRST_ELIGIBLE, CHK-GNT-W, cp_wrap | M03, M10 |
| Scan skips an eligible requestor (not work-conserving) | WB_NO_GRANT_IDLE, A_WORK_CONSERVE, WB_FIRST_ELIGIBLE, CHK-GNT-W | M11 |
| Grant to a zero-credit or non-requesting requestor | WB_ELIGIBLE, WB_FIRST_ELIGIBLE, A_GNT_REQ, CHK-GNT-W, `cp_obs_req` illegal not_requesting | M02 |
| Grant stuck or lost after a refill | A_GNT_AFTER_REFILL, CHK-GNT-W | – |
| Weight not honoured (off by one: prio vs prio+1) | CHK-FAIR, CHK-GNT-W | M04 |
| Requestor starved | A_LIVE, CHK-STARVE, CHK-WORST-WAIT | – |
| Asynchronous instead of synchronous reset | WB_SYNC_RST, TS-06 glitches (CHK-GNT-W) (BUG-001) | M01 |
| Wrong reset values | WB_RST_VALUES, A_RST_STATE | M08 |
| `gnt_id` inconsistent with `gnt_w` | A_GNT_ID, CHK-GNT-ID | M09 |
| Priority update ignored | WB_PRIO_WRITE, CHK-GNT-W | M07 |
