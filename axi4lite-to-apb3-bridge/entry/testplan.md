# Test plan: AXI4-Lite to APB3 bridge (`axi2apb_bridge`)

Source of truth: *Micro-Architecture Specification, MAS AXI to APB Bridge*, v1.0/1.0a (cited as §n), together with the bundled AMBA AXI (IHI0022) and APB (IHI0024) specifications and the IP-XACT register file `axi2apb_bridge_registers.xml`. The RTL was read only to find interfaces, parameters and likely corner cases. Every expected value in the testbench comes from the MAS.

DUT configuration verified: `ADDR_WIDTH = 32`, `DATA_WIDTH = 32` (MAS default). The 64-bit option builds with `+define+BR_DW=64` (see README), but its register map is not specified (AMB-11), so it is not part of the regression.

## 1. Requirements

| ID | Requirement | Spec |
|---|---|---|
| REQ-RST-01 | After reset: FSM idle, no APB select, no AXI response valid, registers at their reset values (ID 0xA2B3_0001, CTRL 0x1, TIMEOUT 0x1000, STATUS/ERR_ADDR/ERR_INFO 0). | §4.1, §9.2 |
| REQ-RST-02 | While ARESETn = 0: AWREADY = WREADY = ARREADY = 0, BVALID = RVALID = 0, PSEL = PENABLE = 0. | §4.1 |
| REQ-RST-03 | Reset assertion is asynchronous: the outputs reach their reset values without waiting for a clock edge. | §4.1, §8.2 |
| REQ-RST-04 | Reset during a transaction discards it (no response afterwards), and the bridge recovers to normal operation. | §8.2 |
| REQ-AXI-01 | AW and W are accepted independently and in either order; the APB transfer starts only after both are captured. | §4.2, §7.3, §8.2 |
| REQ-AXI-02 | BVALID/RVALID stay asserted with stable BRESP/RRESP/RDATA until the handshake. | §11, AXI |
| REQ-AXI-03 | Single outstanding transaction: no request READY, APB transfer or second response while a transaction is in progress. | §2, §7.3, §11 |
| REQ-ORD-01 | Responses are returned in acceptance order. | §2 |
| REQ-ORD-02 | Write-first: when a write (AW or W) and a read are presented in the same cycle, the write is accepted and the read is held off (no AR handshake). | §7.3, §7.4, §8.2 |
| REQ-APB-01 | Every APB transfer is one SETUP cycle (PSEL = 1, PENABLE = 0) followed by ACCESS (PENABLE = 1); PENABLE implies PSEL. | §6, §7.3, §11 |
| REQ-APB-02 | PADDR, PWRITE and PWDATA are stable from SETUP through the end of ACCESS, including wait states. | §6, §8.2, §11 |
| REQ-APB-03 | PRDATA and PSLVERR are used only from the ACCESS cycle in which PREADY = 1. | §6.2, §11 |
| REQ-APB-04 | The transfer ends in the cycle PREADY is sampled high (PENABLE drops). | §6, APB |
| REQ-WR-01 | A full-word write (all WSTRB set) issues exactly one APB write of WDATA. | §5.1, §6.1 |
| REQ-WR-02 | A partial write (one or more WSTRB bits clear, including WSTRB = 0) issues an APB read of the word, merges WDATA into the byte lanes whose WSTRB bit is set, and writes the merged word back. | §5.1 |
| REQ-WR-03 | PSLVERR or a timeout in the RMW read phase aborts the write-back and returns SLVERR. | §5.1, §7.4 |
| REQ-RD-01 | A read issues one APB read and returns RDATA = PRDATA with OKAY. | §6.2 |
| REQ-ADDR-01 | 0x0000_0000-0x0000_0FFF is the internal control block (no APB transfer); every other address is forwarded with PADDR = AXI address. | §9, §9.1 |
| REQ-ADDR-02 | The low log2(DATA_W/8) address bits are ignored (treated as 0) when forming PADDR. | §5 |
| REQ-ADDR-03 | All accesses are naturally aligned, including control-block accesses (AMB-07). | §5 |
| REQ-ERR-01 | PSLVERR maps to SLVERR (2'b10). | §2, §8.1 |
| REQ-ERR-02 | An APB-window access with CTRL.ENABLE = 0 returns DECERR (2'b11) and issues no APB transfer. | §8.1, §9.3, §7.4 |
| REQ-ERR-03 | The control block answers OKAY even while disabled; reserved offsets read as zero and ignore writes; writes to RO registers are ignored with OKAY. | §8.1, §9.2 |
| REQ-TO-01 | With CTRL.TO_EN = 1, an APB transfer still not ready after TIMEOUT.TO_CYCLES wait states is abandoned and answered with SLVERR (AMB-03). | §7.4, §9.3, §9.4 |
| REQ-TO-02 | With CTRL.TO_EN = 0 the bridge waits for PREADY indefinitely. | §9.3 |
| REQ-TO-03 | The timeout covers the RMW read phase and the write phase. | §5.1, §9.3 |
| REQ-CSR-01 | Registers reset to the §9.2 values. | §9.2 |
| REQ-CSR-02 | CTRL[1:0] and TIMEOUT[15:0] are RW with byte strobes; reserved bits read 0. | §9.3, §9.4 |
| REQ-CSR-03 | On every error response: STATUS.LAST_ERR_VALID = 1 and LAST_ERR_CODE (01 PSLVERR, 10 DECERR, 11 TIMEOUT), ERR_ADDR = failing address, ERR_INFO = {TIMEOUT, DECODE_ERR, APB_PSLVERR, IS_WRITE}. | §9.5, §9.6 |
| REQ-PERF-01 | With zero wait states and no back-pressure, the response VALID is asserted 4 cycles after acceptance (CAPTURE_AXI, APB_SETUP, APB_ACCESS, RETURN_RESP); a partial write adds 2 cycles; each wait state and each back-pressure cycle adds 1. | §10, §7.4 |
| REQ-PERF-02 | A DECERR response is valid in the cycle after CAPTURE_AXI (no APB phase). | §7.4 |

## 2. Ambiguities and how the environment resolves them

| ID | Issue | Resolution |
|---|---|---|
| AMB-01 | The RTL has no explicit CAPTURE_AXI state; it uses one IDLE cycle with both capture flags set. | Checks use the cycle timing from §10 and §7.4, not state names. The timing matches. |
| AMB-02 | The release latency through the §4.1 two-flop synchronizer is not stated. | Not checked. The driver waits for READY after release; only values during reset are checked (REQ-RST-02/03). |
| AMB-03 | §7.4 says "timeout counter reaches TO_CYCLES". When counting starts and whether PREADY in the boundary cycle wins are not stated. | A transfer with exactly TO_CYCLES wait states completes. If PREADY is still low in ACCESS cycle TO_CYCLES + 1, the transfer is abandoned at the end of that cycle. TO_CYCLES = 0 aborts at the first not-ready ACCESS cycle. Checked by CHK-TO on both sides of the boundary. |
| AMB-04 | STATUS.BUSY when STATUS is read over AXI: the read is itself a transaction in progress. | The model predicts 1, and the scoreboard masks bit 0 of STATUS reads. |
| AMB-05 | ERR_ADDR is "address of last errored transaction": AXI address as issued, or aligned? | The AXI address as issued is expected. All error-path tests use aligned addresses, so this choice does not affect the bug count. |
| AMB-06 | Control-block access latency is not specified. | Checked only as a liveness bound: response within 4 cycles of the start of service. |
| AMB-07 | The §5 alignment sentence names PADDR. Whether it also applies to the control block is implied by "All accesses are treated as naturally aligned". | Applied to the control block. BUG-005 cites this. |
| AMB-08 | RDATA on SLVERR/DECERR responses is not specified. | Not checked. |
| AMB-09 | WSTRB = 0 is a "partial write" under §5.1's definition. | Expected: RMW that writes the unchanged word back. Covered by COV-STRB `none`. |
| AMB-10 | Accepting AW/W in IDLE while a read is captured but not yet started. | Allowed (the state is IDLE and write storage is free); responses must follow acceptance order (REQ-ORD-01). |
| AMB-11 | Register layout for DATA_W = 64 is not specified. | Register checks apply to the 32-bit configuration only. |

## 3. Verification environment

| Component | Role | File |
|---|---|---|
| AXI master driver | Independent AW/W processes with per-channel delays; AR; B/R READY policies (pre-asserted, 0-n cycles of back-pressure); same-cycle write+read races; reset at any point in a transaction, on an edge or mid-cycle; random payload while VALID is low | tb/br_axi_agent.sv |
| AXI monitor | Every handshake at the rising edge; B/R VALID start cycle; reset edges | tb/br_axi_agent.sv |
| APB slave responder | Reactive: wait states and PSLVERR chosen per transfer by address region; memory model; random PRDATA/PREADY/PSLVERR outside the completing ACCESS cycle | tb/br_apb_agent.sv |
| APB monitor | Reconstructs SETUP/ACCESS/wait transfers, including aborted ones | tb/br_apb_agent.sv |
| Predictor | Register model, decode, enable/DECERR, RMW plan, merge, timeout rule, error recording, all from the MAS | tb/br_predictor.sv |
| Scoreboard | Per-edge ordered processing of AXI and APB events; transfer, data, response and cycle-timing checks | tb/br_scoreboard.sv |
| Assertions | Reset, APB protocol, AXI response hold, single outstanding, write-first, alignment, plus checks on the stimulus side | sva/br_sva.sv |
| Coverage | Six covergroups sampled on checked transactions | cov/br_coverage.sv |

## 4. Checks

| ID | What is checked | Where |
|---|---|---|
| CHK-APB-UNEXPECTED | No APB transfer for control-block, DECERR or idle cycles; no extra transfers | scoreboard |
| CHK-APB-DIR / CHK-APB-ADDR | Direction and aligned PADDR of every planned transfer | scoreboard |
| CHK-APB-WDATA | Full write: WDATA. RMW: read-leg PRDATA merged with WDATA per WSTRB | scoreboard |
| CHK-APB-TIMING | First SETUP at acceptance + 2; RMW write SETUP the cycle after the read leg ends | scoreboard |
| CHK-TO | Abort only with TO_EN = 1 and exactly TO_CYCLES + 1 not-ready ACCESS cycles; no completion after more than TO_CYCLES waits | scoreboard |
| CHK-RESP | BRESP/RRESP code; B for writes, R for reads | scoreboard |
| CHK-RDATA | RDATA = PRDATA (APB read), or the register model value (control block) | scoreboard |
| CHK-RESP-EARLY | No response before all planned APB transfers | scoreboard |
| CHK-RESP-TIMING | VALID at last-ACCESS + 1; DECERR at acceptance + 2; register access within 4 cycles | scoreboard |
| CHK-RESP-UNEXPECTED | No response without an accepted transaction | scoreboard |
| CHK-DRAIN | Nothing accepted and unanswered at end of test | scoreboard |
| CHK-NONVACUOUS | Per-test floors on responses, APB transfers and error responses | scoreboard |
| A_RST_OUTPUTS | REQ-RST-02 at every edge in reset | sva |
| A_RST_ASYNC | REQ-RST-03: outputs safe 1 ns after ARESETn falls | sva |
| A_PENABLE_PSEL, A_SETUP_ACCESS, A_WAIT_HOLD, A_ACCESS_END | REQ-APB-01/02/04 | sva |
| A_PADDR_ALIGNED, A_PADDR_WINDOW | REQ-ADDR-02, REQ-ADDR-01 | sva |
| A_BVALID_HOLD, A_RVALID_HOLD | REQ-AXI-02 | sva |
| A_ONE_RESP, A_RESP_NO_APB, A_READY_IDLE | REQ-AXI-03 | sva |
| A_WRITE_FIRST | REQ-ORD-02 | sva |
| A_KNOWN | No X/Z on control outputs (4-state simulators) | sva |
| M_*VALID_HOLD | The AXI driver obeys VALID/payload hold (stimulus legality) | sva |

## 5. Tests

| ID | Test | Scenario | Floors (resp / APB / err) |
|---|---|---|---|
| TS-01 | `br_smoke_test` | ID, CTRL, TIMEOUT read/write; full write, read back; partial write (RMW), read back; unwritten location; 3 wait states | 12 / 8 / – |
| TS-02 | `br_csr_test` | All registers and reserved offsets at reset; writes to RO/reserved ignored; TIMEOUT and CTRL byte strobes incl. WSTRB = 0; reserved bits; register access while disabled; 60 random register operations | 100 / – / – |
| TS-03 | `br_apb_rw_test` | 300 random reads/full writes (address pool plus random window addresses), random channel delays, back-pressure, 0-4 wait states | 300 / 300 / – |
| TS-04 | `br_strobe_test` | All 16 WSTRB values with 0-2 wait states, read back; partial writes into read-leg and write-leg error regions | 80 / 100 / 32 |
| TS-05 | `br_error_test` | PSLVERR on read, full write, RMW read leg, RMW write leg; DECERR on read/full/partial write while disabled (also into the error region); register access while disabled; error registers after every case; 120 operations with 30 % random PSLVERR | 150 / – / 30 |
| TS-06 | `br_timeout_test` | TO_CYCLES ∈ {0, 1, 3, 8, 16}: exactly at the limit and one beyond, on reads, full writes, RMW read leg, RMW write leg, never-ready slave; TO_EN = 0 with 90-200 wait states, and TO_EN = 0 with TO_CYCLES = 0 (a counter that ignores TO_EN would abort at once); reset-value threshold | 60 / – / 30 |
| TS-07 | `br_ordering_test` | AW before W and W before AW (1-4 cycles), 25 same-cycle write+read races, B/R back-pressure -1..4, 60 back-to-back requests | 120 / 100 / – |
| TS-08 | `br_reset_test` | 40 transactions with reset asserted 0-9 cycles in (idle, capture, APB setup/access, response), on an edge or mid-cycle; registers back to reset values; traffic recovers | 80 / – / – |
| TS-09 | `br_unaligned_test` | APB reads/writes/partial writes with low address bits 1-3; ID/CTRL/TIMEOUT through unaligned offsets | 20 / 12 / – |
| TS-10 | `br_random_test` | 600 weighted-random items mixing all of the above (seeded) | 450 / 300 / 10 |

## 6. Traceability

| Requirement | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-RST-01 | TS-01, TS-02, TS-08 | CHK-RDATA (register reset values), A_RST_OUTPUTS | COV-CSR |
| REQ-RST-02 | all (power-on), TS-08 | A_RST_OUTPUTS | COV-RST |
| REQ-RST-03 | TS-08, TS-10 | A_RST_ASYNC | COV-RST x_phase_mid |
| REQ-RST-04 | TS-08, TS-10 | CHK-RESP-UNEXPECTED, CHK-APB-UNEXPECTED, CHK-DRAIN, recovery reads | COV-RST cp_phase |
| REQ-AXI-01 | TS-07, TS-03, TS-10 | CHK-APB-TIMING (from the later handshake), CHK-APB-WDATA | COV-TXN cp_order, x_kind_order |
| REQ-AXI-02 | TS-07, TS-03 | A_BVALID_HOLD, A_RVALID_HOLD | COV-TXN cp_bp, x_kind_bp |
| REQ-AXI-03 | all | A_ONE_RESP, A_RESP_NO_APB, A_READY_IDLE, CHK-RESP-UNEXPECTED | COV-TXN cp_queued |
| REQ-ORD-01 | TS-07, TS-10 | scoreboard acceptance-order queue (CHK-RESP, CHK-RDATA) | COV-TXN cp_queued |
| REQ-ORD-02 | TS-07, TS-10 | A_WRITE_FIRST | C_RACE |
| REQ-APB-01/02/04 | all with APB traffic | A_PENABLE_PSEL, A_SETUP_ACCESS, A_WAIT_HOLD, A_ACCESS_END | COV-TXN cp_waits, C_WAIT_STATE, C_LONG_WAIT |
| REQ-APB-03 | TS-03, TS-04, TS-10 (responder noise) | CHK-RDATA, CHK-APB-WDATA (RMW merge), CHK-RESP | COV-TXN x_kind_waits |
| REQ-WR-01 | TS-01, TS-03, TS-07 | CHK-APB-DIR/ADDR/WDATA, CHK-APB-UNEXPECTED | COV-STRB full |
| REQ-WR-02 | TS-01, TS-04, TS-07, TS-10 | CHK-APB-DIR (read then write), CHK-APB-WDATA (merge), CHK-APB-TIMING (write leg) | COV-STRB all bins, C_RMW |
| REQ-WR-03 | TS-04, TS-05, TS-06 | CHK-APB-UNEXPECTED (no write-back), CHK-RESP | COV-ERR x_src_leg rmw_read |
| REQ-RD-01 | TS-01, TS-03, TS-10 | CHK-RDATA, CHK-RESP | COV-TXN apb_rd |
| REQ-ADDR-01 | TS-01, TS-02, TS-10 | CHK-APB-UNEXPECTED, CHK-APB-ADDR, A_PADDR_WINDOW | COV-TXN cp_kind |
| REQ-ADDR-02 | TS-09, TS-10 | A_PADDR_ALIGNED, CHK-APB-ADDR | COV-TXN cp_low, x_kind_low |
| REQ-ADDR-03 | TS-09, TS-10 | CHK-RDATA | COV-TXN x_kind_low |
| REQ-ERR-01 | TS-04, TS-05, TS-10 | CHK-RESP | COV-ERR pslverr, COV-STRB x_strb_resp |
| REQ-ERR-02 | TS-05, TS-10 | CHK-RESP, CHK-APB-UNEXPECTED, CHK-RESP-TIMING | COV-ERR decerr, COV-TXN dec_* |
| REQ-ERR-03 | TS-02, TS-05 | CHK-RESP, CHK-RDATA | COV-CSR x_reg_en |
| REQ-TO-01 | TS-06, TS-10 | CHK-TO, CHK-RESP, CHK-RESP-TIMING | COV-TO x_thr_out |
| REQ-TO-02 | TS-06 | CHK-TO (abort with TO_EN = 0 is an error) | COV-TO-OFF x_thr_waits, illegal timeout_while_disabled |
| REQ-TO-03 | TS-06 | CHK-TO, CHK-APB-UNEXPECTED | COV-ERR timeout × rmw_read / write |
| REQ-CSR-01/02 | TS-02, TS-08 | CHK-RDATA | COV-CSR x_reg_dir |
| REQ-CSR-03 | TS-05, TS-06 | CHK-RDATA on STATUS/ERR_ADDR/ERR_INFO after each error | COV-ERR |
| REQ-PERF-01 | all with APB traffic | CHK-APB-TIMING, CHK-RESP-TIMING | COV-TXN cp_waits, cp_bp |
| REQ-PERF-02 | TS-05, TS-10 | CHK-RESP-TIMING | COV-TXN dec_* |

## 7. Functional coverage

| ID | Covergroup | Content |
|---|---|---|
| COV-TXN | `br_txn_cg` | kind (7) × response (with illegal EXOKAY), × wait class (0/1/2-4/5-15/16+), × AW/W order, × address low bits, × B/R back-pressure; queued-behind-another flag |
| COV-STRB | `br_strb_cg` | All 16 WSTRB values in named groups (full, none, byte, half, three-byte, sparse) × OKAY/SLVERR |
| COV-ERR | `br_err_cg` | Error source (PSLVERR/timeout/DECERR) × leg (read, RMW read, write) |
| COV-TO | `br_to_cg` | TO_CYCLES class (0/1/2-15/16+) × outcome (below limit / exactly at limit / aborted) |
| COV-TO-OFF | `br_to_off_cg` | TO_EN = 0: TO_CYCLES zero/non-zero × wait states (none / 1-15 / 16+); illegal bin for any timeout while disabled |
| COV-CSR | `br_csr_cg` | Each register and the reserved space × read/write, × bridge enabled/disabled |
| COV-RST | `br_rst_cg` | Phase hit by reset (idle/accepted/APB/response) × on-edge vs mid-cycle |
| SVA covers | `C_*` in br_sva.sv | Wait state, 8-cycle wait, timeout abort, PSLVERR, RMW turn-around, B/R back-pressure, race, AW-before-W, W-before-AW, DECERR, unaligned request, reset during APB / response |

## 8. Failure modes and the checks that catch them

| Fault | Caught by (shown by mutation testing in README) |
|---|---|
| READY high during reset | A_RST_OUTPUTS (BUG-001, M01) |
| Synchronous reset | A_RST_ASYNC (BUG-002, M02) |
| Read accepted beside a pending write | A_WRITE_FIRST (BUG-003, M03) |
| PADDR not aligned | A_PADDR_ALIGNED, CHK-APB-ADDR (BUG-004, M04) |
| Unaligned register decode | CHK-RDATA (BUG-005, M05) |
| Wrong RMW merge lanes | CHK-APB-WDATA (M06) |
| Partial write without RMW | CHK-APB-DIR (M07) |
| Timeout off by one | CHK-TO (M08) |
| Read data corruption | CHK-RDATA (M09) |
| Wrong STATUS error code | CHK-RDATA (M10) |
| Wrong register reset value | CHK-RDATA / CHK-RESP (M11) |
| Response dropped without READY | A_BVALID_HOLD (M12) |
| Wait states ignored | CHK-RDATA / CHK-RESP-TIMING (M13) |
| Wrong ERR_ADDR | CHK-RDATA (M14) |
| Timeout while disabled | CHK-TO (M15) |
