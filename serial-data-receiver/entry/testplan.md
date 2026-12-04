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
| REQ-TIM-01 | Fixed latency: `done` is registered 10 clocks after the start-bit sample, which is the cycle right after the stop bit. | §5.4, §9.2, §12.2, §17 waveform |
| REQ-TIM-02 | Back-to-back frames are accepted. A new start bit may immediately follow a good stop bit (throughput is one byte per frame time). | §12.1, §6 (STOP→IDLE) |
| REQ-ERR-01 | A parity failure discards the byte: no `done`. | §8.3, §13.3, §17 |
| REQ-ERR-02 | A stop bit of 0 discards the byte: no `done`. | §8.3, §13.3, §17 |
| REQ-ERR-03 | After an invalid frame (stop = 0 **or** bad parity) the FSM goes to WAIT_STOP. | §6 diagram (STOP → WAIT_STOP) |
| REQ-ERR-04 | WAIT_STOP stays until the line is high, then returns to IDLE. While the line stays low, no start bit is taken. | §6 diagram, §6.1 |
| REQ-RST-01 | Reset is active-high and synchronous. On reset the FSM enters IDLE and `done` is low. | §5.2, §10.2, §10.3 |
| REQ-RST-02 | Reset in any phase of a frame abandons that frame. No `done` is produced for it. | §10.3, §8.3 |
| REQ-RST-03 | After reset the receiver accepts the next frame normally, including one whose start bit immediately follows reset. | §10.3 |

### 1.1 Spec ambiguities and how this plan resolves them

| ID | Ambiguity | Resolution used by predictor and checks |
|---|---|---|
| AMB-01 | The §6 diagram has a START state ("next clock") between IDLE and DATA. §5.4, §9.2, §12.2 and the §17 waveform show a 1-clock start bit, data immediately after it, and `done` 10 clocks after the start bit. A literal START cycle that ignores `in` would need a 2-clock start bit. | The I/O timing statements (§5.4/§9.2/§12.2/§17) win. D0 is the sample right after the start bit, and `done` follows the stop bit by one clock. The shipped RTL violates this (BUG-001). |
| AMB-02 | §5.4 says "10 cycles (1 start + 8 data + 1 parity + 1 stop)", but those bits add up to 11. | A frame is 11 bit-times. "10 cycles" is the start-sample-to-done-edge latency (REQ-TIM-01). The minimum spacing between `done` pulses is 11. |
| AMB-03 | §6.2 says "8-bit left-shifting register", while §2.1/§3.2 say LSB-first. | The LSB-first contract is checked (`out_byte[0]` = first data bit). The shift direction is an implementation detail. |
| AMB-04 | Only the diagram defines behavior after a parity error with a good stop bit (→ WAIT_STOP). With a back-to-back next frame, this means the next start bit is not taken. | The diagram is modeled literally (REQ-ERR-03). The shipped RTL returns straight to IDLE (BUG-002). |
| AMB-05 | `out_byte` value outside the `done` cycle is not specified (the §17 waveform hatches it). Its reset value is not specified either. | `out_byte` is checked only while `done` is high. Its reset value is not checked. |
| AMB-06 | §8.1/§16.2 mention internal error flags and an FSM debug output, but no ports exist for them (§5.2). | Not verifiable at ports. The FSM is observed white-box through `bind` (sva/serial_dp_wb_sva.sv, cov/serial_fsm_cov.sv). |

## 2. Verification environment (where each function lives)

| Role | Component | File |
|---|---|---|
| Driver | `serial_driver`: one bit per clock, LSB first, drives 1 ns after the edge; power-on reset; mid-frame reset injection; line breaks | tb/serial_agent.sv |
| Input monitor | `serial_in_monitor`: samples `reset`/`in` at every edge (`#1step`) → `line_ap`; frames bytes for coverage → `frame_ap` | tb/serial_agent.sv |
| Output monitor | `serial_out_monitor`: samples `done`/`out_byte` at every edge → one item per `done` cycle, with spacing | tb/serial_agent.sv |
| Predictor | `serial_predictor`: cycle-accurate spec FSM (IDLE/DATA/PARITY/STOP/WAIT_STOP), written only from the MAS | tb/serial_predictor.sv |
| Scoreboard | `serial_scoreboard`: exact-cycle compare, plus missing/unexpected/data/drain/non-vacuous checks | tb/serial_scoreboard.sv |
| Port assertions | `serial_if_sva`: black-box, implementation-independent | sva/serial_if_sva.sv |
| FSM assertions | `serial_dp_wb_sva`: white-box, bound into `serial_dp` | sva/serial_dp_wb_sva.sv |
| Coverage | `serial_frame_cg`, `serial_reset_cg`, `serial_out_cg` (transaction); `cg_fsm` (bound, white-box) | cov/serial_coverage.sv, cov/serial_fsm_cov.sv |
| Tests | `serial_*_test` + sequences | tests/serial_tests.sv, tests/serial_seq_lib.sv |

## 3. Checks

| Check ID | What fails it | Where |
|---|---|---|
| CHK-SB-DATA | `done` at the predicted cycle with the wrong `out_byte` | serial_scoreboard.sv `write_act` |
| CHK-SB-UNEXPECTED | `done` when the model predicts none: a corrupt byte was accepted, a duplicate or extended pulse, early `done`, or `done` from an aborted frame | `write_act` |
| CHK-SB-MISSING | A predicted `done` that did not occur in its exact cycle: lost byte, or late `done` | `write_tick` / `write_act` |
| CHK-SB-DRAIN | A prediction still pending at end of test | `check_phase` |
| CHK-SB-NONVACUOUS | Fewer bytes compared than the test's minimum | `check_phase` |
| A_RST_DONE | `done` high in the cycle after reset | sva/serial_if_sva.sv |
| A_RST_NO_EARLY_DONE | `done` sooner than 11 reset-free samples after reset | sva/serial_if_sva.sv |
| A_DONE_PULSE | `done` high again within 10 cycles: multi-cycle or duplicate pulse | sva/serial_if_sva.sv |
| A_DONE_START / A_DONE_STOP | `done` without a start bit 11 cycles earlier, or without stop = 1 in the previous cycle | sva/serial_if_sva.sv |
| A_DONE_PARITY | `done` for a frame with even parity | sva/serial_if_sva.sv |
| A_DONE_DATA | `out_byte` at `done` ≠ the 8 data samples, LSB first | sva/serial_if_sva.sv |
| A_KNOWN | X/Z on outputs after reset (4-state simulators) | sva/serial_if_sva.sv |
| WB_RST_IDLE, WB_LEGAL_STATE | FSM not in IDLE after reset, or in an undefined encoding | sva/serial_dp_wb_sva.sv |
| WB_IDLE_HOLD / WB_IDLE_START / WB_START_DATA / WB_DATA_NEXT / WB_PARITY_STOP | An arc that is not in the §6 diagram | sva/serial_dp_wb_sva.sv |
| WB_FRAME_TIMING | PARITY not reached exactly 9 cycles after the start-bit sample | sva/serial_dp_wb_sva.sv |
| WB_BITCNT_RANGE | `bit_count` > 7 in DATA | sva/serial_dp_wb_sva.sv |
| WB_PARITY_MODEL | The parity TFF disagrees with the XOR of the 9 sampled bits | sva/serial_dp_wb_sva.sv |
| WB_STOP_GOOD / WB_STOP_BAD | Wrong STOP decision: valid frame not accepted, or invalid frame not sent to WAIT_STOP | sva/serial_dp_wb_sva.sv |
| WB_WAIT_HOLD / WB_WAIT_EXIT | WAIT_STOP left with the line low, or stuck with the line high | sva/serial_dp_wb_sva.sv |
| WB_DONE_SRC | `done` not caused by the STOP state | sva/serial_dp_wb_sva.sv |

Every assertion has a cover property on its antecedent (C_* / WC_*) so a vacuous pass is visible.

## 4. Test scenarios

| TS | Test (`+UVM_TESTNAME`) | Stimulus | Minimum bytes checked |
|---|---|---|---|
| TS-01 | `serial_smoke_test` | The two §17 example waveforms: 0x4B and 0x62 valid, then 0x4B valid and 0x62 with bad parity | 3 |
| TS-02 | `serial_all_data_test` | All 256 byte values with correct parity, 0–3 idle cycles between frames | 256 |
| TS-03 | `serial_parity_err_test` | Every value once with the wrong parity bit, each followed by a valid frame | 256 |
| TS-04 | `serial_stop_err_test` | Stop = 0 with breaks of 0–20 low cycles; parity + stop both bad; stop error running into data-like toggling; each followed by a valid frame | 43 |
| TS-05 | `serial_b2b_test` | 64 frames with zero idle cycles (00, FF, 55, AA, then random) | 64 |
| TS-06 | `serial_err_recovery_test` | Each error class (parity, stop, both, none) followed by a valid frame at gap 0/1/2 | 9 |
| TS-07 | `serial_reset_test` | Reset replacing each frame bit 0..10 (1–3 cycles wide); reset during WAIT_STOP with the line low; 12-cycle reset with the line low; reset on the stop bit; reset right after a `done`; start bit immediately after reset | 15 |
| TS-08 | `serial_line_noise_test` (seeded) | 200 random items, mostly arbitrary line bit patterns (glitches, short lows, stuck-low) plus random frames and idles | 1 |
| TS-09 | `serial_random_test` (seeded, `+N_ITEMS`) | 1500 constrained-random items: data, parity/stop errors, gaps 0–40, breaks, mid-frame resets, idle/low periods | 500 |

## 5. Requirement → test → check → coverage traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-FRM-01 | TS-01..09 (TS-08 glitches) | CHK-SB-UNEXPECTED, A_DONE_START, WB_IDLE_HOLD, WB_IDLE_START | cg_fsm.cp_trans idle_idle/idle_start; cg_frame.cp_gap |
| REQ-FRM-02 | TS-02, TS-05, TS-09 | CHK-SB-DATA, A_DONE_DATA, WB_FRAME_TIMING, WB_DATA_NEXT, WB_BITCNT_RANGE | cg_frame.cp_data (walk1/walk0, lsb_only/msb_only, 00/FF/55/AA); cg_out.cp_out_byte |
| REQ-FRM-03 | TS-03, TS-06 | A_DONE_PARITY, WB_PARITY_STOP, WB_FRAME_TIMING | cg_frame.cp_parity_bit, cg_fsm data_parity/parity_stop |
| REQ-FRM-04 | TS-04, TS-06 | A_DONE_STOP, WB_STOP_GOOD/BAD | cg_frame.cp_outcome stop_err/both_err; cg_fsm.cp_stop_decision |
| REQ-PAR-01 | TS-02, TS-03, TS-09 | CHK-SB-UNEXPECTED/MISSING, A_DONE_PARITY, WB_PARITY_MODEL | cg_frame.x_ones_vs_outcome, x_parity_value_vs_outcome |
| REQ-OUT-01 | all | CHK-SB-DATA/MISSING, WB_STOP_GOOD, WB_DONE_SRC | cg_out.cp_out_byte; cg_fsm stop_idle |
| REQ-OUT-02 | TS-05, TS-07, TS-09 | A_DONE_PULSE, CHK-SB-UNEXPECTED | cg_out.cp_spacing (illegal_bins too_close) |
| REQ-OUT-03 | all | A_KNOWN | — |
| REQ-TIM-01 | all | CHK-SB-MISSING + CHK-SB-UNEXPECTED (exact cycle), A_DONE_START (11-cycle window), WB_FRAME_TIMING | cg_out.cp_spacing |
| REQ-TIM-02 | TS-05, TS-06, TS-09 | CHK-SB-MISSING | cg_frame.cp_gap back_to_back; cg_out.cp_spacing back_to_back (11) |
| REQ-ERR-01 | TS-01, TS-03, TS-06, TS-09 | CHK-SB-UNEXPECTED, A_DONE_PARITY, WB_STOP_BAD | cg_frame.cp_outcome parity_err; cg_fsm.cp_stop_decision parity_err |
| REQ-ERR-02 | TS-04, TS-06, TS-09 | CHK-SB-UNEXPECTED, A_DONE_STOP, WB_STOP_BAD | cg_frame.cp_outcome stop_err/both_err |
| REQ-ERR-03 | TS-06, TS-03 | WB_STOP_BAD, CHK-SB-MISSING/UNEXPECTED on the following frame | cg_fsm stop_wait; cg_frame.x_prev_vs_gap |
| REQ-ERR-04 | TS-04, TS-07, TS-08 | WB_WAIT_HOLD, WB_WAIT_EXIT, CHK-SB-* on the recovery frame | cg_fsm wait_wait/wait_idle; cg_frame.cp_break |
| REQ-RST-01 | TS-07, TS-09, every test (power-on) | A_RST_DONE, WB_RST_IDLE | cg_reset.cp_where |
| REQ-RST-02 | TS-07, TS-09 | A_RST_NO_EARLY_DONE, CHK-SB-UNEXPECTED (predictor drops the frame) | cg_reset.cp_where data_bit[1..8]/parity/stop/wait_stop × cp_line |
| REQ-RST-03 | TS-07 | CHK-SB-MISSING on the post-reset frame | cg_frame.cp_prev after_reset × cp_gap |

## 6. Coverage model

| Group (sampling event) | Coverpoints / crosses | Why it matters |
|---|---|---|
| `serial_frame_cg` (each completed frame on the line) | `cp_data` (zero, ones, 55/AA, LSB/MSB-only, walking 1/0, value quarters), `cp_ones` (popcount 0..8), `cp_parity_bit`, `cp_outcome` (valid / parity / stop / both; `illegal_bins none`), `cp_gap` (0, 1, 2–4, 5–15, 16+), `cp_prev` (outcome of the previous frame, or reset), `cp_break` (WAIT_STOP dwell); crosses `x_parity_value_vs_outcome`, `x_ones_vs_outcome`, `x_prev_vs_gap` | Bit-order and stuck-bit faults; both parity-bit values reaching both verdicts; each error class followed by a back-to-back frame (the WAIT_STOP recovery corner) |
| `serial_reset_cg` (each reset edge) | `cp_where` (idle, D0..D7, parity, stop, WAIT_STOP; `illegal_bins start_bit`) × `cp_line` | Reset in every phase, with both line levels |
| `serial_out_cg` (each `done`) | `cp_out_byte`, `cp_spacing` (first, 11 = back-to-back, 12–15, 16+; `illegal_bins too_close` 1–10) | Output cadence; any spacing under 11 is a protocol violation |
| `serial_fsm_cov.cg_fsm` (every clock, bound) | `cp_state` (`illegal_bins` 6,7), `cp_trans` (all 10 diagram arcs; every other arc `illegal_bins`), `cp_stop_decision` (stop bit × parity verdict) | MAS §16.1 ("FSM transitions are trackable for test coverage") |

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
| Invalid frame goes to IDLE instead of WAIT_STOP | WB_STOP_BAD, CHK-SB-UNEXPECTED (TS-06) | Shipped RTL, BUG-002 |

Mutation results come from `scripts/mutate.sh`; see README.md for the latest table.
