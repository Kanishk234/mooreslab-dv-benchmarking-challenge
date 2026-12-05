# Multi-Channel AXI4 DMA Controller (`dma`): Verification Test Plan

Sources of truth:
- **DMA-MAS-001 v1.2** (`spec/dma_v2_mas.pdf`), including the v1.3 addendum on AXI IDs and outstanding writes (§23–§24). Referred to below as "MAS §n".
- The register description `spec/dma_v2_register.xml`.
- AMBA AXI4 (`AMBAaxi.pdf`) and APB3 (`IHI0024D`) for the bus rules.

DUT configuration verified: N_CH = 8, 32-bit AXI address and data, ID width 4, 12-bit APB address (RTL defaults).

Trace direction: **REQ → stimulus (TS) → observation (monitor) → check (CHK / SVA) → coverage (COV)**. Paths are relative to `entry/`.

## 1. Requirements

| ID | Requirement | Source |
|---|---|---|
| REQ-REG-01 | Per-channel register window at `ch*0x100`: CHANNEL_CONTROL 0x00 {ENABLE[0], IRQ_ENABLE[1], MODE[2] (1 = block), SYNC_ENABLE[3]}, LENGTH_BYTES 0x04, SOURCE 0x08, DESTINATION 0x0C, CHANNEL_STATUS 0x10, SYNC_LATCH 0x14. Fields read back as written. | MAS §11, XML |
| REQ-REG-02 | START (CHANNEL_CONTROL[4]) is a write-one pulse and reads 0. | XML |
| REQ-REG-03 | LENGTH_BYTES writes above 1 MiB (1 048 576) saturate to 1 MiB. | MAS §7.2, XML |
| REQ-REG-04 | Global window at 0xF00: IRQ_STATUS 0x00 (per-channel pending, read-to-clear), IRQ_ENABLE_MASK 0x04 [N_CH-1:0]. | MAS §8.1, XML |
| REQ-REG-05 | Reserved offsets, unmapped channel windows and read-only registers ignore writes, and reserved/unmapped reads return 0. | XML (reserved), AMB-07 |
| REQ-REG-06 | All registers reset to 0. | XML reset values, MAS §10 |
| REQ-STA-01 | CHANNEL_STATUS: BUSY[0] while the channel's transfer is in progress; DONE[1] and ERROR[2] sticky until read (read-to-clear); ERR_CODE[11:4] non-zero after an error. | MAS §8, §11, XML |
| REQ-START-01 | A transfer starts on a START write or a SYNC_LATCH write of 1 while ENABLE = 1, or on an external start pulse (`ch_sync_i[c]`) while ENABLE = 1 and SYNC_ENABLE = 1. Any other start request is ignored. | MAS §7.1, §11.4 |
| REQ-START-02 | Block mode transfers LENGTH_BYTES bytes (saturated). Packet mode transfers one data-bus word (4 bytes). | MAS §7.2, AMB-03 |
| REQ-XFER-01 | Destination bytes `[DST, DST+len)` equal source bytes `[SRC, SRC+len)` as they were when the transfer started. | MAS §6, §7 |
| REQ-XFER-02 | No byte outside `[DST, DST+len)` is written: partial last words use WSTRB. | MAS §7.2 (strobe semantics), §6.4 |
| REQ-XFER-03 | Reads stay within the words that contain `[SRC, SRC+len)`. | MAS §6.4 |
| REQ-AXI-01 | AR/AW/W hold their payload until accepted (AXI4 handshake). | AXI4 §A3.2 |
| REQ-AXI-02 | Bursts are INCR with AxSIZE = bus width (4 bytes). No burst crosses a 4 KB boundary. | MAS §6.4, §17.2; AXI4 §A3.4.1 |
| REQ-AXI-03 | Read bursts walk the source contiguously. Each write burst starts where the previous one ended, including while earlier write bursts are still waiting for their B response. | MAS §6.4; addendum §24.2 |
| REQ-AXI-04 | WLAST on exactly the last beat of each burst. Beat counts match AxLEN. | AXI4 §A3.4 |
| REQ-AXI-05 | ARID = AWID = channel index. All outstanding transactions belong to one descriptor at a time. | Addendum §23.3 |
| REQ-AXI-06 | A B response is consumed only on BVALID && BREADY. | Addendum §24.1 |
| REQ-CMP-01 | DONE is reported only after every byte has been written and every write response received. | MAS §6.4, §8 |
| REQ-ERR-01 | An AXI read or write error response (SLVERR/DECERR) ends the transfer with ERROR, after all outstanding responses are drained. | MAS §8.3 |
| REQ-ERR-02 | A start with zero effective length moves no data and reports ERROR. | MAS §6.1 |
| REQ-ERR-03 | A channel recovers after an error: its next transfer completes normally. | MAS §8.3 |
| REQ-IRQ-01 | `ch_irq[c]` is raised on completion (done or error) when IRQ_ENABLE = 1, and never otherwise. | MAS §8.1 |
| REQ-IRQ-02 | `dma_irq` = OR over channels of completion events masked by IRQ_ENABLE_MASK. | MAS §8.1 |
| REQ-BUF-01 | The data buffer never overflows or underflows: read issue and RREADY respect buffer headroom, so every accepted R beat is written exactly once, in order, even when the write side is slow. | MAS §6.4, §7.3, §9.3 |
| REQ-ARB-01 | Channels are served fairly: with several channels requesting, every channel is served (no starvation); each channel's transfers complete in order. | MAS §9.3, §12.2 |
| REQ-RST-01 | Reset is active-low and **synchronous**: sampled at the rising edge. A pulse that covers no rising edge has no effect. | MAS §5.3, §10 |
| REQ-RST-02 | During reset the AXI master VALIDs and the interrupts are low. After reset all registers read their reset values and new transfers work. | MAS §10; AXI4 §A3.1.2 |

### 1.1 Spec ambiguities and resolutions

| ID | Ambiguity | Resolution in this entry |
|---|---|---|
| AMB-01 | Error code values are not listed in the MAS. | Only "ERR_CODE ≠ 0 after an error" is checked (CHK-ERRCODE). |
| AMB-02 | Whether a global interrupt event needs the channel's IRQ_ENABLE as well as the mask bit. | Required when IRQ_ENABLE = 1 and mask = 1. With IRQ_ENABLE = 0, a `dma_irq` pulse for a masked-in completion is tolerated (CHK-IRQ allows it). |
| AMB-03 | Packet mode length. | One data-bus word (4 bytes). |
| AMB-04 | The external start input is level- or edge-sensitive. | Stimulus uses one-cycle pulses only, which both readings treat the same way. |
| AMB-05 | The interrupt output's width (pulse or level). | `ch_irq` completion is detected at its first high cycle; the pulse width is not checked. |
| AMB-06 | Re-triggering a channel that already has a transfer in progress. | Not exercised. The scoreboard warns (`TB-RETRIGGER`) if it happens. |
| AMB-07 | Read value of reserved/unmapped addresses. | 0 (XML reserved fields read 0). |
| AMB-08 | Exact cycle at which DONE/ERROR/IRQ_STATUS become visible after the last AXI response. | DONE/ERROR are accepted from the last response up to 16 cycles later (window for IRQ_ENABLE = 0). A completion interrupt must arrive within 64 cycles (CHK-IRQ-LATE). Register reads inside the window accept either value. |
| AMB-09 | Unaligned SOURCE/DESTINATION. | Not specified. Stimulus uses word-aligned addresses with any byte length. |
| AMB-10 | Round-robin arbitration granularity (per descriptor or per burst) and the exact rotation. | Not predicted cycle by cycle. End-to-end results, the one-descriptor-at-a-time rule (§23.3) and draining (no starvation) are checked. |
| AMB-11 | SYNC_LATCH read value while a start is pending. | Read 0 when the channel is idle. Not checked while a transfer is pending or active. |

## 2. Environment

| Role | Component | File |
|---|---|---|
| Host driver | `dma_host_driver`: APB3 master (SETUP then ACCESS until PREADY), one-cycle external start pulses, synchronous reset, reset glitch strictly between rising edges | tb/dma_host_agent.sv |
| Host monitor | `dma_host_monitor`: completed APB accesses; interrupts, external starts and reset level at each edge | tb/dma_host_agent.sv |
| AXI slave | `dma_axi_slave`: reactive byte-addressed memory. Random READY, random R gaps, in-order B after random latency (so several write bursts are outstanding), WSTRB honoured, address-selected SLVERR/DECERR regions | tb/dma_axi_slave.sv |
| AXI monitor | `dma_axi_monitor`: every AR/AW/W/R/B handshake and reset edge | tb/dma_axi_slave.sv |
| Predictor | `dma_predictor`: register model (fields, saturation, W1P start, sticky read-to-clear status and IRQ_STATUS) and start rules | tb/dma_predictor.sv |
| Scoreboard | `dma_scoreboard`: per-transfer tracking from start to completion, AXI burst rules, byte-level write checking against the source snapshot, completion, interrupts, drain | tb/dma_scoreboard.sv |
| SVA | `dma_sva`: reset, handshake stability, burst legality, ID agreement, X checks, covers | sva/dma_sva.sv |
| Coverage | `dma_xfer_cg`, `dma_burst_cg`, `dma_reg_cg`, `dma_irq_cg` | cov/dma_coverage.sv |

The source buffer is snapshotted when the scoreboard sees the start (APB write or external pulse), so the expected data does not depend on DUT timing.

## 3. Checks

| Check | Fails when | Where |
|---|---|---|
| CHK-REG | APB read data ≠ register model (bits whose timing is open are masked, AMB-08/11) | dma_scoreboard.sv |
| CHK-ERRCODE | CHANNEL_STATUS.ERR_CODE = 0 after an error completion | dma_scoreboard.sv |
| CHK-AXI-UNEXPECTED | AR/AW for a channel with no started transfer; R/W/B with nothing outstanding | dma_scoreboard.sv |
| CHK-ONE-DESC | A new AR/AW with a different ID while bursts of another ID are outstanding | dma_scoreboard.sv |
| CHK-ID | AxID or BID ≠ channel index | dma_scoreboard.sv |
| CHK-BURST | Burst type ≠ INCR, AxSIZE ≠ 2, or burst crosses a 4 KB boundary | dma_scoreboard.sv |
| CHK-RD-ADDR / CHK-RD-RANGE | Read burst not contiguous from SOURCE; more bytes read than the transfer covers | dma_scoreboard.sv |
| CHK-AW-ADDR | Write burst does not start at DESTINATION + bytes already issued | dma_scoreboard.sv |
| CHK-WLAST | WLAST missing or early | dma_scoreboard.sv |
| CHK-WR-RANGE | A strobed byte falls outside `[DST, DST+len)` | dma_scoreboard.sv |
| CHK-WDATA | A written byte ≠ the source byte at the same offset | dma_scoreboard.sv |
| CHK-COMPLETE | Completion before all bytes are written and all responses received; DONE with missing bytes | dma_scoreboard.sv |
| CHK-COPY | Destination memory ≠ source snapshot at completion | dma_scoreboard.sv |
| CHK-IRQ | `ch_irq` with IRQ_ENABLE = 0 or with no transfer in progress; `dma_irq` inconsistent with `ch_irq` & IRQ_ENABLE_MASK | dma_scoreboard.sv |
| CHK-IRQ-LATE | No completion interrupt within 64 cycles of the last AXI response | dma_scoreboard.sv |
| CHK-DRAIN | A started transfer never completed by the end of the test | dma_scoreboard.sv |
| CHK-NONVACUOUS | Fewer transfers / compared bytes / register reads / error completions than the test's floor | dma_scoreboard.sv |
| SEQ-ERR / SEQ-ZERO / SEQ-TIMEOUT | An error transfer reports DONE instead of ERROR; a channel never reports completion | tests/dma_seq_lib.sv |
| A_RST_VALID / A_RST_IRQ | VALID or interrupt high during reset | sva/dma_sva.sv |
| A_AR_HOLD / A_AW_HOLD / A_W_HOLD | Payload changes or VALID drops before READY | sva/dma_sva.sv |
| A_AR_INCR / A_AW_INCR / A_AR_4KB / A_AW_4KB / A_AXI_ALIGNED | Burst legality at the pins | sva/dma_sva.sv |
| A_SAME_ID | ARID ≠ AWID while both valid | sva/dma_sva.sv |
| A_KNOWN | X/Z on master outputs (4-state simulators) | sva/dma_sva.sv |

Each assertion group has covers (`C_*`) showing that its antecedents occur.

## 4. Tests

| TS | Test | Stimulus | Floors |
|---|---|---|---|
| TS-01 | `dma_smoke_test` | One 64-byte block transfer with IRQ, one 20-byte transfer without IRQ | 2 transfers, 84 bytes |
| TS-02 | `dma_reg_test` | Reset values; random writes and read-back of every field on all channels; LENGTH saturation (1 MiB + n, 0xFFFFFFFF); reserved offsets; unmapped windows 8–14; IRQ mask; write to read-only IRQ_STATUS | 200 register reads |
| TS-03 | `dma_len_test` | 26 lengths: 1–8, 12, 60–68, 124–132, 256, 1020–1028, 4096, 4100, 6000 | 26 transfers, 20 000 bytes |
| TS-04 | `dma_4k_test` | Source/destination placed 4–252 bytes below a 4 KB page with different offsets; one 8 KB+ transfer across several pages | 8 transfers |
| TS-05 | `dma_multi_test` | All 8 channels started back to back, 4 rounds, random lengths, IRQ on/off | 32 transfers |
| TS-06 | `dma_err_test` | Read SLVERR, read DECERR, write SLVERR, write DECERR (3 each), each followed by a recovery transfer; one error channel among 7 normal ones | 30 transfers, 13 errors |
| TS-07 | `dma_zero_test` | LENGTH = 0 on 4 channels, each followed by a normal transfer | 4 errors |
| TS-08 | `dma_sync_test` | External start pulses (two channel groups); SYNC_LATCH software start in block and packet mode; packet mode via START; ignored starts (ENABLE = 0 via START, SYNC_LATCH, external; SYNC_ENABLE = 0 external) | 17 transfers |
| TS-09 | `dma_irq_test` | IRQ_ENABLE × IRQ_ENABLE_MASK × done/error; IRQ_STATUS read-to-clear; several channels completing together with mask 0x55 | 16 transfers, 4 errors |
| TS-10 | `dma_reset_test` | Synchronous reset (1–4 edges) while all channels run; register reset values; new transfers afterwards; 4 rounds | 16 transfers |
| TS-11 | `dma_glitch_test` | A 2 ns reset pulse between rising edges while all channels run; transfers must complete unaffected | 24 transfers |
| TS-12 | `dma_random_test` (seeded) | 12 rounds: random channel subsets, lengths 0–3000, packet/block, START / SYNC_LATCH / external start, IRQ settings, error regions, random READY, R gaps and B latency | 30 transfers |
| TS-13 | `dma_fifo_test` (directed + seeded) | 24 transfers: six fixed lengths (777–6000 bytes) then 18 random lengths, with source offsets anywhere in a 4 KB page with reads at full rate (READY 100 %, no R gaps) and the write side throttled (WREADY 15 %, B latency 4–16), so the data buffer fills and RREADY back-pressure and read-headroom limits are exercised | 24 transfers, 29 000 bytes |

`dma_random_test`, `dma_multi_test`, `dma_reset_test` and `dma_err_test` also run with several seeds in the regression (`tests/random.list`).

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-REG-01/02 | TS-02, all | CHK-REG | dma_reg_cg.x_off_dir |
| REQ-REG-03 | TS-02 | CHK-REG (LENGTH read-back) | dma_reg_cg.cp_off len |
| REQ-REG-04 | TS-02, TS-09 | CHK-REG (IRQ_STATUS, mask) | dma_reg_cg.x_goff_dir |
| REQ-REG-05 | TS-02 | CHK-REG | dma_reg_cg reserved, cp_ch unmapped |
| REQ-REG-06 | TS-02, TS-10 | CHK-REG | — |
| REQ-STA-01 | all (polling), TS-06, TS-07 | CHK-REG (BUSY/DONE/ERROR), CHK-ERRCODE | dma_xfer_cg.cp_out |
| REQ-START-01 | TS-08, TS-12 | CHK-AXI-UNEXPECTED (ignored starts), CHK-DRAIN | dma_xfer_cg.cp_start, x_start_mode |
| REQ-START-02 | TS-08, TS-12 | CHK-COMPLETE, CHK-WR-RANGE | dma_xfer_cg.cp_mode, x_len_mode |
| REQ-XFER-01 | all transfer tests | CHK-WDATA, CHK-COPY | dma_xfer_cg.cp_len |
| REQ-XFER-02 | TS-03, TS-12 | CHK-WR-RANGE | dma_xfer_cg.cp_len sub_word, few_words |
| REQ-XFER-03 | TS-03 | CHK-RD-RANGE | dma_burst_cg.x_dir_beats |
| REQ-AXI-01 | all | A_AR_HOLD, A_AW_HOLD, A_W_HOLD | C_AR_STALL, C_W_STALL |
| REQ-AXI-02 | TS-03, TS-04 | CHK-BURST, A_*_INCR, A_*_4KB | dma_burst_cg.x_dir_4k, dma_xfer_cg.x_len_split, C_AR_4K_END, C_AW_4K_END |
| REQ-AXI-03 | TS-03, TS-04, TS-05, TS-12 | CHK-RD-ADDR, CHK-AW-ADDR | dma_burst_cg.x_wr_out (AW with 1, 2, 3+ writes outstanding), C_AW_WHILE_B |
| REQ-AXI-04 | all | CHK-WLAST | dma_burst_cg.cp_beats |
| REQ-AXI-05 | TS-05, TS-12 | CHK-ID, CHK-ONE-DESC, A_SAME_ID | dma_xfer_cg.x_ch_out, cp_conc |
| REQ-AXI-06 | all | CHK-AXI-UNEXPECTED (B), CHK-COMPLETE | C_B_ERR |
| REQ-CMP-01 | all | CHK-COMPLETE, CHK-IRQ-LATE | dma_xfer_cg.cp_out done |
| REQ-ERR-01 | TS-06, TS-09, TS-12 | CHK-COMPLETE (drain), CHK-REG ERROR bit, SEQ-ERR | dma_xfer_cg.cp_out rd/wr × slverr/decerr; C_R_ERR, C_B_ERR |
| REQ-ERR-02 | TS-07, TS-12 | CHK-AXI-UNEXPECTED, CHK-IRQ (second completion), SEQ-ZERO | dma_xfer_cg.cp_out zero_len |
| REQ-ERR-03 | TS-06, TS-07 | CHK-COPY on the recovery transfer | dma_xfer_cg.x_ch_out |
| REQ-IRQ-01 | TS-09, all | CHK-IRQ, CHK-IRQ-LATE | dma_irq_cg.x_all |
| REQ-IRQ-02 | TS-09, TS-12 | CHK-IRQ | dma_irq_cg.x_all, C_DMA_IRQ, C_MULTI_IRQ |
| REQ-ARB-01 | TS-05, TS-12 | CHK-DRAIN, SEQ-TIMEOUT, CHK-ONE-DESC | dma_xfer_cg.cp_conc |
| REQ-BUF-01 | TS-13, TS-12 | CHK-WDATA, CHK-COPY, CHK-RD-RANGE | C_RREADY_LOW (DUT back-pressures R because the buffer is full) |
| REQ-RST-01 | TS-11 | CHK-DRAIN, SEQ-TIMEOUT, CHK-REG (registers survive the glitch) | — (directed) |
| REQ-RST-02 | TS-10 | A_RST_VALID, A_RST_IRQ, CHK-REG after reset | — (directed) |

## 6. Coverage model

| Group (sampling event) | Content | Why |
|---|---|---|
| `dma_xfer_cg` (each checked completion) | `cp_len` (0, 1–3, 4, 5–64, 65–1024, >1024), `cp_mode`, `cp_start` (START / SYNC_LATCH / external), `cp_ch`, `cp_out` (done, rd/wr × SLVERR/DECERR, zero length), `cp_split` (4 KB split needed), `cp_conc` (other channels in flight). Crosses: channel × outcome, length × mode, start × mode, length × split. `cp_zero_rule`: **illegal bin** `zero_reported_done` (a zero-length start completing as DONE) | Every channel reaching every outcome; sub-word tails; start paths; concurrency |
| `dma_burst_cg` (each AR/AW) | direction × beats (1, 2–7, 8–15, 16, >16), burst ending exactly on a 4 KB boundary, write bursts outstanding at AW (0/1/2/3+). **Illegal bins**: burst type other than INCR, AxSIZE other than 2, a burst crossing a 4 KB boundary | Burst splitting rules and the outstanding-write case of addendum §24.2 |
| `dma_reg_cg` (each APB access) | every channel register and reserved range × read/write, global registers × read/write, channel windows 0–7 and unmapped 8–14 | Register map completeness |
| `dma_irq_cg` (each completion) | IRQ_ENABLE × mask bit × error | Interrupt routing matrix of §8.1 |
| `dma_resp_cg` (each R beat and B handshake) | response class (OKAY, SLVERR, DECERR; **illegal bin** EXOKAY) × channel (R / B); read error position in the burst (single, first, middle, last beat) | Error classes of §8.3 and §16 on both response channels, including an error mid-burst, which tests the drain-before-report rule |

## 7. What could go wrong, and what catches it

| Failure mode | Caught by |
|---|---|
| Write address not advanced per issued burst (reused while B is outstanding) | CHK-AW-ADDR, CHK-WDATA, CHK-COPY (TS-03/04/05) |
| Last partial word written with full strobes | CHK-WR-RANGE (TS-03 lengths not a multiple of 4) |
| Burst crosses 4 KB / wrong burst type or size | CHK-BURST, A_*_4KB, A_*_INCR (TS-04) |
| Data corrupted or bytes misordered | CHK-WDATA, CHK-COPY |
| DONE before the last B / error before drain | CHK-COMPLETE |
| Error response ignored (reports DONE) | SEQ-ERR, CHK-REG ERROR bit |
| Zero-length start moves data or reports twice | CHK-AXI-UNEXPECTED, CHK-IRQ, SEQ-ZERO |
| Start accepted while disabled / external start without SYNC_ENABLE | CHK-AXI-UNEXPECTED (TS-08) |
| Interrupt without IRQ_ENABLE, mask ignored | CHK-IRQ (TS-09) |
| Sticky status not cleared on read, or lost | CHK-REG (polling everywhere) |
| LENGTH not saturated | CHK-REG (TS-02) |
| Data buffer overflow: an accepted R beat dropped when the buffer is full | CHK-WDATA, CHK-COPY (TS-13 throttles writes so the buffer fills) |
| Channel starved by arbitration | CHK-DRAIN, SEQ-TIMEOUT (TS-05) |
| Asynchronous instead of synchronous reset | TS-11: transfers stop (CHK-DRAIN, SEQ-TIMEOUT), registers cleared (CHK-REG) |
| VALID high during reset | A_RST_VALID |
| Handshake violations | A_*_HOLD |
