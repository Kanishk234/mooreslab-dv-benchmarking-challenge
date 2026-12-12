# Serial Data Receiver (`serial_dp`) — Verification Test Plan

Source of truth: **MAS-SERIAL-RX-001 v1.0** (`spec/serial_dp_mas.pdf`), referred to below as "MAS §n".
DUT: `serial_dp` (`serial_dp.sv` + `parity.sv`), ports `clk`, `reset`, `in`, `out_byte[7:0]`, `done`.
The MAS has no registers (MAS §11) and no parameters (MAS §5.3). DATA_WIDTH/PARITY_TYPE in MAS §15 are fixed at 8 and odd.

Everything here traces in one direction: **requirement (REQ) → stimulus (TS / sequence) → observation (monitor) → check (CHK / SVA) → coverage (COV)**.
File references are relative to this `entry/` folder.

## 1. Requirements

| ID | Requirement (spec text paraphrased) | MAS ref |
|---|---|---|
| REQ-FRM-01 | In IDLE the receiver waits for a start bit (`in == 0`). A high line is never taken as a start bit. | §6 FSM, §4.4, §6.1 |
| REQ-FRM-02 | Exactly 8 data bits follow the start bit, one per clock, **LSB first**: the first data bit lands in `out_byte[0]`. | §2.1, §3.2, §5.4, §7.1 |
| REQ-FRM-03 | One parity bit follows D7. | §5.4, §7.1 |
| REQ-FRM-04 | One stop bit (`1`) follows the parity bit. | §4.4, §5.4 |
| REQ-PAR-01 | Parity is **odd** over D0..D7 plus the parity bit (the total number of ones is odd). | §2.1, §4.4, §6.3, §13.1 |
| REQ-OUT-01 | A frame with a valid start bit, odd parity and stop = 1 produces `done` with `out_byte` equal to the received byte. | §5.2, §6 (STOP→IDLE "Valid Byte: done asserted"), §17 |
| REQ-OUT-02 | `done` is high for exactly one clock per valid byte. There are no duplicate pulses. | §3.2, §5.4 |
| REQ-OUT-03 | Outputs are never unknown after reset. | §5.2 (implied), §18.1 |
| REQ-OUT-04 | `out_byte` is latched when the stop bit of a valid frame is verified: it changes only on the edge that raises `done` and holds the last valid byte between pulses, including during and after invalid frames. Its reset value is not specified. **Provisional** (AMB-05 reading, waiver W-04, query Q-04): its two hold checks, CHK-SB-HOLD and A_OUT_STABLE, are reported under VERDICT-SPLIT AMB-05. | §7.1, §5.2, §17 (AMB-05) |
| REQ-TIM-01 | Fixed latency, one reference edge used throughout this plan: the clock edge that samples the start bit is edge 0. D0..D7 are sampled on edges 1..8, parity on edge 9 and the stop bit on edge 10, and edge 10 also raises `done`, so `done` is high in the cycle right after the stop bit, 10 clocks after the start-bit sample. A concurrent assertion samples that `done` on edge 11, so A_DONE_START looks 11 samples back to the start bit; it is the same timing. | §5.4, §9.2, §12.2, §17 waveform |
| REQ-TIM-02 | Back-to-back frames are accepted. A new start bit may immediately follow a good stop bit (throughput is one byte per frame time). | §12.1, §6 (STOP→IDLE) |
| REQ-ERR-01 | A parity failure discards the byte: no `done`. | §8.3, §13.3, §17 |
| REQ-ERR-02 | A stop bit of 0 discards the byte: no `done`. | §8.3, §13.3, §17 |
| REQ-ERR-03 | After an invalid frame (stop = 0 **or** bad parity) the FSM goes to WAIT_STOP. | §6 diagram (STOP → WAIT_STOP) |
| REQ-ERR-04 | WAIT_STOP stays until the line is high, then returns to IDLE. While the line stays low, no start bit is taken. | §6 diagram, §6.1 |
| REQ-RST-01 | Reset is active-high and synchronous. On reset the FSM enters IDLE and `done` is low. | §5.2, §10.2, §10.3 |
| REQ-RST-02 | Reset in any phase of a frame abandons that frame. No `done` is produced for it. | §10.3, §8.3 |
| REQ-RST-03 | After reset the receiver accepts the next frame normally, including one whose start bit immediately follows reset. | §10.3 |

### 1.1 Spec ambiguities and how this plan resolves them

Status values: **Closed (DV decision)** = the conflict is decided by the rule below, the decision is recorded with its evidence, and the checks enforce it; **Closed** = no decision needed (the reading follows from unambiguous MAS text or is a non-checkable detail); **Provisional** = the MAS supports more than one reading, DV has chosen one by the rule below and the checks enforce it, but the MAS owner has not ratified it (an open Q row in §1.3); the checks that depend on it are listed, and their failures are counted apart from the unambiguous checks in every run (VERDICT-SPLIT, §1.3). Owner = who may still override the decision. Every decision is enforced by named checks, so an override maps to a known set of edits.

**Decision rule** (applied in this order): (1) a reading that satisfies *every* MAS statement wins outright; (2) otherwise, explicit normative I/O statements (port timing, latency, waveforms) win over the state diagram, which describes one implementation; (3) where the diagram is the *only* statement on a behavior, it is normative. AMB-01, AMB-02, AMB-04 and AMB-05 are decided below; the evidence for each is in §1.2.

| ID | Ambiguity | Resolution used by predictor and checks | Owner | Status | Checks that depend on it |
|---|---|---|---|---|---|
| AMB-01 | The §6 diagram has a START state ("next clock") between IDLE and DATA. §5.4, §9.2, §12.2 and the §17 waveform show a 1-clock start bit, data immediately after it, and `done` 10 clocks after the start-bit sample (REQ-TIM-01). A literal START cycle that ignores `in` would need a 2-clock start bit. | The I/O timing statements (§5.4/§9.2/§12.2/§17) win. D0 is the sample right after the start bit, and `done` follows the stop bit by one clock. The shipped RTL violates this (BUG-001). | DV decision (rule 2; MAS author may override) | **Provisional** (DV decision enforced; Q-01 open), see §1.2 | predictor timing, A_DONE_START, A_VALID_FRAME_DONE, WB_FRAME_TIMING |
| AMB-02 | §5.4 says "10 cycles (1 start + 8 data + 1 parity + 1 stop)", but those bits add up to 11. | A frame is 11 bit-times. "10 cycles" is the latency from the start-bit sample edge to the edge that raises `done` (REQ-TIM-01). The minimum spacing between `done` pulses is 11. | DV decision (rules 1 and 2) | **Closed (DV decision)**, see §1.2 | A_DONE_PULSE, cp_spacing `too_close`, CHK-SB-SPACING |
| AMB-03 | §6.2 says "8-bit left-shifting register", while §2.1/§3.2 say LSB-first. | The LSB-first contract is checked (`out_byte[0]` = first data bit). The shift direction is an implementation detail. | Verification lead | Closed | CHK-SB-DATA, A_DONE_DATA |
| AMB-04 | Only the diagram defines behavior after a parity error with a good stop bit (→ WAIT_STOP). With a back-to-back next frame, this means the next start bit is not taken. | The diagram is modeled literally (REQ-ERR-03). The shipped RTL returns straight to IDLE (BUG-002). The alternative reading is runnable (`+AMB04_IDLE`) and `scripts/amb_check.sh` shows BUG-002 is exactly this arc. | DV decision (rule 3) | **Provisional** (DV decision enforced; Q-03 open), see §1.2 | predictor P_WAIT_STOP, WB_STOP_PERR, A_DONE_ONLY_VALID |
| AMB-05 | `out_byte` outside the `done` cycle: §17 hatches it (don't care), §7.1 says "out_byte latched when STOP bit is verified" and §5.2 "Parallel byte output after successful reception". The RTL uses `out_byte` itself as the shift register (cleared in START, shifted in DATA), so it shows partial data during a frame and keeps the partial value after an invalid frame. The reset value is not specified. | Rule 1: a held `out_byte` (loaded only on the edge that raises `done`, unchanged until the next valid byte) satisfies **every** statement: §7.1 "latched", §5.2 "after successful reception", and §17, whose don't-care cycles allow any value including a held one. The don't-care reading fails §7.1. So `out_byte` is checked in the `done` cycle (value) **and** in every other cycle (it must not change): REQ-OUT-04. The shipped RTL violates it (BUG-003). Only the reset value stays unchecked (not specified): the first value after reset is the hold reference. The §17-only reading is runnable (`+AMB05_DONTCARE`) and `scripts/amb_check.sh` cases E/F show BUG-003 is exactly this property. | DV decision (rule 1; MAS author may override) | **Provisional** (DV decision enforced; Q-04 open), see §1.2; waiver W-04 | CHK-SB-DATA, A_DONE_DATA, A_KNOWN_DATA (done cycles); CHK-SB-HOLD, A_OUT_STABLE (between done pulses); covers C_OUT_CHANGED, C_OUT_HELD_INVALID |
| AMB-06 | §8.1/§16.2 mention internal error flags and an FSM debug output, but no ports exist for them (§5.2). | Two parts. (a) FSM state: the RTL has a `state` register (six states), observed white-box through `bind` (sva/serial_dp_wb_sva.sv, cov/serial_fsm_cov.sv). (b) Error flags: the RTL has **no** error-flag nets at all (serial_dp.sv declares only `state`, `bit_count`, `parity_reset` and the parity module's `odd`), so §16.2's flags cannot be checked, not even white-box; the discrepancy is raised to the MAS and RTL owners as ISSUE-001. The proxy is the error decision itself: the STOP-state verdict {stop bit, parity} (cg_fsm.cp_stop_decision) and the STOP → WAIT_STOP arc it must cause (WB_STOP_BAD, cg_fsm.cp_stop_arc). | DV decision (MAS author may add ports) | (a) **Closed (DV decision)**, white-box. (b) **Waived** (W-05): nothing to check until a MAS revision adds the flags; a flag port would get a port-level check | (a) WB_* assertions, cg_fsm; (b) proxy WB_STOP_BAD, cp_stop_decision, cp_stop_arc |
| AMB-07 | §10.2 gives no minimum reset width. | One sampled edge with `reset` high is a full reset. Widths of 1, 2–3 and ≥4 cycles are all exercised (cg_reset.cp_rst_len). | DV decision (rule 1: §10.2 defines a synchronous reset, i.e. one sampled edge) | **Closed (DV decision)** | A_RST_DONE, WB_RST_IDLE, CHK-SB-RESET |

### 1.2 Decision records for AMB-01, AMB-02, AMB-04, AMB-05

**AMB-01: START state vs a 1-clock start bit.** Statements for a 1-clock start bit with D0 in the next clock: the §17 waveforms (data bits follow the start bit directly; `done` pulses in the cycle after the stop bit, `out_byte = 0x4b`); §5.4 "Data is captured over 10 cycles"; §9.2 "10 cycles from start to done signal"; §12.2 "Fixed latency: 10 cycles"; §12.1 "1 byte every 10 cycles". Statements for a separate START clock: the §6 diagram (IDLE → START → DATA, "next clock") and §6.1 "START: Validates start bit". No reading satisfies both groups. A START clock that ignores `in` needs a 2-clock start bit, which no waveform shows and which breaks every latency statement. *Decision (rule 2):* the waveforms and the four timing statements win. The start bit is validated by the IDLE → START transition (`in == 0` sampled in IDLE), and the START clock samples D0. This keeps the diagram's state sequence and changes only what START samples. *Consequence:* BUG-001 stands. The reference fix implements exactly this (`[FIX BUG-001]`: START shifts `in`) and passes every test.

**AMB-02: "10 cycles (1 start + 8 data + 1 parity + 1 stop)".** The parenthesis counts 11 bit-times, and §12.1 says "1 byte every 10 cycles". *Decision (rule 1 for latency, rule 2 for throughput):*
- **Latency.** The frame is 11 bit-times on the line (the frame definition in §2.1/§4.4 and §17: start, 8 data, parity, stop). "10 cycles" is the latency from the start-bit sample edge (edge 0) to the edge that raises `done` (edge 10, which also samples the stop bit; REQ-TIM-01). Under that reading §5.4, §9.2, §12.2 and §17 all agree, and only the parenthetical sum is an arithmetic slip.
- **Throughput.** An 11-bit frame cannot be received every 10 clocks, so the sustained back-to-back rate is one byte per 11 clocks, and §12.1 is read as nominal.

*Checks:* the exact latency is checked on every frame (CHK-SB-DATA timing, A_VALID_FRAME_DONE, WB_FRAME_TIMING). The 11-clock minimum `done` spacing is checked by A_DONE_PULSE, CHK-SB-SPACING and CHK-TIM-MINSPACE (a spec bound that needs no prediction) and covered by cp_spacing (TS-05 runs frames back to back at exactly 11 clocks).

**AMB-04: parity error with a good stop bit.** §8.3 and §13.3 say only that the data is discarded, which both readings satisfy; no text says which state follows. The §6 diagram is the only statement: STOP → WAIT_STOP on `in == 0 or odd_parity == 0`. *Decision (rule 3):* the diagram is normative, so the frame goes to WAIT_STOP, which exits on the next high line. *Observable effect:* with any idle bit after the frame both readings behave the same; they differ only when the next start bit follows the stop bit with no gap (TS-06, TS-09 back-to-back items), where the spec FSM does not take that start bit. *Evidence that the decision is the whole story:* `bash scripts/amb_check.sh` runs all 9 tests (seed 1) four ways. Measured:
- **A.** Fixed RTL, diagram reading: **11/11 pass**.
- **B.** Fixed RTL, `+AMB04_IDLE`: **6 fail** (smoke, parity_err, err_recovery, reset_wait, line_noise, random). The tests distinguish the two readings.
- **C.** Fixed RTL with BUG-002 re-inserted, diagram reading: **the same 6 fail**.
- **D.** Fixed RTL with BUG-002 re-inserted, `+AMB04_IDLE`: **zero checker failures** in all 11 tests (no scoreboard, timing or SVA error; every byte matched). The one non-pass is TS-03's required-cover gate: `WC_WAIT_EXIT` is never hit, because under that reading a parity error with a good stop bit never enters WAIT_STOP.

So BUG-002 differs from the spec model on this one arc and nowhere else.

If the spec owner chose the RTL behavior, `+AMB04_IDLE` would become the default. No other check changes.

**AMB-05: `out_byte` outside the `done` cycle.** The statements:
- §17: in both waveforms `out_byte` is hatched (don't care) in every cycle except the `done` cycle, where it shows `4b` / `62`.
- §7.1: "out_byte latched when STOP bit is verified".
- §5.2: "Parallel byte output after successful reception".

*Decision (rule 1):* a latched output satisfies all three. It changes only on the edge that raises `done` (§7.1: the stop bit has just been verified), it presents the received byte from then on (§5.2), and a held value is one of the values §17's don't-care cycles allow. The don't-care reading (any value outside `done`) contradicts "latched" in §7.1, so rule 1 decides for the hold reading without needing rule 2. This is REQ-OUT-04, checked twice: CHK-SB-HOLD in the scoreboard (against the predictor's last accepted byte) and A_OUT_STABLE in the port SVA (`!$past(reset) && $changed(out_byte) |-> done`), with antecedent covers C_OUT_CHANGED and C_OUT_HELD_INVALID (the hold exercised across an invalid frame). The reset value is not specified anywhere, so the first value after reset is taken as the hold reference and is not itself checked. *Consequence:* the RTL uses `out_byte` as its shift register, so partial bytes are visible during every frame and after an invalid frame: BUG-003. The reference fix (`[FIX BUG-003]` in `dut_bugs/fixed_rtl/serial_dp.sv`) shifts into an internal register and loads `out_byte` together with `done`; it passes every test.

*Evidence that the decision is the whole story:* `bash scripts/amb_check.sh` also runs the fixed RTL with BUG-003 re-inserted (mutant M12) two ways. **E** (default, hold reading): every test fails, and A_OUT_STABLE / CHK-SB-HOLD are the only checks that fire. **F** (`+AMB05_DONTCARE`, the §17-only reading): every test passes. So BUG-003 differs from the spec model in exactly the hold property; if the owner chose the don't-care reading, `+AMB05_DONTCARE` would become the default and nothing else would change.

### 1.3 Spec-owner questions and waivers

The decision records above are the questions for the MAS owner. No answer or erratum is available to this entry. Each item is therefore signed off under a waiver: a DV decision, written down, that names its rationale, the checks that depend on it, and what reopens it. A run on an alternative reading (`+AMB04_IDLE`, `+AMB05_DONTCARE`) is an ambiguity study, run by `scripts/amb_check.sh`, and is never a sign-off run: `+AMB04_IDLE` without `+AMB04_ACK` fails on purpose (AMB04-ALT), and `+AMB05_DONTCARE` switches off a requirement check (CHK-SB-HOLD, A_OUT_STABLE).

| Waiver | Item | Decision signed off | Rationale | Checks that depend on it | Reopened by | Effect if the owner overrides | MAS-owner sign-off |
|---|---|---|---|---|---|---|---|
| W-01 | AMB-01 | **Provisional:** D0 is sampled in the START clock; `done` 10 clocks after the start-bit sample (REQ-TIM-01) | Rule 2: §5.4, §9.2, §12.2 and §17 agree; only the diagram's START label disagrees | predictor timing, A_DONE_START, A_VALID_FRAME_DONE, WB_FRAME_TIMING | an owner answer or a MAS erratum on §6 / §17 | predictor timing and WB_FRAME_TIMING move by one clock; BUG-001 is withdrawn | **Open**: Q-01 unanswered (answer, date, erratum ID go here) |
| W-02 | AMB-02 | Frame = 11 bit-times. Latency 10 clocks (start-bit sample edge to the edge that raises `done`, REQ-TIM-01). Sustained rate 1 byte / 11 clocks; §12.1's "10 cycles" read as nominal; the literal reading is executed as `scripts/amb_check.sh` case G (`+TPUT10_ASWRITTEN`), where the spec-correct RTL fails only TPUT10-ASWRITTEN, so §12.1 as written is unsatisfiable and is raised as spec erratum request ISSUE-002 (`dut_bugs/ISSUE-002_throughput_10_cycles_unsatisfiable.md`) | Rule 1 for latency (every latency statement agrees). Rule 2 for throughput: an 11-bit frame cannot repeat every 10 clocks, so 10 is unreachable by any RTL | A_DONE_PULSE (min spacing 11), CHK-SB-SPACING, CHK-TIM-MINSPACE, cg_out.cp_spacing `too_close` illegal bin, TS-05 | an owner answer giving a different frame length or bit time | the spacing constant in A_DONE_PULSE, the predictor and cp_spacing changes; no test changes | **Open**: Q-02 unanswered (answer, date, erratum ID go here) |
| W-03 | AMB-04 | **Provisional:** parity error with good stop bit → WAIT_STOP (diagram) | Rule 3: the diagram is the only statement on this arc | predictor P_WAIT_STOP, WB_STOP_PERR, A_DONE_ONLY_VALID, TS-06 golden bytes | an owner answer choosing STOP → IDLE | `+AMB04_IDLE` becomes the default and BUG-002 is withdrawn (amb_check case D shows nothing else changes) | **Open**: Q-03 unanswered (answer, date, erratum ID go here) |
| W-04 | AMB-05 | **Provisional:** `out_byte` is latched on `done` and held between pulses; reset value unchecked by default (a ruled value is checked with `+OUT_RST_VAL=<hex>`, CHK-SB-RSTVAL, no code change) | Rule 1: the only reading that meets §7.1, §5.2 and §17 together | CHK-SB-HOLD, A_OUT_STABLE, CHK-SB-DATA, A_DONE_DATA, A_KNOWN_DATA | an owner answer declaring `out_byte` don't-care outside `done` | `+AMB05_DONTCARE` becomes the default and BUG-003 is withdrawn (amb_check case F shows nothing else changes) | **Open**: Q-04 unanswered (answer, date, erratum ID go here) |
| W-05 | AMB-06, AMB-07 | The FSM state is checked white-box; the §16.2 error flags, which the RTL does not implement (raised as ISSUE-001, `dut_bugs/ISSUE-001_error_flags_in_mas_not_implemented.md`), are checked only through their proxy, the STOP → WAIT_STOP decision; one sampled reset edge is a full reset | No ports exist (§5.2) and no flag nets exist in the RTL; §10.2 defines a synchronous reset | WB_*, cg_fsm, A_RST_DONE, cg_reset.cp_rst_len | a MAS revision adding ports or a minimum reset width | port-level checks are added for any new port; a minimum width adds a reset-length assertion | **Open**: Q-05 unanswered (answer, date, erratum ID go here) |

When an owner answer arrives, record it in the MAS-owner sign-off column (answer, date, erratum ID), make the one change named in the "Effect if the owner overrides" column, and rerun the regression and `scripts/amb_check.sh`.

**Sign-off status.** DV sign-off: complete, under waivers W-01..W-05. Final sign-off with the MAS owner: **open**, gated on Q-01..Q-05 below. The gate closes only when every Q row has an answer and the change it implies has been applied and regressed. What the gate can change is bounded. For Q-03 and Q-04, `scripts/amb_check.sh` runs the alternative reading and shows that it moves only the checks in that waiver's row and the verdict on one bug report (BUG-002, BUG-003). For Q-01 the change is the one-clock shift named in W-01 (the predictor's timing and WB_FRAME_TIMING, and the BUG-001 verdict). Q-02 changes no check, since every RTL meets the 11-clock rate, and Q-05 only adds checks for any new port. Every other requirement, check and coverage point is independent of the answers.

**Provisional verdicts are reported separately.** Every run prints one `VERDICT-SPLIT spec_unambiguous=<n> provisional AMB-01=<n> AMB-04=<n> AMB-05=<n>` line (`serial_base_test::report_phase`). The provisional counts are the failures of the checks that rest only on an unratified reading: AMB-01, WB_FRAME_TIMING (W-01); AMB-04, WB_STOP_PERR (W-03; split from WB_STOP_BAD so the stop-bit rule stays unambiguous); AMB-05 / REQ-OUT-04, A_OUT_STABLE and CHK-SB-HOLD (W-04). `spec_unambiguous` counts every other UVM error and SVA failure. Both still fail the run, so the waivers keep their force, but a reader can see at once which verdicts an owner answer could change. `scripts/regress.sh` totals the line over the regression (VERDICT-SPLIT TOTAL). Each reported bug depends on one provisional reading, as the "Effect if the owner overrides" column above states: BUG-001 on AMB-01 (W-01), BUG-002 on AMB-04 (W-03), BUG-003 on AMB-05 (W-04). The split therefore names exactly which verdicts an owner answer could withdraw. On the shipped RTL a run stops at the first illegal coverage bin (Verilator `$stop`), before `report_phase`, so those logs carry no VERDICT-SPLIT line (`VERDICT-SPLIT TOTAL [0 runs]` in `results/evidence/regress_baseline.txt`); the first failing check of each run is listed there instead.

**Queries and erratum requests for the MAS owner.** Each decision record in §1.2 is written as one query below, ready to send. No answer has been received, so every waiver above stays in force; the Answer column is filled in, with date and erratum ID, when one arrives.

| Query | Item | Question for the MAS owner | Erratum requested | Owner ruling (answer, date, erratum ID) | Sign-off gate: work required once answered |
|---|---|---|---|---|---|
| Q-01 | AMB-01, W-01 | Is the §6 START state a 1-clock start-bit sample with D0 on the next edge (as §5.4, §9.2, §12.2 and §17 show), or a separate clock that needs a 2-clock start bit? | §6: relabel START or state that it samples the start bit | none yet (**gate open**) | If START is a separate clock: shift predictor and WB_FRAME_TIMING by one clock, withdraw BUG-001, rerun regress.sh. Otherwise close W-01 as is |
| Q-02 | AMB-02, W-02 | §5.4 says "10 cycles (1 start + 8 data + 1 parity + 1 stop)", which sums to 11, and §12.1 says "1 byte every 10 cycles". Is the latency 10 clocks from the start-bit sample (REQ-TIM-01) and the sustained rate 1 byte per 11 clocks? | §5.4: correct the parenthetical sum; §12.1: state the throughput as 1 byte per 11 clocks (frame time) Erratum request with executed evidence: ISSUE-002 (case G of `scripts/amb_check.sh`). | none yet (**gate open**) | No check changes (every RTL meets 11 clocks); record the ruling and close W-02 |
| Q-03 | AMB-04, W-03 | After a parity error with a good stop bit, does the FSM go to WAIT_STOP (the §6 arc) or straight to IDLE? | §6 / §8.3: name the state that follows a parity error | none yet (**gate open**) | If IDLE: make `+AMB04_IDLE` the default, withdraw BUG-002, rerun regress.sh and amb_check.sh. Otherwise close W-03 |
| Q-04 | AMB-05, W-04 | Must `out_byte` hold the last valid byte between `done` pulses (§7.1, §5.2), or is it don't-care outside `done` (§17 hatching)? And what is its reset value? | §17: replace the hatching with the held value, or §7.1: drop "latched" | none yet (**gate open**) | If don't-care: make `+AMB05_DONTCARE` the default, withdraw BUG-003, rerun regress.sh and amb_check.sh. Otherwise close W-04. If a reset value is given: pass `+OUT_RST_VAL=<value>` in regress.sh (CHK-SB-RSTVAL) and rerun |
| Q-05 | AMB-06, AMB-07, W-05 | Should the error flags or FSM state be ports, and is there a minimum reset width? | §5.2 / §10.2: list the ports and the reset width | none yet (**gate open**) | For each new port: add a port check and coverpoint; for a minimum width: add a reset-length assertion; rerun regress.sh. Otherwise close W-05 |

### 1.4 Feature model

Each requirement belongs to one feature of the MAS. The feature → requirement → test model is generated from this section and `testplan_tests.csv` by `scripts/gen_feature_model.py` into **`feature_model/feature_model.json`** and, as readable tables, **`feature_model/feature_model.md`** (both under `feature_model/`). `testplan_tests.csv` carries a `Related_Feature` column that lists, for each test, every feature it exercises together with the individual requirement IDs behind it (for example `FEAT-OUT: REQ-OUT-01 REQ-OUT-04`), so tooling can join tests to features or to single requirements. `scripts/check_docs.sh` fails if that column names an ID this plan does not define. The same model is published as JSON, `feature_model/feature_model.json` (features, each with its requirements, their statements, MAS sections, tests, checks and coverage; and tests, each with its feature and requirement links). `scripts/gen_feature_model.py` generates it from this table, the §1 requirement table, the §5 traceability table and the CSV; it fails if a requirement belongs to no feature or to two, and `scripts/check_docs.sh` fails if the JSON is out of date. Priority: P1 = the byte contract (framing, parity, output, errors, reset), which any failure breaks for every user; P2 = timing figures (latency and throughput), checked exactly but carrying the open MAS erratum ISSUE-002. The model is anchored to the MAS, not only to this plan: `feature_model/mas_index.txt` transcribes the MAS table of contents (all 21 sections), and the generator fails unless every section is cited by a feature above or carries a stated reason why it has nothing to verify (for example §11, no registers; §16.2, error flags not implemented, ISSUE-001). The resulting MAS-section → feature table is part of the generated model.

| Feature | Description | MAS sections | Requirements | Priority |
|---|---|---|---|---|
| FEAT-FRM | Serial frame reception: start bit, 8 data bits LSB first, parity bit, stop bit | §2.1, §3.2, §4.4, §5.4, §6, §7.1 | REQ-FRM-01..04 | P1 |
| FEAT-PAR | Odd parity check over D0..D7 and the parity bit | §2.1, §4.4, §6.3, §13.1 | REQ-PAR-01 | P1 |
| FEAT-OUT | Parallel output: `out_byte` latched with a one-clock `done`, never unknown after reset | §3.2, §5.2, §5.4, §7.1, §17, §18.1 | REQ-OUT-01..04 | P1 |
| FEAT-TIM | Fixed latency and back-to-back throughput | §5.4, §9.2, §12.1, §12.2, §17 | REQ-TIM-01..02 | P2 |
| FEAT-ERR | Error handling: parity and stop errors discard the byte, WAIT_STOP recovery | §6, §6.1, §8.3, §13.3, §17 | REQ-ERR-01..04 | P1 |
| FEAT-RST | Synchronous active-high reset from any state | §5.2, §8.3, §10.2, §10.3 | REQ-RST-01..03 | P1 |

## 2. Verification environment (where each function lives)

| Role | Component | File |
|---|---|---|
| Input agent | `serial_in_agent`: sequencer + driver when active (default), input monitor always; passive mode (`is_active = UVM_PASSIVE`) builds the monitor only | tb/serial_in_agent.sv |
| Driver | `serial_driver`: one bit per clock, LSB first, drives 1 ns after the edge; power-on reset; mid-frame reset injection; line breaks | tb/serial_driver.sv |
| Input monitor | `serial_in_monitor`: samples `reset`/`in` at every edge (`#1step`) → `line_ap`; frames bytes for coverage → `frame_ap`; sub-cycle reset glitches → `glitch_ap`; triggers the global `reset_asserted` event on the first edge of every reset pulse | tb/serial_in_monitor.sv |
| Output agent | `serial_out_agent`: always passive (the DUT drives `done`/`out_byte`), output monitor only | tb/serial_out_agent.sv |
| Output monitor | `serial_out_monitor`: samples `done`/`out_byte` at every edge → one item per `done` cycle, with spacing (`ap`), and one 4-state port sample per edge (`obyte_ap`) | tb/serial_out_monitor.sv |
| Predictor | `serial_predictor`: cycle-accurate spec FSM written only from the MAS, states IDLE/DATA/PARITY/STOP/WAIT_STOP plus UNKNOWN (after an X/Z input, CHK-SB-XIN). MAS §6.1 lists six states including START; under AMB-01 (W-01) the start bit is the one IDLE sample that sees `in == 0`, so the predictor has no START state and the DUT's START cycle lines up with the predictor's first DATA sample (checked by WB_FRAME_TIMING) | tb/serial_predictor.sv |
| Scoreboard | `serial_scoreboard`: exact-cycle compare of each `done`, plus missing/unexpected/data/reset-flush/drain/accounting/non-vacuous checks; reset arrives on two paths, the global `reset_asserted` event and the in-band line sample (CHK-SB-RSTEVT) | tb/serial_scoreboard.sv |
| Output checker | `serial_out_checker`: the output port between `done` pulses, against its own copy of the predictions (`pred.exp_ap`) and the per-edge port sample (`obyte_ap`): CHK-SB-HOLD, CHK-SB-XDONE, CHK-HOLD-VACUOUS, its own prediction accounting (CHK-OC-ACCOUNT) and both reset paths | tb/serial_out_checker.sv |
| Timing checker | `serial_timing_checker`: when dones happen, with two oracles of its own: the predictor's spacing (`pred.exp_ap`, CHK-SB-SPACING) and the input monitor's pin framer (`frame_ap`: a valid frame with its start bit at S owes `done` at S+11, CHK-TIM-LATENCY); the 11-cycle minimum done spacing (CHK-TIM-MINSPACE), its own accounting and non-vacuity (CHK-TIM-ACCOUNT, CHK-TIM-NONVACUOUS), TPUT10-ASWRITTEN (study) | tb/serial_timing_checker.sv |
| Port assertions | `serial_if_sva`: black-box frame rules on `done`/`out_byte` (start, stop, parity, data, valid frame ⇔ done), forward rules read the spec FSM from `serial_spec_ref` | sva/serial_if_sva.sv |
| Reset assertions | `serial_rst_sva`: black-box reset rules on the port (A_RST_DONE, A_RST_NO_EARLY_DONE) and the reset covers | sva/serial_rst_sva.sv |
| Output assertions | `serial_out_sva`: black-box output-port rules (A_DONE_PULSE, A_OUT_STABLE) and their covers | sva/serial_out_sva.sv |
| SVA golden model | `serial_spec_ref`: the single SVA model of the MAS §6 FSM (spec-only, clk/reset/in). Tier 1 uses it for A_VALID_FRAME_DONE / A_DONE_ONLY_VALID; Tier 2 uses it for WB_FRAME_TIMING. Neither tier restates the frame timing or the accept rule: Tier 1 owns when `done` may and must rise and what `out_byte` carries, Tier 2 owns which DUT state took each step | sva/serial_spec_ref.sv |
| SVA bookkeeping | `serial_sva_pkg`: failure counter for the UVM verdict, cover hit counts | tb/serial_sva_pkg.sv |
| FSM assertions | `serial_dp_wb_sva`: white-box, bound into `serial_dp`: every MAS §6 arc, reset, encoding contract | sva/serial_dp_wb_sva.sv |
| Datapath assertions | `serial_dp_datapath_sva`: white-box, bound into `serial_dp`: parity/stop sampled on the spec cycle (WB_FRAME_TIMING, via `serial_spec_ref`), bit counter, parity model, done source | sva/serial_dp_datapath_sva.sv |
| Coverage | Four subscriber components, one file each, each with its own sampling event, counter and FCOV line: `serial_frame_cov` (`cg_frame`, completed frames; cov/serial_frame_cov.sv), `serial_reset_cov` (`cg_reset`, sampled reset pulses; cov/serial_reset_cov.sv), `serial_glitch_cov` (`cg_glitch`, sub-cycle reset glitches; cov/serial_glitch_cov.sv), `serial_out_cov` (`cg_out`, `done` pulses; cov/serial_out_cov.sv); shared exclusions and helpers in cov/serial_cov_common.svh. `cg_fsm` is the white-box FSM model bound into `serial_dp` | cov/serial_*_cov.sv, cov/serial_fsm_cov.sv |
| Tests | `serial_*_test` + sequences | tests/serial_tests.sv, tests/serial_seq_lib.sv |

## 3. Checks

| Check ID | What fails it | Where |
|---|---|---|
| CHK-SB-DATA | `done` at the predicted cycle with the wrong `out_byte` | serial_scoreboard.sv `write_act` |
| CHK-SB-XDATA | `done` with an X/Z bit on `out_byte` (the output item is 4-state; 4-state simulators only, REQ-OUT-03) | serial_scoreboard.sv `write_act` |
| CHK-SB-XDONE | `done` itself X/Z out of reset (4-state simulators only, REQ-OUT-03); without it an X `done` would never produce a done item. The output monitor publishes the 4-state `done` of every edge (`obyte_ap`); the output checker judges it | serial_out_checker.sv `write_oc_obyte` |
| CHK-SB-UNEXPECTED | `done` when the model predicts none: a corrupt byte was accepted, a duplicate or extended pulse, early `done`, or `done` from an aborted frame | `write_act` |
| CHK-SB-MISSING | A predicted `done` that did not occur in its exact cycle: lost byte, or late `done` | `write_tick` / `write_act` |
| CHK-SB-SPACING | (serial_timing_checker) A matched `done` whose spacing from the previous `done` differs from the spec model (cadence, restart after reset). Secondary diagnostic: the exact-cycle compare already fails a mistimed `done`; this check names the cadence symptom (MAS §12.1, AMB-02). Skipped for the first `done` after a CHK-SB-MISSING or CHK-SB-UNEXPECTED, where the two sides count from different previous `done`s and the mismatch would only repeat that error | `write_act` |
| CHK-SB-HOLD | `out_byte` changes in a cycle without `done` (REQ-OUT-04, MAS §7.1): partial byte visible during a frame, or the held byte overwritten by an invalid frame. Black-box, in `serial_out_checker`: the output monitor publishes one `out_byte` sample per edge (`obyte_ap`), the predictor publishes each predicted `done` (`exp_ap`), and between `done` pulses the checker requires `out_byte` to equal the predictor's byte for the last predicted `done` (before the first `done` after reset, the first out-of-reset value: the reset value is not specified, AMB-05). The reference is never taken from the DUT otherwise: after an unexpected `done` (CHK-SB-UNEXPECTED) and after a hold error it stays the predictor's last accepted byte. One error per wrong change: a wrong value that persists is reported once. CHK-HOLD-VACUOUS fails a run that sampled the port but checked no hold cycle | serial_out_checker.sv `write_oc_obyte` |
| CHK-SB-RESET | Reset flush: predictions for cycles after a reset sample are cancelled and logged; any that the DUT still produces then fail as CHK-SB-UNEXPECTED | `write_tick` |
| CHK-SB-DRAIN | A prediction that was due (its cycle at or before the last sampled edge) and never seen at end of test: a DUT failure | `check_phase` |
| CHK-SB-DRAIN-NOTDUE | A prediction not yet due when the test ended: the sequence stopped before the frame could complete (test construction error, reported under its own ID so it is never read as a DUT bug; every sequence ends with `drain()`, 16 idle bit-times). Fails the run | `check_phase` |
| CHK-SB-ACCOUNT | Predictions ≠ matched + data errors + missing + flushed + pending (bookkeeping integrity) | `check_phase` |
| CHK-SB-RSTEVT | The number of reset pulses seen through the global `uvm_event_pool` event `reset_asserted` (triggered by the input monitor on the first edge of each pulse, before that edge's analysis writes; a `serial_reset_evt_cb` callback runs the flush inside `trigger()`) differs from the number seen in-band in the line samples. Checked in the scoreboard, the output checker and the timing checker | `check_phase` of all three |
| CHK-OC-ACCOUNT | Output checker bookkeeping: predictions it received ≠ adopted as hold reference + due on a reset edge + passed without a `done` (CHK-SB-MISSING in the scoreboard) + flushed by reset + pending, so the checker is self-accounting when reused alone | serial_out_checker.sv `check_phase` |
| CHK-SB-RSTVAL | Opt-in (`+OUT_RST_VAL=<hex>`): the first out-of-reset `out_byte` differs from the given value. The MAS gives no reset value (AMB-05, Q-04), so by default the first sample after reset is adopted as the hold reference; once Q-04 is answered with a value, the plusarg makes that reference spec-predicted instead, with no code change. Shown both ways on TS-07: `+OUT_RST_VAL=00` passes (17 resets checked), `+OUT_RST_VAL=A5` fails on all 17 | serial_out_checker.sv |
| CHK-TIM-LATENCY | A valid frame framed from the pins by the input monitor (start bit sampled at cycle S) without `done` at S+11, or a `done` that ends no such frame (MAS §5.4/§9.2 fixed latency, REQ-TIM-01). Second oracle, independent of the predictor | serial_timing_checker.sv |
| CHK-TIM-MINSPACE | Two `done` pulses fewer than 11 cycles apart out of reset: a frame is 11 bit-times (MAS §5.4), so both cannot end a frame (REQ-OUT-02) | serial_timing_checker.sv |
| CHK-TIM-ACCOUNT | Timing checker bookkeeping: latency expectations ≠ met + missed + flushed by reset, or observed dones ≠ on-time + unexplained | serial_timing_checker.sv `check_phase` |
| CHK-TIM-NONVACUOUS | Fewer dones latency-checked than the test's floor (`cfg.min_matches`), or two or more dones with no spacing compared | serial_timing_checker.sv `check_phase` |
| CHK-COVER-REQ | A directed test finished without hitting the cover properties it exists for | serial_tests.sv `check_phase` |
| CHK-SB-FRAMING | Framing consistency, every run (scoreboard, so the coverage component only samples): the frame outcomes the input monitor reconstructed (valid / parity / stop / both errors, binned by `serial_frame_cg`) ≠ the STOP-state decisions the DUT's own FSM took (counted by the white-box probe `sva/serial_fsm_probe.sv` in `serial_sva_pkg::fsm_stop_dec`, so the coverage module writes no checker state). A mismatch means the DUT framed the line differently from the input monitor's MAS framing, and the class-level outcome bins cannot be trusted. Enabled by `cfg.chk_framing` (default 1); when the probe is not bound (`fsm_probe_bound` = 0) the check is skipped with a warning instead of comparing against zeros | serial_scoreboard.sv `check_phase` (frames from `in_mon.frame_ap`) |
| CHK-GLITCH-STIM | TS-07c stimulus check: the driver did not drive exactly 12 sub-cycle reset glitches (one per frame bit 0..10, plus one in the idle cycle before a frame). Without it REQ-RST-01 (synchronous reset) could pass vacuously if the glitches were never driven; that each glitched frame was still received is checked by CHK-SB-MISSING / CHK-SB-DATA | serial_tests.sv `serial_reset_test::check_phase` (count from `serial_driver.n_glitch`) |
| CHK-GLITCH-OBS | TS-07c observation check: the input monitor observed a different number of sub-cycle reset glitches on the pins (`serial_if.rst_hi_seen`: reset rose and fell between two edges) than the driver drove. Proves the monitor sees every glitch, so `cg_glitch` is sampled from observation | serial_tests.sv `serial_reset_test::check_phase` (`serial_in_monitor.n_glitch_obs` vs `serial_driver.n_glitch`) |
| SVA verdict | Any assertion failure; counted by serial_sva_pkg and added to the UVM verdict | serial_tests.sv `report_phase` |
| CHK-SB-NONVACUOUS | Fewer bytes compared than the test's minimum (a floor) | `check_phase` |
| CHK-SB-GOLDEN | The bytes the DUT emitted, in order, differ from the test's hand-derived list (TS-06: exactly 13 bytes). An oracle independent of the predictor; it also pins the exact count | `check_phase`, `cfg.golden_bytes` |
| CHK-SB-XIN | X/Z on `reset` or `in` reaching the predictor (the line item is 4-state); the model enters an UNKNOWN state and predicts nothing until the next reset sampled as 1, since the DUT's state is undefined from then on (4-state simulators only; the run already fails on CHK-SB-XIN) | serial_predictor.sv `write` |
| AMB04-ALT | `+AMB04_IDLE` without `+AMB04_ACK` is a `uvm_error`, so a run on the alternative AMB-04 golden can never pass; `scripts/amb_check.sh` passes both. A run with both (and likewise `+AMB05_DONTCARE +AMB05_ACK`, AMB05-ALT) is tagged at the verdict level: the test prints `TEST PASSED [ALTERNATIVE GOLDEN: ambiguity study, not a sign-off run]` and `scripts/run.sh` reports it as `PASS-ALT`, never as `PASS`, so a regression summary cannot count it. The input framer follows the same switch (`serial_in_monitor.amb04_idle`), so coverage is attributed under the reading in force | serial_predictor.sv `report_phase`; serial_tests.sv `report_phase`; scripts/run.sh |
| DRV-GAP0 | A frame requested back-to-back (`idle_before == 0`) reaches the driver after it had to insert an idle cycle, so the gap-0 scenario was not delivered (the sequence broke the zero-time item contract). A stimulus error, reported as `uvm_error`; the report line counts such frames | serial_in_agent.sv `serial_driver` |
| A_RST_DONE | `done` high in the cycle after reset | sva/serial_rst_sva.sv |
| A_RST_NO_EARLY_DONE | `done` sooner than 11 reset-free samples after reset | sva/serial_rst_sva.sv |
| A_DONE_PULSE | `done` high again within 10 cycles: multi-cycle or duplicate pulse | sva/serial_out_sva.sv |
| A_DONE_START / A_DONE_STOP | `done` without a start bit 11 cycles earlier, or without stop = 1 in the previous cycle | sva/serial_if_sva.sv |
| A_DONE_PARITY | `done` for a frame with even parity | sva/serial_if_sva.sv |
| A_DONE_DATA | `out_byte` at `done` ≠ the 8 data samples, LSB first | sva/serial_if_sva.sv |
| A_VALID_FRAME_DONE | A valid frame (per `serial_spec_ref`) without `done` and the right `out_byte` exactly one cycle after its stop bit | sva/serial_if_sva.sv |
| A_DONE_ONLY_VALID | `done` in a cycle where the spec FSM accepts no byte (also catches a start bit taken during WAIT_STOP) | sva/serial_if_sva.sv |
| A_KNOWN_DONE | X/Z on `done` after reset (4-state simulators; the same assertion runs on Icarus in TS-10, next to the bench's own X4_KNOWN) | sva/serial_x_sva.sv |
| A_KNOWN_DATA | X/Z on `out_byte` while `done` = 1 after reset | sva/serial_x_sva.sv |
| A_KNOWN_HOLD | X/Z on the held `out_byte` in any out-of-reset cycle after the first `done` since reset (between pulses; REQ-OUT-03 with REQ-OUT-04). The reset value before the first `done` stays unchecked (AMB-05); A_OUT_STABLE checks that the held value does not change | sva/serial_x_sva.sv |
| A_KNOWN_IN / A_KNOWN_RST | X/Z on `in` (outside reset) or on `reset` after the first reset: input rules, assertions in simulation and assumptions under `+define+SER_FORMAL` (run on Icarus in TS-10, where the deliberate X window must fire each) | sva/serial_x_sva.sv |
| A_OUT_STABLE | `out_byte` changes without `done` after the first post-reset cycle (REQ-OUT-04, AMB-05). On in every run; `+AMB05_DONTCARE` disables it for amb_check case F | sva/serial_out_sva.sv |
| WB_RST_IDLE, WB_LEGAL_STATE | FSM not in IDLE after reset, or in an undefined encoding | sva/serial_dp_wb_sva.sv |
| WB_IDLE_HOLD / WB_IDLE_START / WB_START_DATA / WB_DATA_NEXT / WB_PARITY_STOP | An arc that is not in the §6 diagram | sva/serial_dp_wb_sva.sv |
| WB_FRAME_TIMING | DUT and `serial_spec_ref` disagree on PARITY / STOP, in both directions: the DUT not in PARITY / STOP in the cycles the spec FSM is (parity and stop bits not sampled 9 and 10 cycles after the start-bit sample), or the DUT in PARITY / STOP when the spec FSM is not (a spurious entry, caught on the cycle it happens) | sva/serial_dp_datapath_sva.sv |
| WB_BITCNT_RANGE | `bit_count` > 7 in DATA | sva/serial_dp_datapath_sva.sv |
| WB_PARITY_MODEL | The parity TFF disagrees with the XOR of the 9 sampled bits | sva/serial_dp_datapath_sva.sv |
| WB_STOP_GOOD / WB_STOP_BAD / WB_STOP_PERR | Wrong STOP transition: a valid frame does not return to IDLE (WB_STOP_GOOD), a frame with a bad stop bit is not sent to WAIT_STOP (WB_STOP_BAD), or a parity error with a good stop bit is not sent to WAIT_STOP (WB_STOP_PERR, provisional AMB-04). State only: whether `done` fires is owned by the black-box rules A_VALID_FRAME_DONE / A_DONE_ONLY_VALID, so the two tiers do not overlap | sva/serial_dp_wb_sva.sv |
| WB_WAIT_HOLD / WB_WAIT_EXIT | WAIT_STOP left with the line low, or stuck with the line high | sva/serial_dp_wb_sva.sv |
| WB_DONE_SRC | `done` not caused by the STOP state | sva/serial_dp_datapath_sva.sv |

Every assertion has a cover property on its antecedent (C_* / WC_*) so a vacuous pass is visible.

**Reset style.** The reset is synchronous (MAS §10.2), so a `done` sampled at an edge where `reset` is already high was produced in the previous, reset-free cycle and must still be correct. The done-qualified port rules (A_RST_NO_EARLY_DONE, A_DONE_PULSE, A_DONE_STOP, A_DONE_START, A_DONE_PARITY, A_DONE_DATA, A_VALID_FRAME_DONE, A_DONE_ONLY_VALID) are therefore **not** disabled by the current reset. Their antecedent is gated with `!$past(reset)`; the cycle right after a reset edge, where `done` must be low, belongs to A_RST_DONE. Only the cycles before the first reset (undefined state) are disabled, through `disable iff (!seen_rst)`. WB_DONE_SRC has no disable at all: its consequent itself excludes a `done` that follows a reset edge. The white-box state-arc rules (WB_IDLE_HOLD .. WB_WAIT_EXIT) gate their antecedent with `!reset`, because the arc taken in a reset cycle is the reset arc, which WB_RST_IDLE checks; like the port rules they are disabled only before the first reset (`disable iff (!wb_seen_rst)`), so the arc taken in the cycle just before a reset asserts is still checked (`disable iff (reset)` would drop it). A_OUT_STABLE follows the same rule. The same-cycle rules WB_LEGAL_STATE, WB_BITCNT_RANGE, WB_PARITY_MODEL and WB_FRAME_TIMING hold on a reset edge too (the sampled state is still the FSM's own) and are not disabled by reset at all.

**Relaxed runs need a study build and announce themselves.** The switches below are compiled out of the sign-off build: they work only in a binary built with `DEFINES=+define+SER_STUDY` (`sva/serial_study.svh`), which only `scripts/mutate.sh` and `scripts/amb_check.sh` build. A sign-off binary given one of them stops at time 0 with SIGNOFF-GUARD (`tb/tb_top.sv`), so it can be neither relaxed nor silently ignored. In a study build, `+SB_ONLY` (scoreboard-alone mutation pass), `+AMB04_IDLE` and `+AMB05_DONTCARE` (alternative-reading studies) each print a time-0 `$warning` from the SVA checker that reads them, independently of the UVM layer, naming the rule that is off or changed and stating that the run is not a sign-off run. Each cover reports its hit count through `tb/serial_sva_pkg.sv`, printed at the end of every run as `SVA-COVER <name> hits=<n>`.

| Assertion | Antecedent cover(s) |
|---|---|
| A_RST_DONE | C_RST_SEEN |
| A_KNOWN_DONE, A_KNOWN_IN, A_KNOWN_RST | C_X_ARMED |
| A_KNOWN_DATA | C_X_DONE |
| A_KNOWN_HOLD | C_X_HOLD |
| A_RST_NO_EARLY_DONE | C_DONE_SOON_AFTER_RST |
| A_DONE_START, A_VALID_FRAME_DONE, A_DONE_ONLY_VALID (done on a reset edge) | C_DONE_AT_RST_EDGE |
| A_DONE_PULSE | C_DONE_B2B |
| A_OUT_STABLE | C_OUT_CHANGED, C_OUT_HELD_INVALID |
| A_DONE_START / STOP / PARITY, A_DONE_ONLY_VALID | C_DONE |
| A_DONE_DATA | C_DONE_DATA_00, C_DONE_DATA_FF |
| A_VALID_FRAME_DONE | C_VALID_FRAME, C_TRK_WAIT_RECOVER |
| WB_RST_IDLE | WC_RST_ANY_STATE, WC_RST_DATA |
| WB_LEGAL_STATE | WC_STATE_WAIT |
| WB_IDLE_HOLD | WC_IDLE_HOLD |
| WB_IDLE_START | WC_IDLE_START |
| WB_FRAME_TIMING | WC_REF_PARITY, WC_REF_STOP (spec-implies-DUT conjuncts), WC_DUT_PARITY, WC_DUT_STOP (DUT-implies-spec conjuncts) |
| WB_START_DATA | WC_START |
| WB_DATA_NEXT | WC_DATA_STAY, WC_DATA_EXIT |
| WB_BITCNT_RANGE | WC_BITCNT_MAX |
| WB_PARITY_STOP | WC_PARITY |
| WB_PARITY_MODEL, WB_STOP_GOOD, WB_STOP_BAD, WB_STOP_PERR | WC_STOP_GOOD, WC_STOP_PERR, WC_STOP_SERR, WC_STOP_BOTH |
| WB_WAIT_HOLD | WC_WAIT_HOLD |
| WB_WAIT_EXIT | WC_WAIT_EXIT |
| WB_DONE_SRC | WC_DONE |

## 4. Test scenarios

Type: **Smoke** = first test after any change, must pass before anything else runs; **Directed** = deterministic stimulus for one feature (run at seeds 1–3; the seed only changes the idle-gap and data choices left to randomization); **CR** = constrained-random, run on every seed of the budget in §6.1; **Sign-off** = a run outside the UVM/Verilator flow, on a second tool that the regression calls through its own script (TS-10: Icarus Verilog, 4-state, `scripts/run_x4.sh`, executed in every regression and gated on its result). Priority: P1 = required for sign-off, P2 = required for coverage closure. A test passes when it ends with `TEST PASSED`: zero UVM errors, zero SVA failures, at least the listed bytes compared, no pending predictions, and every listed required cover hit (CHK-COVER-REQ).

| TS | Test (`+UVM_TESTNAME`) | Type | Pri | Spec § | REQ | Stimulus | Checks | Coverage targeted | Pass criteria |
|---|---|---|---|---|---|---|---|---|---|
| TS-01 | `serial_smoke_test` | Smoke | P1 | §17 | FRM-01..04, OUT-01, OUT-04, TIM-01, ERR-01 | The two §17 waveforms: 0x4B and 0x62 valid, then 0x4B valid and 0x62 with bad parity | CHK-SB-*, A_DONE_*, WB_STOP_* | cg_frame.cp_outcome valid/parity_err | ≥ 3 bytes; covers C_DONE, C_VALID_FRAME, WC_STOP_GOOD, WC_STOP_PERR |
| TS-02 | `serial_all_data_test` | Directed | P1 | §2.1, §3.2, §7.1 | FRM-01, FRM-02, PAR-01, OUT-01, OUT-04, TIM-01 | All 256 byte values with correct parity, 0–3 idle cycles between frames | CHK-SB-DATA, A_DONE_DATA, WB_BITCNT_RANGE | cg_frame.cp_data, cp_ones | ≥ 256 bytes; covers C_DONE_DATA_00/FF, WC_BITCNT_MAX |
| TS-03 | `serial_parity_err_test` | Directed | P1 | §8.3, §6 | FRM-01, FRM-03, PAR-01, OUT-01, OUT-04, TIM-01, ERR-01, ERR-03 | Every value v once with the wrong parity bit (stop bit good), each followed by the valid frame ~v. Every frame is preceded by 1–3 idle-high cycles (`$urandom_range(1, 3)` per frame), never 0: after the parity error the spec FSM is in WAIT_STOP (§6, AMB-04) and leaves it on the first high sample, so with at least one idle cycle the follow-up frame is always received. The gap-0 case, where it is lost, is TS-06 | CHK-SB-UNEXPECTED, A_DONE_PARITY, WB_STOP_PERR | x_parity_value_vs_outcome, x_ones_vs_outcome | ≥ 256 bytes; covers WC_STOP_PERR, WC_WAIT_EXIT |
| TS-04 | `serial_stop_err_test` | Directed | P1 | §8.3, §6 | FRM-01, FRM-04, OUT-01, OUT-04, TIM-01, ERR-02..04 | Stop = 0 with breaks of 0–20 low cycles; parity + stop both bad; stop error running into data-like toggling; each followed by a valid frame | A_DONE_STOP, WB_WAIT_HOLD/EXIT, CHK-SB-* | cp_break, cp_break_gap | ≥ 43 bytes; covers WC_STOP_SERR/BOTH, WC_WAIT_HOLD/EXIT |
| TS-05 | `serial_b2b_test` | Directed | P1 | §12.1 | FRM-01, FRM-02, OUT-01..02, OUT-04, TIM-01..02 | 64 frames with zero idle cycles (00, FF, 55, AA, then random) | CHK-SB-MISSING, CHK-SB-SPACING, A_DONE_PULSE | cp_gap back_to_back, cp_spacing back_to_back | ≥ 64 bytes; cover C_DONE_B2B |
| TS-06 | `serial_err_recovery_test` | Directed | P1 | §6, §8.3 | FRM-01, FRM-03..04, OUT-01, OUT-04, TIM-01..02, ERR-01..04 | Twelve (error frame, good frame) pairs: each error class (parity 0x11, stop 0x22, both 0x33) and a valid control (0x44), each followed by a good frame (0x96, 0x69, 0xC3, 0x3C) at gap 0, 1 and 2. Every pair starts after 12 idle-high cycles, enough for the spec FSM to reach IDLE from any state, so every error frame starts from IDLE and the pairs are independent. Expected (hand-derived from the MAS §6 FSM, identical on every seed): at gap 0 the FSM is still in WAIT_STOP when the good frame's start bit arrives, so 0x96, 0x69 and 0xC3 are lost. WAIT_STOP exits on the first 1 inside the lost frame and the next 0 starts a mis-framed parse. For 0x96 the mis-framed start bit is D3, so the parse takes D4..D7, the parity bit, the stop bit and two idle ones as its data bits (= 0xF9) and the next two idle ones as its parity and stop samples: odd parity and a high stop, a legal frame, so the receiver emits phantom byte 0xF9. For 0x69 and 0xC3 the mis-framed parse fails parity/stop, so nothing is emitted. At gap 1 and 2 the idle bit is WAIT_STOP's exit sample and every good frame is received | CHK-SB-GOLDEN (exact byte list), CHK-SB-UNEXPECTED/MISSING (cycle-exact vs predictor), WB_STOP_BAD, WB_WAIT_EXIT, A_DONE_ONLY_VALID | cp_prev_gap, x_prev_vs_outcome, cg_out.cp_done_after | exactly 13 bytes in this order: F9 44 3C / 96 69 C3 44 3C / 96 69 C3 44 3C (CHK-SB-GOLDEN; min_matches = 13 is the same number as a floor); covers WC_STOP_PERR/SERR/BOTH, C_TRK_WAIT_RECOVER |
| TS-07 | `serial_reset_test` | Directed | P1 | §10.2, §10.3 | FRM-01, OUT-01..02, OUT-04, TIM-01, RST-02..03 | Reset replacing each frame bit 0..10 (1–3 cycles wide), each followed by a frame that must be received; a reset in the done cycle (right after a valid stop bit); a 12-cycle reset with the line low; a 6-cycle reset with the line toggling 0/1 every cycle, then a frame that must be received normally; reset on the stop bit; start bit immediately after reset | A_RST_*, WB_RST_IDLE, CHK-SB-RESET, CHK-SB-MISSING on each post-reset frame, CHK-SB-UNEXPECTED (no byte from an aborted frame) | cg_reset x_where_line, x_where_len (frame positions); cg_fsm.cp_rst_entry; cg_fsm.cp_rst_done | ≥ 18 bytes (the 11 frames after the mid-frame resets and 7 more); covers C_RST_MID_FRAME, WC_RST_DATA, WC_RST_ANY_STATE, C_DONE_SOON_AFTER_RST, C_DONE_AT_RST_EDGE |
| TS-07b | `serial_reset_wait_test` | Directed | P1 | §6, §10.2, §10.3 | FRM-01, OUT-01, ERR-04, RST-02..03 | Reset during WAIT_STOP after a line break (line low 2 cycles, on the first high sample 1 cycle, line low 5 cycles) and during WAIT_STOP after a parity error with a good stop bit (the same three: low 2, first high sample 1, low 5), each followed by a frame that must be received | A_RST_*, WB_RST_IDLE, WB_WAIT_HOLD, CHK-SB-RESET, CHK-SB-MISSING on each post-reset frame | cg_reset x_where_line, x_where_len (wait_stop_break, wait_stop_parity); cg_fsm.cp_rst_entry | ≥ 6 bytes (the frame after each WAIT_STOP reset); covers C_RST_IN_WAIT, WC_RST_ANY_STATE, C_DONE_SOON_AFTER_RST |
| TS-07c | `serial_reset_glitch_test` | Directed | P1 | §10.2 | FRM-01, OUT-01, RST-01 | A sub-cycle reset glitch (high from 30 % to 70 % of the measured clock period after an edge, never sampled) in each frame bit 0..10 of 11 valid frames, which a synchronous reset must ignore; the same pulse on the idle line before a frame (glitch code 11, `outside_frame`) | CHK-SB-MISSING on each glitched frame, CHK-GLITCH-STIM, CHK-GLITCH-OBS, A_RST_* | cg_glitch.cp_glitch_bit | ≥ 12 bytes (the 11 glitched frames and the frame after the idle glitch); 12 glitches driven and 12 observed |
| TS-08 | `serial_line_noise_test` (`+N_ITEMS`) | CR | P2 | §6, §6.1, §10.2 | FRM-01, OUT-01, OUT-04, TIM-01, ERR-04, RST-01..02 | 200 random items by default (`+N_ITEMS=<n>` overrides, as in TS-09), mostly arbitrary line bit patterns (glitches, short lows, stuck-low) plus random frames and idles, resets between noise items (line high, low, or toggling every cycle while reset is held) and 1 frame in 6 cut by a reset at bit 0–10. Weights (randcase, `serial_line_noise_seq`): item kind raw bit pattern 5 : frame 3 : idle/stuck-low 2 : reset 1 (45 / 27 / 18 / 9 %); mid-frame reset 1 in 6 frames, at a uniform bit 0–10; line toggling under reset in half of the reset items; item lengths ≤ 24 cycles, idle before ≤ 3. Frames use the item-level error rates of `serial_item` (parity error 15 %, stop error 12 %, break 0–16 cycles after a bad stop bit, data uniform over 0x00–0xFF) | CHK-SB-DATA/MISSING/UNEXPECTED/SPACING/RESET/ACCOUNT; every A_* (sva/serial_if_sva.sv) and WB_* (sva/serial_dp_wb_sva.sv and sva/serial_dp_datapath_sva.sv) assertion | cg_fsm.cp_trans, cp_break | ≥ 55 bytes per seed (observed 101–114 on seeds 1–5) |
| TS-09 | `serial_random_test` (`+N_ITEMS`) | CR | P1 | §2.1, §3.2, §4.4, §5.4, §6, §8.3, §9.2, §10.2, §10.3, §12.1 | FRM-01..04, PAR-01, OUT-01..02, OUT-04, TIM-01..02, ERR-01..04, RST-01..03 | 1500 constrained-random items: data, parity/stop errors, gaps 0–40, breaks, mid-frame resets, sub-cycle reset glitches, idle/low periods. Weights (randcase, `serial_random_seq`): item kind frame 92 % / idle 5 % / reset 3 %; mid-frame reset on 6 % of frames (uniform bit 0–10); a sub-cycle reset glitch (uniform bit 0–10) on 2 % of the frames that carry no mid-frame reset; idle gap before the start bit 0 (back-to-back) 30 %, 1–2 40 %, 3–12 20 %, 13–40 10 %; idle/reset line level high 75 % / low 25 %; idle/reset length 1–4 cycles 80 %, 1–20 cycles 20 %. Item-level rates (`serial_item` dist constraints): parity error 15 %, stop error 12 %, break 0–16 cycles after a bad stop bit, data uniform over 0x00–0xFF (the named data corners are driven by TS-02, so the random mix stays uniform) | CHK-SB-DATA/MISSING/UNEXPECTED/SPACING/RESET/ACCOUNT; every A_* and WB_* assertion | cg_frame, cg_reset, cg_out, cg_fsm | ≥ 500 bytes per seed |
| TS-10 | `scripts/run_x4.sh` (Icarus Verilog, 4-state) | Sign-off (directed) | P1 | §5.2, §10.2, §17, §18.1 | OUT-03, RST-01, FRM-01..04, ERR-01 | `tests/x4state/serial_x4_tb.sv`. Phase 1: power-up straight into a 2-cycle reset with the line X. §17 frames 4B/62/4B, 62 with bad parity, 00, FF, a mid-frame reset, A5. Phase 2: reset and line X for 5 cycles mid-run, then a real reset and 4B/3C. Phase 3: 60 seeded random items (`+X4_SEED`; `run_x4.sh` runs seeds 1–5): valid frames with random bytes, parity-error and stop-error frames, a reset replacing frame bit 1..10, and X bursts on reset and line followed by a real reset, each followed by 1–3 idle cycles. | X4_KNOWN (= A_KNOWN_DONE/DATA), X4_RST_DONE (= A_RST_DONE) with `===`, X4_DATA (byte list, including every phase-3 valid byte), X4_PRE_X (non-vacuity) | X4_PRE_X > 0 (outputs really X before reset); the `TS10 phase3` line reports the item mix per seed | Zero X4_* failures, the full expected byte list, `TS10 PASSED` on every seed (`X4-SEED <n>: PASS`). Negative control `run_x4.sh --negative` (M9) must fail. See §4.1 |

Method rationale (why each scenario is directed or constrained-random):
- **TS-01** directed: the MAS §17 waveforms are exact reference vectors; randomising them would lose the spec cross-check.
- **TS-02, TS-03** directed sweeps: all 256 values (correct, then wrong parity) is an exhaustive enumeration, cheaper and more certain than random sampling. Only the 0–3 idle gaps are random.
- **TS-04, TS-06** directed: each error class is followed by a recovery frame at a fixed gap (0/1/2) or break length (0–20), so every WAIT_STOP entry/exit arc is hit by construction. TS-04 payloads are random; TS-06 payloads are fixed so that its exact output (13 bytes, including the mis-framed 0xF9) can be derived by hand and checked by CHK-SB-GOLDEN.
- **TS-05** directed: the zero-gap cadence (one `done` every 11 cycles) needs a fixed stream; the first four bytes are pinned corners (00, FF, 55, AA).
- **TS-07 / TS-07b / TS-07c** directed: a reset on every frame bit position 0..10 (TS-07), in WAIT_STOP entered both ways at both line levels (TS-07b), and a never-sampled glitch in every bit (TS-07c) are finite lists that random resets would only approach statistically. They are three tests so each reset family has its own verdict and floor.
- **TS-08, TS-09** constrained-random: arbitrary line patterns and mixes of errors, gaps, breaks and resets find interactions no directed list anticipates. Both run on 5 seeds and are gated by required covers (§4 Coverage column).
- **TS-10** directed on a 4-state simulator: X behaviour is deterministic, so a fixed sequence with a negative control proves it.

Random payload in directed tests: data values, idle gaps and reset widths drawn with `$urandom` are incidental. Each directed test runs on seeds 1–3 (`DIRECTED_SEEDS` in scripts/regress.sh), so a scenario never depends on one particular payload.

The same table, with Seeds, Owner, Related_Feature (§1.4) and Status columns, is in `testplan_tests.csv` for tracking tools; `scripts/check_docs.sh` checks that every row has the header's column count.

### 4.1 REQ-OUT-03 sign-off (4-state, executed)

Verilator is 2-state, so in the UVM regression A_KNOWN_DONE/DATA can never fire. REQ-OUT-03 is closed by TS-10 on a 4-state simulator instead:
1. `tests/x4state/serial_x4_tb.sv` is a standalone bench (Icarus has no UVM): two directed phases and one seeded random phase. It re-states A_KNOWN_DONE/DATA and A_RST_DONE as clocked immediate checks with `===` on the sampled outputs, and compares the received bytes against an expected list.
2. Phase 1 powers up straight into reset with the line X, so an output flop that reset does not initialise stays X after reset. Phase 2 follows `SER_LATE_RST` (reset and line X for 5 cycles); the X check re-arms until the next real reset, which must make the outputs known and the receiver work again. Phase 3 is 60 seeded random items per seed (`+X4_SEED`, seeds 1–5 in `run_x4.sh`): valid frames, parity- and stop-error frames, a reset replacing frame bit 1..10 and X bursts followed by a real reset, so every X rule is exercised across random frame positions and the expected byte list grows with every valid frame.
3. X4_PRE_X proves the run is not vacuous: the outputs are X before the first reset.
4. Negative control: `scripts/run_x4.sh --negative` applies mutant M9 (reset does not clear `done`) to a copy of `fixed_rtl`. TS-10 must fail, through X4_KNOWN and X4_RST_DONE.

Result (Icarus Verilog 14.0 (devel, oss-cad-suite 2026-06-29)): fixed RTL **pass** on seeds 1–5 (per seed: 1 pre-reset X sample, 796–901 checked edges, every expected byte received: 40/40, 43/43, 41/41, 56/56, 38/38, 0 failures; `serial_x_sva`: 0 A_KNOWN_DONE/DATA/HOLD failures, A_KNOWN_IN and A_KNOWN_RST fire 2–10 times per seed in the X windows); shipped RTL **fail** on X4_DATA only on every seed (23–28 bytes of 38–56, BUG-001/BUG-002; no X after reset); M9 negative control **caught** on every seed (X4_KNOWN and X4_RST_DONE in the first cycles after reset, 3 A_KNOWN_* failures). All from `results/evidence/x4.txt` (GitHub Actions run 49027763823). The UVM suite itself carries the same rules for a 4-state simulator, and they are exercised structurally on every Verilator run:
- A_KNOWN_DONE/DATA.
- CHK-SB-XDATA in the scoreboard and CHK-SB-XDONE in the output checker (the out monitor only observes). The predictor enters an explicit UNKNOWN state on an X/Z input after the first reset (CHK-SB-XIN) and predicts nothing until the next reset sampled as 1.
- The authored X assertions themselves run here: `sva/serial_x_sva.sv` (A_KNOWN_DONE, A_KNOWN_DATA and the input rules A_KNOWN_IN, A_KNOWN_RST) is instantiated in the Icarus bench. `scripts/run_x4.sh` fails on any A_KNOWN_DONE / A_KNOWN_DATA error and requires each input rule to fire in the deliberate X windows (phase 2, and the phase-3 X bursts), and `--negative` (mutant M9) shows A_KNOWN_DONE firing.
- CHK-SB-XIN in the predictor. It is reset-aware: X before the first reset sampled as 1 is power-up, not an error.
- The input framer and output monitor treat an X/Z reset as a reset.

`DEFINES="+define+SER_LATE_RST" bash scripts/regress.sh dut_bugs/fixed_rtl fixed4s`, run with a 4-state simulator that supports UVM (Questa, Xcelium, VCS) in place of Verilator, holds reset at X for the first 5 edges so those checks see real X values.

**Known gap:** no 4-state UVM simulator is available to this entry, so that command has not been executed. TS-10 above is the executed 4-state sign-off for REQ-OUT-03.

## 5. Requirement → test → check → coverage traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-FRM-01 | TS-01..09, TS-07b, TS-07c (TS-08 adds line glitches) and TS-10 (4-state) | CHK-SB-UNEXPECTED, A_DONE_START, WB_IDLE_HOLD, WB_IDLE_START | cg_fsm.cp_trans idle_idle/idle_start; cg_frame.cp_gap |
| REQ-FRM-02 | TS-02, TS-05, TS-09; also TS-01, TS-10 | CHK-SB-DATA, A_DONE_DATA, WB_FRAME_TIMING, WB_DATA_NEXT, WB_BITCNT_RANGE | cg_frame.cp_data (walk1/walk0, lsb_only/msb_only, 00/FF/55/AA) |
| REQ-FRM-03 | TS-03, TS-06; also TS-01, TS-09, TS-10 | A_DONE_PARITY, WB_PARITY_STOP, WB_FRAME_TIMING | cg_frame.cp_parity_bit, cg_fsm data_parity/parity_stop |
| REQ-FRM-04 | TS-04, TS-06; also TS-01, TS-09, TS-10 | A_DONE_STOP, WB_STOP_GOOD/BAD | cg_frame.cp_outcome stop_err/both_err; cg_fsm.cp_stop_decision |
| REQ-PAR-01 | TS-02, TS-03, TS-09 | CHK-SB-UNEXPECTED/MISSING, A_DONE_PARITY, WB_PARITY_MODEL | cg_frame.x_ones_vs_outcome, x_parity_value_vs_outcome |
| REQ-OUT-01 | TS-01..TS-09, TS-07b, TS-07c (every test produces bytes) | CHK-SB-DATA/MISSING, A_VALID_FRAME_DONE, WB_STOP_GOOD, WB_DONE_SRC | cg_out.cp_done_after; cg_fsm stop_idle |
| REQ-OUT-02 | TS-05, TS-07, TS-09 | A_DONE_PULSE, CHK-SB-UNEXPECTED, CHK-SB-SPACING, CHK-TIM-MINSPACE | cg_out.cp_spacing (illegal_bins too_close) |
| REQ-OUT-03 | TS-10 (executed, §4.1) | A_KNOWN_DONE/DATA/HOLD, CHK-SB-XDATA, CHK-SB-XDONE (4-state); X4_KNOWN, X4_RST_DONE in TS-10 | X4_PRE_X non-vacuity count |
| REQ-OUT-04 | TS-01..TS-09 (every cycle of every test), with the hold across invalid frames driven in TS-03, TS-04 and TS-06 | CHK-SB-HOLD, A_OUT_STABLE | cg_out.cp_done_after (each error class between two dones, i.e. the byte held across it); SVA covers C_OUT_CHANGED, C_OUT_HELD_INVALID |
| REQ-TIM-01 | TS-01..TS-09 (every byte is checked at its exact cycle) | CHK-SB-MISSING + CHK-SB-UNEXPECTED (exact cycle), A_DONE_START (11-cycle window), A_VALID_FRAME_DONE, WB_FRAME_TIMING, CHK-TIM-LATENCY (pin-framed second oracle) | cg_out.cp_spacing |
| REQ-TIM-02 | TS-05, TS-06, TS-09 | CHK-SB-MISSING, CHK-SB-SPACING, CHK-TIM-LATENCY | cg_frame.cp_gap back_to_back; cg_out.cp_spacing back_to_back (11); cg_out.cp_after_spacing |
| REQ-ERR-01 | TS-01, TS-03, TS-06, TS-09; also TS-10 | CHK-SB-UNEXPECTED, A_DONE_PARITY, WB_STOP_PERR | cg_frame.cp_outcome parity_err; cg_fsm.cp_stop_decision parity_err |
| REQ-ERR-02 | TS-04, TS-06, TS-09 | CHK-SB-UNEXPECTED, A_DONE_STOP, WB_STOP_BAD | cg_frame.cp_outcome stop_err/both_err |
| REQ-ERR-03 | TS-06, TS-03; also TS-04, TS-09 | WB_STOP_BAD, WB_STOP_PERR, A_DONE_ONLY_VALID, CHK-SB-MISSING/UNEXPECTED on the following frame | cg_fsm stop_wait; cg_frame.cp_prev_gap; cg_out.cp_done_after |
| REQ-ERR-04 | TS-04, TS-07b, TS-08; also TS-06, TS-09 | WB_WAIT_HOLD, WB_WAIT_EXIT, A_DONE_ONLY_VALID, CHK-SB-* on the recovery frame | cg_fsm wait_wait/wait_idle; cg_frame.cp_break, cp_break_gap |
| REQ-RST-01 | TS-07c, TS-08, TS-09, every test (power-on); also TS-10 | A_RST_DONE, WB_RST_IDLE; synchronous, not asynchronous: TS-07c's 12 sub-cycle reset glitches (11 inside frames, 1 on the idle line) must leave each frame intact (CHK-SB-MISSING), with CHK-GLITCH-STIM proving they were driven | cg_reset.cp_where, cp_rst_len, x_where_len; cg_fsm.cp_rst_entry (reset arriving in each FSM state); cg_glitch.cp_glitch_bit (a glitch in every frame bit and outside a frame) |
| REQ-RST-02 | TS-07, TS-07b, TS-08, TS-09 | A_RST_NO_EARLY_DONE, CHK-SB-RESET + CHK-SB-UNEXPECTED (predictor drops the frame), CHK-SB-RSTEVT (both reset paths agree) | cg_reset.cp_where data_bit[1..8]/parity/stop/wait_stop_break/wait_stop_parity × cp_line |
| REQ-RST-03 | TS-07, TS-07b; also TS-09 | CHK-SB-MISSING on the post-reset frame | cg_frame.cp_prev after_reset × cp_gap |

## 6. Coverage model

**Coverage architecture.** Coverage is split by where its inputs come from. Anything that needs DUT internals (the FSM state, its transitions, WAIT_STOP dwell, the state a reset arrives in) is a bound module, `serial_fsm_cov` (`cg_fsm`), attached to `serial_dp` with `bind`, so it follows the RTL hierarchy and needs no testbench plumbing. Everything defined on the pins (frames on the line, their outcomes and gaps, resets in flight, `done` spacing) is transaction-level: three UVM components subscribe to the input and output monitors' analysis ports and sample from monitored transactions: `serial_frame_cov` (`cg_frame`), `serial_reset_cov` (`cg_reset`), `serial_glitch_cov` (`cg_glitch`) and `serial_out_cov` (`cg_out`), one file each under cov/, the standard UVM arrangement. Those groups need decoded frames and outcomes, which only the monitors produce, so a bound module would have to duplicate the monitor's frame decoder. Both kinds print the same canonical FCOV line.

Every group prints one canonical line at the end of each run: `FCOV <instance> samples=<n> pct=<p>`, where `<instance>` is the full hierarchical name (`uvm_test_top.env.frame_cov.cg_frame` style for the class-based groups, `tb_top.dut.u_fsm_cov.cg_fsm` for the bound one, which prints from its own `final` block). Extra counters come after `pct=`; the `cg_fsm` bin hit histogram is a separate `FCOV-HIST` line. A group with zero samples is a vacuous result and is reported as `FCOV-VACUOUS`.

| Group (sampling event) | Coverpoints / crosses | Why it matters |
|---|---|---|
| `serial_frame_cg` (each completed frame on the line, at its stop bit or at the end of its line break) | `cp_data` (zero, ones, 55/AA, LSB/MSB-only, walking 1/0, value quarters), `cp_data_valid` (COV-FRM-DATAV: the same corner values and value quarters on frames whose line verdict is valid; a stimulus-side, predicted verdict; correctness of the emitted byte is CHK-SB-DATA's job, not coverage's), `cp_ones` (popcount 0..8), `cp_parity_bit`, `cp_outcome` (valid / parity / stop / both; `illegal_bins none`), `cp_gap` (0, 1, 2–4, 5–15, 16+), `cp_prev` (outcome of the previous frame, or reset), `cp_break` (WAIT_STOP dwell), `cp_prev_break` (break length that ended the previous frame); crosses `x_parity_value_vs_outcome`, `x_outcome_vs_gap` (COV-X-OUT-GAP: the frame's own verdict × the idle time before it, so an error frame arriving back-to-back is its own cell), `x_ones_vs_outcome`, `x_prev_vs_outcome` (COV-X-PREV-OUT: previous outcome × this outcome, so chained error frames are their own cells), `cp_pe_wait` (AMB-04: after a parity error, WAIT_STOP left at once vs a gap-0 start bit swallowed), `cp_prev_gap` (COV-X-RECOVERY, point-level code previous outcome × gap class; gap 0 after any error class is `illegal_bins` (MAS §6, see cov/serial_cov_common.svh): the framer follows the spec line discipline, so such a frame is never framed; a DUT that accepts it is caught by CHK-SB-UNEXPECTED), `cp_break_gap` (COV-X-BREAK-GAP, point-level code break length × reachable recovery gap). The framer models WAIT_STOP after every invalid frame, so a frame the spec swallows is never counted | Bit-order and stuck-bit faults; both parity-bit values reaching both verdicts; each error class followed by the shortest legal recovery; both AMB-04 arcs; WAIT_STOP dwell followed by the shortest legal recovery |
| `serial_reset_cg` (each reset pulse, sampled at release) | `cp_where` (13 bins: idle, D0..D7, parity, stop, and WAIT_STOP split by how it was entered: `wait_stop_break` after a bad stop bit, `wait_stop_parity` after a parity error with a good stop bit (AMB-04); `illegal_bins start_bit`: impossible under MAS §10.3, reset wins over a start bit in the same cycle, so the frame never begins and the reset counts as a reset in idle. Reset on the start bit is exercised by TS-07 with b = 0 and checked by A_RST_DONE / WB_RST_IDLE; it is counted in the `idle` bin), `cp_line`, `cp_rst_len` (1, 2–3, ≥4 cycles); crosses `x_where_line` (full: each WAIT_STOP kind × line high is reachable on the first high sample of the dwell; TS-07 drives both), `x_where_len` | Reset in every phase, with both line levels and with short and long pulses (AMB-07) |
| `serial_out_cg` (each `done`) | `cp_done_after` (the `done` followed a reset, a valid byte, or each error class), `cp_spacing` (first, 11 = back-to-back, 12–15, 16+; `illegal_bins too_close` 1–10); `cp_after_spacing` (COV-X-OUT, point-level code what-preceded × spacing class: 10 reachable bins, and the three unreachable regions as `illegal_bins`: a valid frame that produced no done, a reset followed by a non-first spacing, an error frame between two dones closer than 22 cycles) | When a byte is produced: recovery after every error class at every cadence. There is no result-value coverpoint on `out_byte`: data corners are covered on the stimulus side (`cp_data`, `cp_data_valid`), and every emitted byte is checked by CHK-SB-DATA |
| `serial_fsm_cov.cg_fsm` (every clock, bound) | `cp_state` (`illegal_bins` 6,7), `cp_trans` (all 10 diagram arcs; every other arc `illegal_bins`), `cp_stop_decision` (stop bit × parity verdict), `cp_stop_arc` (COV-FSM-STOPARC: each STOP decision × the state it leads to; `illegal_bins valid_to_wait`), `cp_wait_dwell` (COV-FSM-WAITDWELL: WAIT_STOP dwell on the wait → idle arc, 1 / 2–3 / ≥ 4 edges), `cp_wait_cause_dwell` (COV-FSM-WAITCAUSE: the same dwell attributed to the STOP decision that started the visit, latched on the STOP → WAIT_STOP arc: parity / stop / both error × one / short / long, 9 bins; `illegal_bins from_valid`), `cp_rst_entry` (COV-FSM-RSTENTRY: the state a reset arrives in, one bin per state, read on the first edge reset is sampled high), `cp_rst_done` (COV-FSM-RSTDONE: whether that edge fell in a done cycle; TS-07 drives the with_done case) | MAS §16.1 ("FSM transitions are trackable for test coverage") |

**COV-\* tag index.** The coverage source labels each group and coverpoint with a COV-\* tag in its comment. Every tag used in `cov/` resolves here; `scripts/check_docs.sh` fails if one does not.

| Tag | Covergroup.coverpoint / cross |
|---|---|
| COV-FRM | `serial_frame_cg` (group: what was put on the line) |
| COV-FRM-DATA | `serial_frame_cg.cp_data` |
| COV-FRM-DATAV | `serial_frame_cg.cp_data_valid` |
| COV-FRM-PBIT | `serial_frame_cg.cp_parity_bit` |
| COV-FRM-ONES | `serial_frame_cg.cp_ones` |
| COV-FRM-OUTCOME | `serial_frame_cg.cp_outcome` |
| COV-FRM-GAP | `serial_frame_cg.cp_gap` |
| COV-FRM-BREAK | `serial_frame_cg.cp_break` |
| COV-FRM-PREV | `serial_frame_cg.cp_prev` |
| COV-FRM-PREVBRK | `serial_frame_cg.cp_prev_break` |
| COV-FRM-PEWAIT | `serial_frame_cg.cp_pe_wait` |
| COV-X-PARITY | `serial_frame_cg.x_parity_value_vs_outcome` |
| COV-X-ONES | `serial_frame_cg.x_ones_vs_outcome` |
| COV-X-OUT-GAP | `serial_frame_cg.x_outcome_vs_gap` |
| COV-X-PREV-OUT | `serial_frame_cg.x_prev_vs_outcome` |
| COV-X-RECOVERY | `serial_frame_cg.cp_prev_gap` (point-level previous outcome × gap) |
| COV-X-BREAK-GAP | `serial_frame_cg.cp_break_gap` (point-level previous break × gap) |
| COV-RST | `serial_reset_cg` (group: reset arriving in every phase of reception) |
| COV-RST-LINE | `serial_reset_cg.cp_line` |
| COV-RST-LEN | `serial_reset_cg.cp_rst_len` |
| COV-X-RST-LEN | `serial_reset_cg.x_where_len` |
| COV-RST-GLITCH | `serial_glitch_cg.cp_glitch_bit` (frame bit 0..10 hit by a sub-cycle reset glitch, or `outside_frame` for one on the idle line / WAIT_STOP dwell; 12 bins, `illegal_bins bad_code` for impossible codes; sampled from the input monitor, which observes the pulse on the pins through `serial_if.rst_hi_seen`, so it works the same in a passive agent; CHK-GLITCH-OBS proves every driven glitch is observed) |
| COV-OUT | `serial_out_cg` (group: what the DUT produced, sampled on each done) |
| COV-OUT-SPACING | `serial_out_cg.cp_spacing` |
| COV-OUT-AFTER | `serial_out_cg.cp_done_after` |
| COV-X-OUT | `serial_out_cg.cp_after_spacing` (point-level what preceded × spacing) |
| COV-FSM-STATE | `cg_fsm.cp_state` |
| COV-FSM-TRANS | `cg_fsm.cp_trans` |
| COV-FSM-STOPDEC | `cg_fsm.cp_stop_decision` |
| COV-FSM-STOPARC | `cg_fsm.cp_stop_arc` |
| COV-FSM-WAITDWELL | `cg_fsm.cp_wait_dwell` |
| COV-FSM-WAITCAUSE | `cg_fsm.cp_wait_cause_dwell` |
| COV-FSM-RSTENTRY | `cg_fsm.cp_rst_entry` |
| COV-FSM-RSTDONE | `cg_fsm.cp_rst_done` (first reset edge with `done` low / high: reset in the done cycle, driven by TS-07) |

### 6.1 Closure targets and seed budget

| Group | Closure target | Primary contributors |
|---|---|---|
| `cg_fsm` | 100 % (every legal state, arc, STOP decision and STOP arc: `cp_stop_arc` 4 bins; `cp_wait_dwell` 3 bins; `cp_wait_cause_dwell` 9 bins; `cp_rst_entry` 6 bins; `cp_rst_done` 2 bins) | TS-01..07 |
| `serial_frame_cg` | 100 % of coverpoints (including `cp_data_valid`: corner and value-quarter bins); 100 % of reachable cross cells (table below) | TS-02, TS-03, TS-04, TS-06, TS-09 |
| `serial_reset_cg` | 100 % (all 13 `cp_where` positions × 2 line levels × 3 widths) | TS-07, TS-07b, TS-09 |
| `serial_out_cg` | 100 % (including the 10 legal `cp_after_spacing` bins) | TS-02, TS-05, TS-06, TS-09 |
| `serial_glitch_cg` | 100 % (all 11 frame bits and `outside_frame`: TS-07c drives one glitch per bit and one on the idle line before a frame; TS-09 adds random ones) | TS-07c, TS-09 |
| SVA covers | every C_* / WC_* hit at least once across the regression | TS-01..TS-09 (union of SVA-COVER lines) |

Cross cells. Total = product of the coverpoint bins; excluded = `ignore_bins`/`illegal_bins` cells, each with its reason in `cov/serial_cov_common.svh` and above each group in `cov/serial_*_cov.sv`; the closure target is 100 % of the reachable cells.

| Cross | Total | Excluded | Reachable | Exclusion |
|---|---|---|---|---|
| `x_parity_value_vs_outcome` | 8 | 0 | 8 | none |
| `x_outcome_vs_gap` | 20 | 0 | 20 | none |
| `x_ones_vs_outcome` | 36 | 0 | 36 | none |
| `x_prev_vs_outcome` | 20 | 0 | 20 | none |
| `cp_prev_gap` (point-level code) | 25 | 3 | 22 | gap 0 after each error class (`illegal_bins b2b_after_error`, codes 10/15/20: MAS §6, WAIT_STOP is left only on a high sample, which is idle line; code 10 follows the adopted AMB-04 diagram reading and is not sampled in the `+AMB04_IDLE` study runs of `scripts/amb_check.sh`, where that frame is legal) |
| `cp_break_gap` (point-level code) | 15 | 3 | 12 | gap 0 after any break (`illegal_bins b2b_after_break`, codes 0/5/10: same MAS §6 rule) |
| `x_where_line` | 26 | 0 | 26 | none |
| `x_where_len` | 39 | 0 | 39 | none |
| `cp_after_spacing` (point-level code) | 20 | 10 | 10 | `illegal_bins`: reset_only_first (3), valid_never_first (1), error_frame_between (6) |

Closure status: **every coverpoint and cross bin is closed, 357 / 357 goal bins (100%)**, union over the 37 fixed-RTL UVM runs of the default regression (`results/evidence/fcov_union.txt`, GitHub Actions run 49027763823 on 2026-12-12): cg_fsm 44/44, serial_frame_cg 199/199, serial_glitch_cg 12/12, serial_out_cg 19/19, serial_reset_cg 83/83. Each coverpoint and cross matches its declared goal-bin count in `cov/fcov_expected.txt` (FCOV-BINCOUNT, 0 mismatches). Verilator 5.049 has no per-coverpoint query API, so each run writes its bin-level coverage file (`+verilator+coverage+file+`) and `scripts/fcov_union.py` merges them bin by bin; illegal_bins / ignore_bins (14) are not goals, and `cov/fcov_exclusions.txt` lists any extra exclusion (none are needed for this model).

Seed budget: the regression runs TS-08 and TS-09 on seeds 1–5 (`SEEDS` in scripts/regress.sh). If a group is below target after 5 seeds, add seeds in steps of 5, up to 25; a cell still missing after 25 seeds gets a directed sequence or a documented exclusion in this section, not more seeds. Merged coverage is read from the per-run `coverage.dat` files with `verilator_coverage`.

Tool note: Verilator 5.049 ignores explicit cross bins (`ignore_bins` / `illegal_bins` with `binsof`, reported as COVERIGN). For that reason no cross in this model carries an exclusion: every combination that has an unreachable or illegal cell is encoded as a point-level code (`cp_prev_gap`, `cp_break_gap`, `cp_after_spacing`), whose `ignore_bins` and `illegal_bins` Verilator honors. The local percentages therefore count only reachable cells, and the illegal combinations fire locally.

## 7. Failure modes and the check that catches each

| What could go wrong in this design | Caught by | Demonstrated |
|---|---|---|
| D0 dropped or data shifted by one bit (wrong START handling) | CHK-SB-DATA/MISSING/UNEXPECTED, A_DONE_DATA, WB_FRAME_TIMING | Shipped RTL, BUG-001 |
| Parity sense inverted (even accepted) | CHK-SB-UNEXPECTED/MISSING, A_DONE_PARITY | Mutant M1 |
| MSB-first instead of LSB-first | CHK-SB-DATA, A_DONE_DATA | Mutant M2 |
| `done` held more than one cycle | A_DONE_PULSE, CHK-SB-UNEXPECTED | Mutant M3 |
| Stop bit not checked | CHK-SB-UNEXPECTED, A_DONE_STOP, WB_STOP_BAD | Mutant M4 |
| WAIT_STOP does not wait for a high line (break taken as a new start) | WB_WAIT_HOLD, CHK-SB-UNEXPECTED | Mutant M5 |
| Reset does not return the FSM to IDLE | WB_RST_IDLE, CHK-SB-* | Mutant M6 |
| Wrong data-bit count | CHK-SB-*, WB_FRAME_TIMING | Mutant M7 |
| Parity bit excluded from the parity check | WB_PARITY_MODEL, CHK-SB-* | Mutant M8 |
| Reset does not clear `done` | A_RST_DONE, CHK-SB-UNEXPECTED | Mutant M9 |
| A valid byte lost or delayed while the FSM looks legal | A_VALID_FRAME_DONE, CHK-SB-MISSING | Shipped RTL (BUG-001), mutants |
| Stop-error frame dropped from coverage when reset hits during its line break | in-monitor publishes the finished frame before the reset record | TS-07 reset-in-WAIT_STOP case |
| Invalid frame goes to IDLE instead of WAIT_STOP | WB_STOP_PERR (parity error; WB_STOP_BAD for a bad stop bit), CHK-SB-UNEXPECTED (TS-06) | Shipped RTL, BUG-002; mutant M11 |
| `out_byte` not latched on `done` (partial bytes visible, held byte overwritten by an invalid frame) | CHK-SB-HOLD, A_OUT_STABLE | Shipped RTL, BUG-003; mutant M12 |

Mutation results come from `scripts/mutate.sh`: 12 / 12 mutants killed, and all 12 are killed again by the scoreboard alone with the SVA and coverage muted (`+SB_ONLY`). See README.md and `results/evidence/mutation.txt` for the table.
