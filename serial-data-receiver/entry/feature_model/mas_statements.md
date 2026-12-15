# MAS statement extraction (independent of the test plan)

Every behavioural or structural statement in `spec/serial_dp_mas.pdf` (MAS-SERIAL-RX-001 v1.0), read section by section
from the PDF and written down before looking at the plan's requirement list. Each statement gets a SPEC-nn ID and is then
mapped to the requirement(s) that verify it, or marked with why it needs none (`Scope:` informational, not observable
at the ports, or outside the block). `scripts/check_spec_extract.py` diffs this list against `testplan.md` §1: every
mapped REQ must exist, every REQ-* in the plan must be reached by at least one statement, and every statement must be
mapped or scoped. A requirement no statement reaches would be invented; a statement nothing covers would be a gap.

| ID | MAS § | Statement (paraphrased) | Verified by |
|---|---|---|---|
| SPEC-01 | 2.1 | Data arrives serially, least significant bit first | REQ-FRM-02 |
| SPEC-02 | 2.1 | Reception is validated with a start bit, an odd-parity check and a stop bit | REQ-FRM-01, REQ-PAR-01, REQ-FRM-04 |
| SPEC-03 | 2.1 | A received byte is output together with a done flag | REQ-OUT-01 |
| SPEC-04 | 2.1 | Only the receive path is specified; no transmit or higher protocol | Scope: outside the block |
| SPEC-05 | 3.1, 4.4, 10.1 | Single synchronous clock domain | REQ-RST-01 |
| SPEC-06 | 3.2, 4.1 | Byte output with a one-cycle valid signal | REQ-OUT-02 |
| SPEC-07 | 3.2, 4.2, 6.2 | An 8-bit serial-to-parallel shift register forms the output byte | REQ-FRM-02, REQ-OUT-01 |
| SPEC-08 | 4.4 | A start bit is a 0 on the line | REQ-FRM-01 |
| SPEC-09 | 4.4 | The stop bit must be 1 | REQ-FRM-04, REQ-ERR-02 |
| SPEC-10 | 4.4, 6.3, 13.1 | Data plus parity bit must have odd parity for the byte to be valid | REQ-PAR-01, REQ-ERR-01 |
| SPEC-11 | 5.2 | Ports: clk, reset (active-high synchronous), in (1 bit); out_byte (8 bit), done (1 bit) | REQ-RST-01, REQ-OUT-01, REQ-OUT-03 |
| SPEC-12 | 5.2 | out_byte is the byte after a successful reception | REQ-OUT-01, REQ-OUT-04 |
| SPEC-13 | 5.2 | done indicates a complete and valid byte | REQ-OUT-01, REQ-ERR-01, REQ-ERR-02 |
| SPEC-14 | 5.3, 15 | No compile-time parameters; DATA_WIDTH 8, parity fixed to odd | Scope: the RTL has no parameters; the fixed values (8 data bits, odd parity) are REQ-FRM-02 and REQ-PAR-01 |
| SPEC-15 | 5.4 | A frame is start, 8 data, parity, stop (the "10 cycles" count is AMB-02) | REQ-FRM-02, REQ-FRM-03, REQ-FRM-04, REQ-TIM-01 |
| SPEC-16 | 5.4 | done is asserted for a single clock on successful reception | REQ-OUT-02 |
| SPEC-17 | 6 diagram | Reset enters IDLE | REQ-RST-01 |
| SPEC-18 | 6 diagram | IDLE waits for in == 0, then START | REQ-FRM-01 |
| SPEC-19 | 6 diagram | START moves to DATA on the next clock (AMB-01) | REQ-TIM-01 |
| SPEC-20 | 6 diagram | DATA shifts in a bit per clock while bit_count < 7, then PARITY | REQ-FRM-02 |
| SPEC-21 | 6 diagram | PARITY moves to STOP on the next clock | REQ-FRM-03 |
| SPEC-22 | 6 diagram | STOP with in == 1 and odd parity: valid byte, done, back to IDLE | REQ-OUT-01, REQ-TIM-02 |
| SPEC-23 | 6 diagram | STOP with in == 0 or bad parity: invalid frame, WAIT_STOP | REQ-ERR-03 |
| SPEC-24 | 6 diagram | WAIT_STOP waits until the line is high, then IDLE | REQ-ERR-04 |
| SPEC-25 | 6.1 | Six-state FSM: IDLE, START, DATA, PARITY, STOP, WAIT_STOP (state labels: AMB-01, AMB-08) | REQ-FRM-01, REQ-ERR-03 |
| SPEC-26 | 6.3 | Parity checker toggles on each bit over data and parity | REQ-PAR-01 |
| SPEC-27 | 7.1 | Bits enter the shift register during DATA; the parity bit enters the checker in PARITY | REQ-FRM-02, REQ-FRM-03 |
| SPEC-28 | 7.1 | out_byte is latched when the stop bit is verified | REQ-OUT-04 |
| SPEC-29 | 7.3 | No FIFO or queue: direct serial-to-parallel | REQ-OUT-04 |
| SPEC-30 | 8.1, 14.1, 16.1 | FSM state and done are observable for debug; FSM transitions trackable for coverage | Scope: no port; observed white-box (cg_fsm, WB_*), AMB-06 |
| SPEC-31 | 8.1, 16.2 | Parity and stop errors are flagged internally, not on ports | Scope: no port and no flag nets in the RTL (ISSUE-001); behaviour covered by REQ-ERR-01, REQ-ERR-02 |
| SPEC-32 | 8.2, 9.1, 9.3 | One global FSM sequences reception; no pipeline, no hazards | REQ-TIM-01 |
| SPEC-33 | 8.3, 13.3, 17 | A parity failure or a stop bit other than 1 discards the data | REQ-ERR-01, REQ-ERR-02 |
| SPEC-34 | 9.2, 12.2 | Fixed latency of 10 cycles from start to done | REQ-TIM-01 |
| SPEC-35 | 10.2 | Reset is active-high and synchronous | REQ-RST-01 |
| SPEC-36 | 10.3 | On reset the FSM enters IDLE and waits for a start bit | REQ-RST-01, REQ-RST-02, REQ-RST-03 |
| SPEC-37 | 11 | No runtime-configurable registers, no register map | Scope: nothing to configure |
| SPEC-38 | 12.1 | Throughput of one byte every 10 cycles (ISSUE-002: an 11-bit frame cannot repeat every 10) | REQ-TIM-02 |
| SPEC-39 | 12.3, 12.4, 18, 19 | Resource estimate, scalability, coding style, power, DFT, limitations, future work | Scope: informational |
| SPEC-40 | 13.2, 14.2, 9.4, 16.3 | Security model, QoS, power domains, system debug integration | Scope: not applicable to the block |
| SPEC-41 | 17 | Waveforms: 0x4B and 0x62 received with a done pulse each; 0x4B then 0x62 with bad parity gives one done; a frame with a stop bit error is discarded; out_byte undefined (hatched) outside done (AMB-05) | REQ-OUT-01, REQ-ERR-01, REQ-ERR-02, REQ-OUT-04, REQ-TIM-01 |
| SPEC-42 | 5.2, 18.1 | Synthesizable RTL with defined outputs after reset | REQ-OUT-03 |
| SPEC-43 | 10.3, 6 diagram | After reset the receiver is ready for the next start bit | REQ-RST-03 |
