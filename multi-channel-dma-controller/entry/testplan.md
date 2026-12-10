# Multi-Channel AXI4 DMA Controller (`dma`): Verification Test Plan

Sources of truth:
- **DMA-MAS-001 v1.2** (`spec/dma_v2_mas.pdf`), including the v1.3 addendum on AXI IDs, outstanding writes and the RTL's ID assertions (§23–§26, pages 12–15 of the same PDF). Referred to below as "MAS §n".
- The register description `spec/dma_v2_register.xml`.
- AMBA AXI4 (`AMBAaxi.pdf`) and APB3 (`IHI0024D`) for the bus rules.

Trace direction: **REQ → stimulus (TS) → observation (monitor) → check (CHK / SVA) → coverage (COV)**. Paths are relative to `entry/`.

## 0. Configuration and parameter range

| Parameter | Verified value | Supported by the environment | Notes |
|---|---|---|---|
| `N_CH` | 8 (RTL default, all regressions) | 1–15 via `DEFINES=+define+DMA_N_CH=<n>` (`tb/dma_pkg.sv`). `scripts/regress.sh` also builds N_CH = 4 (`NCH_CONFIGS`, default "4") and runs every directed test plus the random tests at the first seed on it; count floors scale by N_CH/8 there (`dma_base_test::scale`), and TS-08 uses channels 0–2 instead of 4–6 for its packet-mode and ignored-start cases | 15 is the register-map limit: window 0xF is the global window. AXI ID width 4 also caps it at 16. |
| `AXI_ADDR_W` / `AXI_DATA_W` | 32 / 32 | 32 / 32 only | **Waiver W-01 (DATA_W = 64 not verified), pending MAS-owner sign-off (query Q-01).** MAS §7.2/§15 allow a 64-bit data bus, but the sample bundle's `AXI4_if` is 32-bit and the `dma` top is shipped with `AXI_DATA_W = 32`. The scoreboard, strobe and 4 KB rules assume 4-byte beats (AxSIZE = 2). Risk accepted until sign-off: strobe placement, beat count and 4 KB splitting at 8-byte beats are unchecked. Closing W-01 needs a 64-bit `AXI4_if`, AxSIZE = 3 in CHK-BURST / `A_*_INCR`, and an 8-lane `dma_wbeat_cg.cp_strb`. |
| AXI ID width | 4 (bundle `AXI4_if`) | 4 | IDs = channel index. |
| APB address | 12 bits | 12 bits | `APB_if` of the bundle. |

Tie-offs and environment assumptions:
- `apb.Pclk` = `clk`, `apb.Presetn` = `axi.ARESETn` = `rstn` (one synchronous reset domain, MAS §10).
- The bundle's `APB_if` has no PSLVERR, and the DUT ties PREADY high. The APB checker still bounds PREADY wait states, and the driver has a 64-cycle PREADY timeout (`APB-TIMEOUT`).
- The AXI slave never returns EXOKAY (illegal bin), and RID = ARID, BID = AWID.
- SOURCE and DESTINATION are always word aligned in stimulus (AMB-09, open query). Lengths are any byte count.
- Negative stimulus: the AXI slave can inject wrong RID / BID values (TS-19, `cfg.id_fault_r/b`). The RTL's design-time assertions (MAS §24.3) must flag each injected fault exactly once. `scripts/run.sh` matches the counts one for one and fails the run otherwise.

## 1. Requirements

| ID | Requirement | Source |
|---|---|---|
| REQ-REG-01 | Per-channel register window at `ch*0x100`: CHANNEL_CONTROL 0x00 {ENABLE[0], IRQ_ENABLE[1], MODE[2] (1 = block), SYNC_ENABLE[3]}, LENGTH_BYTES 0x04, SOURCE 0x08, DESTINATION 0x0C, CHANNEL_STATUS 0x10, SYNC_LATCH 0x14. Fields read back as written. | MAS §11, XML |
| REQ-REG-02 | START (CHANNEL_CONTROL[4]) is a write-one pulse and reads 0. | XML |
| REQ-REG-03 | LENGTH_BYTES saturates on write: a value above 1048576 is stored and read back as 1048576, any value up to 1048576 reads back as written. A block-mode transfer therefore never exceeds 1 MiB. | Register XML, LENGTH_BYTES description (\"Writes above 1048576 are saturated to the RTL max block size\"); MAS §6.1, §11.2, §15 |
| REQ-REG-04 | Global window at 0xF00: IRQ_STATUS 0x00 (per-channel pending, read-to-clear), IRQ_ENABLE_MASK 0x04 [N_CH-1:0]. | MAS §8.1, XML |
| REQ-REG-05 | Reserved offsets, unmapped channel windows and read-only registers ignore writes. Reserved and unmapped reads return 0. | XML (reserved), AMB-07 |
| REQ-REG-06 | All registers reset to 0, including ERR_CODE, which stays 0 until the channel's first error. | XML reset values, MAS §10 |
| REQ-STA-01 | CHANNEL_STATUS: BUSY[0] while the channel's transfer is in progress. DONE[1] and ERROR[2] are sticky until read (read-to-clear), and the bit set reflects the outcome (DONE for a clean transfer, ERROR for a failed one). ERR_CODE[11:4] is non-zero after an error. | MAS §8, §11, XML |
| REQ-STA-03 | CHANNEL_STATUS.ERR_CODE holds the code of the last error completion until the next error (a later clean transfer or a new start does not clear it); 0 from reset until the first error (BUG-011). | XML ERR_CODE "Last error code captured", MAS §8.1 "last failure cause" |
| REQ-START-01 | A transfer starts on a START write or a SYNC_LATCH write of 1 while ENABLE = 1, or on an external start pulse (`ch_sync_i[c]`) while ENABLE = 1 and SYNC_ENABLE = 1. Any other start request is ignored. An external start is judged on the register state before a same-edge APB write. | MAS §7.1, §11.4 |
| REQ-START-02 | Block mode transfers LENGTH_BYTES bytes (saturated). Packet mode transfers one data-bus word (4 bytes). | MAS §7.2, AMB-03 |
| REQ-START-03 | The transfer uses the LENGTH/SOURCE/DESTINATION values latched at its start. Reprogramming them while the channel is busy affects only the next transfer. A start request while busy runs once, after the current transfer (AMB-06). | MAS §7.1, §11 |
| REQ-START-04 | An external start is an event: the rising edge of `ch_sync_i[c]` starts at most one transfer. An input held high over many cycles starts one transfer, not one per cycle and not a new one each time the previous completes. | MAS §6.1 ("captures start conditions"), §7.1, XML SYNC_LATCH ("an external start **event** was latched") |
| REQ-START-05 | SYNC_LATCH.LATCHED reads 1 only for an external start event whose request is not yet accepted; a software start (CTRL.START or a SYNC_LATCH write) does not set it (BUG-012). | XML SYNC_LATCH.LATCHED, MAS §11.2 |
| REQ-XFER-01 | Destination bytes `[DST, DST+len)` equal source bytes `[SRC, SRC+len)` as they were when the transfer started. | MAS §6, §7 |
| REQ-XFER-02 | No byte outside `[DST, DST+len)` is written: partial last words use WSTRB. | MAS §7.2 (strobe semantics), §6.4 |
| REQ-XFER-03 | Reads stay within the words that contain `[SRC, SRC+len)`. | MAS §6.4 |
| REQ-AXI-01 | AR/AW/W hold their payload until accepted (AXI4 handshake). | AXI4 §A3.2 |
| REQ-AXI-02 | Bursts are INCR with AxSIZE = bus width (4 bytes) and at most MAX_BURST_BEATS beats (16 in the verified configuration). No burst crosses a 4 KB boundary. | Configured MAX_BURST_BEATS (MAS §15 parameter table, value 16; RTL `BURST_MAX`), MAS §6.4, §17.2; 4 KB rule AXI4 §A3.4.1 |
| REQ-AXI-03 | Read bursts walk the source contiguously. Each write burst starts where the previous one ended, including while earlier write bursts are still waiting for their B response. | MAS §6.4; addendum §24.2 |
| REQ-AXI-04 | WLAST on exactly the last beat of each burst, and beat counts match AxLEN. W never precedes its AW. | AXI4 §A3.4, addendum §24.2 |
| REQ-AXI-05 | ARID = AWID = channel index. All outstanding transactions belong to one descriptor at a time. | Addendum §23.3 |
| REQ-AXI-07 | At most MAX_OUTSTANDING_TXNS (4, the DUT default) read transactions and at most 4 write transactions are outstanding at any time; a transaction is outstanding from its AR/AW handshake until its RLAST / B handshake. | MAS §15 (MAX_OUTSTANDING_TXNS "Limit on concurrently outstanding transactions"), §9.1, §6.4 |
| REQ-AXI-06 | A B response is consumed only on BVALID && BREADY. BREADY and RREADY are not withheld indefinitely. | Addendum §24.1 |
| REQ-APB-01 | The register port follows APB3: SETUP then ACCESS, stable address/data, PREADY known and bounded, PRDATA known on a completed read. | APB3 §3, MAS §5.2 |
| REQ-CMP-01 | DONE is reported only after every byte has been written and every write response received. | MAS §6.4, §8 |
| REQ-ERR-01 | An AXI read or write error response (SLVERR/DECERR) ends the transfer with ERROR, after all outstanding responses are drained. This also holds when the error arrives after partial progress (burst k > 0, with several writes outstanding). | MAS §8.3 |
| REQ-ERR-02 | A start with zero effective length moves no data and reports ERROR. | MAS §6.1 |
| REQ-ERR-03 | A channel recovers after an error: its next transfer completes normally. | MAS §8.3 |
| REQ-IRQ-01 | `ch_irq[c]` is raised on completion (done or error) when IRQ_ENABLE = 1, and never otherwise. | MAS §8.1 |
| REQ-IRQ-02 | `dma_irq` = OR over channels of completion events masked by IRQ_ENABLE_MASK. | MAS §8.1 |
| REQ-IRQ-04 | `dma_irq` is the level OR(IRQ_STATUS & IRQ_ENABLE_MASK): high while a masked-in bit is pending, including a bit that was pending before its mask bit was set, until IRQ_STATUS is read (BUG-010). | XML IRQ_STATUS "sticky pending", IRQ_ENABLE_MASK "contribution to the global IRQ", MAS §8.1, §11.3, §11.4 |
| REQ-IRQ-03 | IRQ_STATUS bits are cleared by reading IRQ_STATUS and by reset. A cleared bit stays 0 until the next completion. | MAS §8.1, §10, XML |
| REQ-AXI-08 | An unexpected RID or BID (not the ID of the outstanding descriptor) is flagged by the RTL's ID assertions: one message per wrong beat or response. | MAS addendum §24.3 |
| REQ-DQ-01 | When the descriptor queue is full, a start request is held pending (not lost, not duplicated) and is accepted once the engine frees a slot. SYNC_LATCH.LATCHED reads 1 while the request waits. The queued transfers drain in grant order. | MAS §6.2, §7.3; XML SYNC_LATCH; AMB-11 |
| REQ-STA-02 | SYNC_LATCH.LATCHED (bit 0) reads 1 from an accepted start until the descriptor queue accepts the request, and 0 when idle or once the request is queued. Bits 31:1 read 0. | XML SYNC_LATCH, AMB-11 |
| REQ-PERF-01 | With a full-rate slave, a long block transfer streams write data at close to one beat per cycle. | MAS §12.1 |
| REQ-BUF-01 | The data buffer never overflows or underflows. Read issue and RREADY respect buffer headroom, so every accepted R beat is written exactly once, in order, even when the write side is slow. | MAS §6.4, §7.3, §9.3 |
| REQ-ARB-01 | Channels are served round-robin. While a channel waits, no other channel is served twice (bounded wait). Each channel's transfers complete in order. | MAS §9.3, §12.2 |
| REQ-RST-01 | Reset is active-low and **synchronous**: sampled at the rising edge. A pulse that covers no rising edge has no effect. | MAS §5.3, §10 |
| REQ-RST-02 | During reset, the AXI master VALIDs and the interrupts are low. After reset all registers and pending interrupts read their reset values and new transfers work. This includes resets that hit an APB access (the write is lost) or pending completions. | MAS §10; AXI4 §A3.1.2 |

### 1.1 Spec ambiguities and resolutions

Each ambiguity is closed with a DV decision, so every check has a defined expected value. The MAS author can override any decision. The Status column says which check or test changes if they do. Confirmed RTL bugs are listed separately in `dut_bugs/`; none of them depends on an ambiguity below.

| ID | Ambiguity | Resolution in this entry | Owner | Status |
|---|---|---|---|---|
| AMB-01 | Error code values are not listed in the MAS. | Only "ERR_CODE ≠ 0 after any error since reset" (the last failure cause is kept, REQ-STA-03) and "ERR_CODE = 0 from reset until the first error" are checked (CHK-ERRCODE). | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (codes listed): CHK-ERRCODE compares the exact code per error type |
| AMB-02 | Whether a global interrupt event needs the channel's IRQ_ENABLE as well as the mask bit. | Required when IRQ_ENABLE = 1 and mask = 1 (predicted per completion). With IRQ_ENABLE = 0 the completion still sets IRQ_STATUS (MAS §11.3: OR of Done/Error), so `dma_irq` follows it under the mask (REQ-IRQ-04); before the model books such a completion (at the CHANNEL_STATUS read), `dma_irq` high is allowed from the end of the transfer's AXI work. | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (IRQ_ENABLE gates `dma_irq`): the 16-cycle tolerance becomes an error; override (it does not): `dma_irq` predicted from the mask alone |
| AMB-03 | Packet mode length. | One data-bus word (4 bytes). | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (packet = LENGTH bytes): REQ-START-02 and CHK-COPY use LENGTH for packet mode |
| AMB-04 | The external start input is level- or edge-sensitive. | Edge: one rising edge is one start event (REQ-START-04). MAS §6.1 has the channel *capture* a start condition and the XML calls it an external start *event*; a level that relaunches the channel after every completion is neither. TS-08 holds inputs high for 400 cycles over short transfers; the scoreboard starts one transfer per rising edge. The shipped RTL is level-sensitive: BUG-009. | MAS author (spec owner); TB lead (resolution) | Closed (DV decision; edge reading confirmed by the XML wording). Override (level-sensitive intended): the scoreboard starts a transfer on every edge the input is high and the channel is idle, and BUG-009 is withdrawn |
| AMB-05 | The interrupt output's width (pulse or level). | The rising edge of `ch_irq[c]` is the completion event. A level that stays high is not a second completion. `dma_irq` is a level that follows IRQ_STATUS & MASK (REQ-IRQ-04, from the XML sticky-pending and mask definitions) and is compared every cycle by CHK-IRQ-LEVEL. | MAS author (spec owner); TB lead (resolution) | Closed (XML text; BUG-010). `ch_irq` width stays open (rising edge = event) |
| AMB-06 | Re-triggering a channel that already has a transfer in progress. | A start request while the channel holds a request is resolved by whether the DUT has already accepted that request into the descriptor queue. Not yet accepted: the new START replaces its parameters (one transfer, latest values). Accepted: the request is latched and runs once after the current transfer, with the register values at the re-trigger. A later request before then replaces the latched values. Acceptance is internal, so a re-trigger before the transfer's first AR is kept as an early candidate. The first AR then decides: ARADDR = the candidate's SOURCE (and not the original's) means replaced, otherwise latched (`dma_scoreboard::owner_for_request`). BUSY stays 1 while the re-triggered transfer runs: the XML defines BUSY as "1 = channel active", and the channel is active while its queued descriptor executes. CHK-REG compares BUSY for re-triggered transfers like any other. The shipped RTL clears BUSY when the first descriptor completes although the queued one is still running: BUG-008. | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (re-trigger ignored while busy): CHK-RETRIGGER inverts; TS-15/TS-20 expect one transfer per busy period |
| AMB-07 | Read value of reserved/unmapped addresses. | 0 (XML reserved fields read 0). | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (other read value): CHK-REG expected value for reserved/unmapped reads changes |
| AMB-08 | Exact cycle at which DONE/ERROR/IRQ_STATUS become visible after the last AXI response. | DONE/ERROR are accepted from the last response up to 16 cycles later. A completion interrupt must arrive within 64 cycles (CHK-IRQ-LATE). Register reads inside the window accept either value. The completing read is still checked for the outcome bit (CHK-STATUS-OUTCOME). | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (exact cycle given): STATUS_WIN and IRQ_LATE become that cycle |
| AMB-09 | Unaligned SOURCE/DESTINATION, and transfers that reach the top of the 32-bit address space. | Not specified. Stimulus uses word-aligned addresses with any byte length and stays below 0xE000_0000 except in the error regions. A_AR_ALIGNED / A_AW_ALIGNED are DV-decision checks under this resolution. | MAS author (spec owner); TB lead (resolution) | **Open: query Q-02 sent to the MAS owner** asking whether unaligned SOURCE/DESTINATION and address wrap are supported. Excluded until answered. If supported: stimulus adds unaligned addresses and transfers ending at 0xFFFF_FFFF, CHK-COPY / CHK-RD-RANGE cover them, and the two alignment assertions are removed |
| AMB-10 | Round-robin arbitration granularity (per descriptor or per burst) and the exact rotation. | Per descriptor (follows from §23.3, one descriptor at a time). Rotation: classic round-robin, the priority pointer moves to the channel after the one just accepted (MAS §6.3 "fair service ... rotates only when a request is accepted", §14 "bounded wait"). Checked on every accepted grant inside the arbiter (A_ARB_RR_ORDER, white-box) and, at the AXI port, by the bound CHK-ARB-WAIT. The shipped RTL advances the pointer by one per accept instead (BUG-007). | MAS author (spec owner); TB lead (resolution) | Closed (DV decision). Override (pointer advances by one per accept, whoever won): `+define+DMA_ARB_ROTATE_PLUS1` makes A_ARB_RR_ORDER check that rotation; (per-burst arbitration): CHK-ARB-WAIT counts bursts instead of descriptors |
| AMB-11 | SYNC_LATCH read value while a start is pending. | LATCHED records external starts only (REQ-START-05, XML text; BUG-012): it reads 0 for a software start. LATCHED = 1 from an accepted external start until the descriptor queue accepts the request (XML: "an external sync start was latched"; the RTL clears it at acceptance). It reads 0 when idle, and 0 once the newest request is queued (after its first AR at the latest). The read is predicted as 1 only when the queue is provably full, which is black-box: the engine has been busy with one descriptor since before ≥ 8 other non-zero requests, each made ≥ ACCEPT_MAX = 16 cycles before this one (work-conserving arbitration accepts within 16 cycles when there is room). Otherwise the read is not checked. TS-20 rep 1 makes 3 such reads with an external start; rep 0 checks 0 for a software start with the queue full. | MAS author (spec owner); TB lead (resolution) | Closed (XML text; BUG-012) |

## 2. Environment

| Role | Component | File |
|---|---|---|
| Host driver | `dma_host_driver`: APB3 master (edge-aligned SETUP, then ACCESS until PREADY with a 64-cycle timeout), one-cycle external start pulses, synchronous reset, reset in the ACCESS cycle of an APB write, reset glitch strictly between rising edges | tb/dma_host_agent.sv |
| Host monitor | `dma_host_monitor`: completed APB accesses; at each edge with activity, the interrupts, external starts, reset level and PSEL | tb/dma_host_agent.sv |
| AXI slave | `dma_axi_slave`: reactive byte-addressed memory. Random READY, random R gaps, in-order B after random latency (so several write bursts are outstanding), WSTRB honoured, address-selected SLVERR/DECERR regions (read response per beat address, write response per burst address) | tb/dma_axi_slave.sv |
| AXI monitor | `dma_axi_monitor`: every AR/AW/W/R/B handshake, with the cycles VALID waited for READY, and every reset edge | tb/dma_axi_slave.sv |
| Predictor | `dma_predictor`: register model (fields, saturation, W1P start, sticky read-to-clear status and IRQ_STATUS, ERR_CODE reset rule) and start rules | tb/dma_predictor.sv |
| Scoreboard | `dma_scoreboard`: per-transfer tracking from start to completion (including latched re-triggers), AXI burst rules, byte-level write checking against the source snapshot, completion and outcome, interrupts, arbitration bound, drain | tb/dma_scoreboard.sv |
| SVA | `dma_sva` (AXI master side and interrupts) and `dma_apb_sva` (APB3 port), both instantiated in `tb_top` | sva/dma_sva.sv |
| SVA (Tier 2) | `dma_occ_sva`, bound into `dma_fifo` (data buffer) and `dma_desc_queue` (descriptor queue): no push when full, no pop when empty, count consistent | sva/dma_sva.sv, tb/tb_top.sv |
| SVA support | `dma_sva_pkg`: UVM-free failure counter and cover-hit table used by every checker (the test reads them into its verdict) | sva/dma_sva_pkg.sv |
| Coverage | twelve covergroups, listed in §6 (`dma_apb_phase_cg` is cycle-sampled in `cov/dma_apb_phase_cov.sv`) | cov/dma_coverage.sv, cov/dma_apb_phase_cov.sv |

The source buffer is snapshotted when the scoreboard sees the start (APB write or external pulse), so the expected data does not depend on DUT timing.

## 3. Checks

| Check | Fails when | Where |
|---|---|---|
| CHK-REG | APB read data ≠ register model (bits whose timing is open are masked, AMB-08/11) | dma_scoreboard.sv |
| CHK-STATUS-OUTCOME | The CHANNEL_STATUS read that reports a completion shows DONE = 0 for a clean transfer or ERROR = 0 for a failed one, or shows the other bit when it was not already sticky | dma_scoreboard.sv |
| CHK-ERRCODE | ERR_CODE = 0 after any error completion since reset (a new start or clean transfer must not clear it, BUG-011), or ≠ 0 with no error since reset | dma_scoreboard.sv |
| CHK-AXI-UNEXPECTED | AR/AW for a channel with no started transfer; R/W/B with nothing outstanding | dma_scoreboard.sv |
| CHK-ONE-DESC | A new AR/AW with a different ID while bursts of another ID are outstanding | dma_scoreboard.sv |
| CHK-ID | ARID, AWID, RID or BID ≠ channel index | dma_scoreboard.sv |
| CHK-BURST | Burst type ≠ INCR, AxSIZE ≠ 2, or burst crosses a 4 KB boundary | dma_scoreboard.sv |
| CHK-RD-ADDR / CHK-RD-RANGE | Read burst not contiguous from SOURCE; more bytes read than the transfer covers | dma_scoreboard.sv |
| CHK-AW-ADDR | Write burst does not start at DESTINATION + bytes already issued | dma_scoreboard.sv |
| CHK-WLAST | WLAST missing or early | dma_scoreboard.sv |
| CHK-WR-RANGE | A strobed byte falls outside `[DST, DST+len)` | dma_scoreboard.sv |
| CHK-WDATA | A written byte ≠ the source byte at the same offset (after a read error: for every byte read with OKAY) | dma_scoreboard.sv |
| CHK-COMPLETE | Completion before all bytes are written and all responses received; DONE with missing bytes | dma_scoreboard.sv |
| CHK-COPY | Destination memory ≠ source snapshot at completion | dma_scoreboard.sv |
| CHK-IRQ | `ch_irq` rising with IRQ_ENABLE = 0 or with no transfer in progress; `dma_irq` low at a predicted masked-in completion, or high outside every allowed window | dma_scoreboard.sv |
| CHK-IRQ-LATE | No completion interrupt within 64 cycles of the last AXI response | dma_scoreboard.sv |
| CHK-IRQ-LEVEL | Every cycle: `dma_irq` low while a settled IRQ_STATUS bit is pending under the mask, or high with none pending and none about to be (2-cycle grace after IRQ_STATUS read, mask write, reset) (REQ-IRQ-04, BUG-010) | dma_scoreboard.sv |
| CHK-OUTS | An AR (AW) handshake while 4 read (write) transactions are already outstanding (REQ-AXI-07) | dma_scoreboard.sv |
| CHK-ARB-WAIT | A channel starts a second descriptor while another started channel is still waiting for its first AXI request | dma_scoreboard.sv |
| CHK-RETRIGGER | A start accepted while busy never ran by the end of the test (the latched transfer is otherwise checked like any transfer) | dma_scoreboard.sv |
| CHK-DRAIN | A started transfer never completed, or finished its AXI work without a completion report, by the end of the test | dma_scoreboard.sv |
| CHK-ID-FAULT | TS-19: the scoreboard's count of wrong RID/BID values seen ≠ the count the slave injected (and `run.sh` NEG-CHECK: the RTL flagged a different number) | dma_scoreboard.sv, scripts/run.sh |
| CHK-STATUS-LATE | IRQ_ENABLE = 0: a CHANNEL_STATUS read more than 16 cycles (STATUS_WIN) after the transfer's AXI work ended shows neither DONE nor ERROR | dma_scoreboard.sv |
| CHK-THROUGHPUT | TS-14: W beats per cycle over a clean ≥ 64 KiB transfer, first to last W beat, below `cfg.min_w_rate_pct` (85 %) | dma_scoreboard.sv |
| CHK-REG (LATCHED) | SYNC_LATCH.LATCHED ≠ the AMB-11 prediction (1 while the descriptor queue is provably full, 0 idle / once queued) | dma_scoreboard.sv, dma_predictor.sv |
| ILLEGAL BIN HIT | A sampled `illegal_bins` value (coverpoint, cross, or a `cov/fcov_exclusions.txt` mirror): `fcov_union.py --run` prints it and `run.sh` fails the run | scripts/run.sh |
| CHK-NONVACUOUS | Fewer transfers / compared bytes / register reads / error completions / re-triggers / queue-full reads / throughput measurements / arbitration observations than the test's floor | dma_scoreboard.sv |
| SEQ-ERR / SEQ-ZERO / SEQ-TIMEOUT / SEQ-BUSY | An error transfer reports DONE instead of ERROR; a channel never reports completion; BUSY never seen | tests/dma_seq_lib.sv |
| APB-TIMEOUT | PREADY low for 64 ACCESS cycles | tb/dma_host_agent.sv |
| COV-REQ | A coverage event the test is written to reach was not reached (directed test missed its target) | cov/dma_coverage.sv |
| A_RST_VALID / A_RST_IRQ | VALID or interrupt high during reset | sva/dma_sva.sv |
| A_AR_HOLD / A_AW_HOLD / A_W_HOLD | Payload changes or VALID drops before READY | sva/dma_sva.sv |
| A_WLAST / A_W_HAS_AW | WLAST ≠ (beat == AWLEN of its AW, from an AWLEN FIFO); W beat with no accepted AW | sva/dma_sva.sv |
| A_W_LIVE / A_R_LIVE / A_B_LIVE | W owed for an accepted AW but WVALID low for 1024 cycles; RREADY low against RVALID for 2048 cycles; BREADY low against BVALID for 64 cycles | sva/dma_sva.sv |
| A_AR_INCR / A_AW_INCR / A_AR_4KB / A_AW_4KB / A_AR_ALIGNED / A_AW_ALIGNED | Burst legality at the pins: INCR, AxSIZE = 2, at most 16 beats, inside a 4 KB page, word aligned | sva/dma_sva.sv |
| A_ARB_RR_ORDER / A_ARB_ONEHOT / A_ARB_WORK_CONSERVING | White-box, bound into `dma_rr_arbiter`: an accepted grant that is not the first requester after the channel served last (AMB-10); more than one grant or a grant without a request; a request with no grant. Covers C_ARB_CONTEND, C_ARB_PASS, C_ARB_WRAP | sva/dma_sva.sv (`dma_arb_sva`) |
| A_SAME_ID / A_ID_RANGE_AR / A_ID_RANGE_AW | ARID ≠ AWID while both valid; ID ≥ N_CH | sva/dma_sva.sv |
| A_KNOWN / A_KNOWN_AR / A_KNOWN_AW / A_KNOWN_W | X/Z on control outputs, or on a payload while its VALID is high (4-state simulators) | sva/dma_sva.sv |
| A_APB_SETUP_ACCESS / A_APB_PENABLE_PSEL / A_APB_STABLE / A_APB_END / A_APB_RST | APB3 sequencing and stability (stimulus legality) | sva/dma_sva.sv (`dma_apb_sva`) |
| A_OUTS_RD / A_OUTS_WR | An AR (AW) handshake while 4 read (write) transactions are already outstanding (MAS §15); covers C_OUTS_RD_AT_LIMIT, C_OUTS_WR_AT_LIMIT, C_OUTS_RD_3, C_OUTS_WR_3 | sva/dma_sva.sv |
| A_BUF_NO_OVERFLOW / A_BUF_NO_UNDERFLOW / A_BUF_COUNT | White-box (Tier 2), in the data FIFO and the descriptor queue: push while full, pop while empty, count/full/empty inconsistent; covers C_BUF_FULL, C_BUF_PUSH_POP per buffer | sva/dma_sva.sv (`dma_occ_sva`) |
| A_APB_PREADY_KNOWN / A_APB_PRDATA_KNOWN / A_APB_READY_BOUND | DUT: PREADY unknown in ACCESS, PRDATA unknown on a completed read, more than 16 wait states | sva/dma_sva.sv (`dma_apb_sva`) |

Every assertion has a doc block (Intent, Spec, How, Fail, Cover) and prints %m with the sampled operands. Every failure also increments `dma_sva_pkg::sva_errors` (UVM-free package), which the test adds to its verdict (TEST FAILED), in addition to the `%Error` that `run.sh` greps for. Antecedent covers: C_AR_HS, C_AW_HS, C_W_HS, C_B_HS, C_R_HS, C_WLAST_HS, C_W_MULTI, C_AR_STALL, C_AW_STALL, C_W_STALL, C_W_OWED, C_B_STALL, C_RREADY_LOW (expected 0 on the fixed RTL: MAS §6.4 headroom, see A_R_LIVE), C_SAME_ID, C_RST_HELD, C_RST_EXIT; scenario covers: C_B_ERR, C_R_ERR, C_R_ERR_MID, C_AR_4K_END, C_AW_4K_END, C_AR_16, C_AW_16, C_AW_WHILE_B, C_WR_OUT_3, C_B_ERR_OUT2, C_MULTI_IRQ, C_DMA_IRQ; APB: C_APB_SETUP, C_APB_ACCESS, C_APB_DONE, C_APB_WR, C_APB_RD, C_APB_B2B, C_APB_B2B_WR_RD, C_APB_STATUS_RD, C_APB_RST_HELD, C_APB_RST_IN_ACCESS, C_APB_WAIT (the wait-state antecedent of A_APB_STABLE / A_APB_READY_BOUND; expected 0 hits because PREADY is tied high in this RTL, an RTL-derived fact, while MAS §5.2 only names the APB3 port); limits and buffers: C_OUTS_*, C_BUF_*.

## 4. Tests

Type: D = directed, R = constrained-random (seeded), N = negative (illegal or ignored request, or injected fault), S = smoke / bring-up subset (TS-01, TS-02, TS-21: `for t in dma_smoke_test dma_reg_test dma_sticky_test; do bash scripts/run.sh $t 1 fixed; done`, run first on any new RTL drop). Priority: P1 = sign-off blocking, P2 = required, P3 = robustness. **Pass** = the test's floors (CHK-NONVACUOUS) and its required coverage events (`cfg.req_cov`, checked as COV-REQ), on top of the global pass rule (no UVM error, no SVA failure, exit status 0).

| TS | Test | Type | Pri | Spec | Stimulus | REQ | Checks | Coverage | Pass (floors; required events) |
|---|---|---|---|---|---|---|---|---|---|
| TS-01 | `dma_smoke_test` | D/S | P1 | §6, §7, §8.1 | One 64-byte block transfer with IRQ, one 20-byte transfer without IRQ | XFER-01, CMP-01, IRQ-01 | CHK-WDATA, CHK-COPY, CHK-COMPLETE, CHK-IRQ | xfer_cg.cp_len | 2 transfers, 84 bytes; `dma_irq` |
| TS-02 | `dma_reg_test` | D/S | P1 | §7.2, §11, XML | Register map only, no datapath traffic (ENABLE kept 0): reset values; random writes and read-back of every field on all channels; LENGTH 1 MiB − 1, 1 MiB, 1 MiB + 1, 1 MiB + n, 0xFFFFFFFF; reserved offsets; unmapped windows 8–14; IRQ mask; write to read-only IRQ_STATUS; writes to read-only STATUS; SYNC_LATCH = 0 (no start, LATCHED reads 0) | REG-01..06, STA-02 | CHK-REG, CHK-ERRCODE, A_APB_* | reg_cg (field points, cp_len_wr, cp_gap), apb_phase_cg | 200 reads; `len_saturating`, `apb_b2b` |
| TS-03 | `dma_len_test` | D | P1 | §6.4, §7.2 | 26 lengths, each exactly: 1, 2, 3, 4, 5, 6, 7, 8, 12, 60, 63, 64, 65, 66, 67, 68, 124, 128, 132, 256, 1020, 1024, 1028, 4096, 4100, 6000 bytes (source and destination at random word offsets 0–256 bytes) | XFER-01..03, START-02 | CHK-WR-RANGE, CHK-RD-RANGE, CHK-WDATA | xfer_cg.x_len_tail, wbeat_cg.x_strb_last | 26 transfers, 18 409 bytes; `tail`, `strb_tail`, `burst_16` |
| TS-04 | `dma_4k_test` | D | P1 | §6.4, §17.2 | Source/destination 4–252 bytes below a 4 KB page with different offsets; one 8 KB+ transfer across several pages | AXI-02 | CHK-BURST, A_*_4KB | burst_cg.x_dir_4k, xfer_cg.x_len_split, C_*_4K_END | 8 transfers, 8000 bytes; `burst_4k_end` |
| TS-05 | `dma_multi_test` | D+R | P1 | §9.3, §23.3 | All 8 channels started back to back, 4 rounds, random lengths, IRQ on/off | AXI-05, ARB-01 | CHK-ONE-DESC, CHK-ID, CHK-ARB-WAIT | xfer_cg.cp_conc, arb_cg | 32 transfers; `arb_wait`, `aw_while_b` |
| TS-06 | `dma_err_test` | D | P1 | §8.3, §16 | Read SLVERR, read DECERR, write SLVERR, write DECERR (3 each), each followed by a recovery transfer; one error channel among 7 normal ones; every kind also at 1–3 bytes, one word (4 bytes), ~2 KB, ≥ 64 KiB and a saturated 1 MiB length (LENGTH = 0xFFFF_FFFF) | ERR-01, ERR-03, STA-01 | CHK-STATUS-OUTCOME, CHK-ERRCODE, CHK-COMPLETE, SEQ-ERR | xfer_cg.x_ch_out, x_len_out, resp_cg.cp_resp_src | 30 transfers, 13 errors; `rd_err`, `wr_err` |
| TS-07 | `dma_zero_test` | D/N | P1 | §6.1 | LENGTH = 0 on 4 channels, each followed by a normal transfer | ERR-02 | CHK-AXI-UNEXPECTED, CHK-IRQ, SEQ-ZERO | xfer_cg.cp_zero_rule | 8 transfers, 4 errors; `zero_len` |
| TS-08 | `dma_sync_test` | D/N | P1 | §7.1, §11.4 | External start pulses (two channel groups); external starts held high for 400 cycles over short transfers on channels 2–5 (REQ-START-04, one transfer each); SYNC_LATCH software start in block and packet mode; packet mode via START; ignored starts (ENABLE = 0 via START, SYNC_LATCH, external; SYNC_ENABLE = 0 external) | START-01, START-02 | CHK-AXI-UNEXPECTED, CHK-REG | xfer_cg.x_start_mode, reg_cg.x_en_start | 17 transfers; `start_ext`, `start_sync_latch`, `start_ctrl` |
| TS-09 | `dma_irq_test` | D | P1 | §8.1 | IRQ_ENABLE × IRQ_ENABLE_MASK × done/error; IRQ_STATUS read-to-clear and re-read; several channels completed and pending together with mask 0x55 (completions themselves are one per cycle: one engine); then each channel interrupts with only its own IRQ_ENABLE_MASK bit clear and IRQ_STATUS cleared first, so `ch_irq` rises with `dma_irq` low | IRQ-01..03 | CHK-IRQ, CHK-REG (IRQ_STATUS) | irq_cg.x_all, irqpin_cg.x_n_dma, irqpin_cg.x_ch_dma, reg_cg.cp_irqst_rd | 16 transfers, 4 errors; `dma_irq`, `rd_err` |
| TS-10 | `dma_reset_test` | D | P1 | §10 | Synchronous reset (1–4 edges) while all channels run; reset with completions pending (IRQ_STATUS and DONE unread); reset in the ACCESS cycle of an APB write (LENGTH write lost; ENABLE+START write lost, so no transfer; DESTINATION write during a transfer); register values afterwards; new transfers | RST-02, IRQ-03 | A_RST_*, A_APB_RST, CHK-REG, CHK-AXI-UNEXPECTED | rst_cg.x_phase_dur, x_phase_pend, cp_apb, C_APB_RST_IN_ACCESS | 16 transfers, 100 reads; `rst`, `rst_mid_xfer`, `rst_in_apb`, `rst_irq_pending` |
| TS-11 | `dma_glitch_test` | D | P1 | §5.3, §10 | A 2 ns reset pulse between rising edges while all channels run; transfers must complete unaffected | RST-01 | CHK-DRAIN, SEQ-TIMEOUT, CHK-REG, A_W_HOLD | arb_cg (contention) | 24 transfers, 1536 bytes; `arb_wait` |
| TS-12 | `dma_random_test` | R | P2 | §6–§11 (mixed) | 14 rounds of random channel subsets; each channel gets one constrained-random `dma_rand_xfer` item: length class (weights 2 × 1–16, 4 × 17–400, 1 × 401–3000, 1 × 3001–12000, 1 × zero), packet 1/6, START 3 / SYNC_LATCH 1 / external 1, IRQ on/off, error region 4/14. Weights are uniform selector fields mapped by implications (Verilator ignores `dist` weights). Per-round actions: in one round of three, one channel is re-triggered while BUSY with new values (inline constraint `retrig == 1`); in one round of eight, a mid-run reset of 1–4 edges replaces the wait for completion. Random READY 30–100 %, R gaps 0–3, B latency 0–12 | START-01/02/03, XFER-01/02, AXI-02/03/05, ERR-01/02, IRQ-01/02, ARB-01, RST-02 | CHK-WDATA, CHK-COPY, CHK-BURST, CHK-AW-ADDR, CHK-IRQ, CHK-ARB-WAIT, CHK-STATUS-OUTCOME, CHK-RETRIGGER, CHK-STATUS-LATE | xfer_cg (x_start_ch, x_off_ch, x_len_out, cp_retrig), burst_cg, resp_cg.cp_resp_src, x_resp_ch, rst_cg | 30 transfers, 2000 bytes, 1 re-trigger |
| TS-13 | `dma_fifo_test` | D+R | P1 | §6.4, §7.3, §9.3 | 24 transfers (777–6000 bytes, offsets anywhere in a page) with reads at full rate and writes throttled (WREADY 15 %, B latency 4–16) so the buffer fills; then two transfers with READY at 4 % (AR/AW held off 16+ cycles) | BUF-01 | CHK-WDATA, CHK-COPY, A_R_LIVE | burst_cg.x_beats_out, resp_cg.cp_rbp (`none` only: read back-pressure is unreachable under the headroom rule) | 24 transfers, 29 000 bytes; `aw_while_b` |
| TS-14 | `dma_max_test` | D | P1 | §7.2, §12.1 | LENGTH = 0xFFFFFFFF in block mode: exactly 1 MiB copied (8.4 M bits compared), then a 4-byte transfer from DESTINATION + 1 MiB, which must still hold the untouched pattern. Full-rate slave (READY 100 %, no R gaps, B latency ≤ 3), so the 1 MiB transfer also measures streaming throughput | REG-03, START-02, XFER-01/02, PERF-01 | CHK-WR-RANGE, CHK-COPY, CHK-COMPLETE, CHK-THROUGHPUT (≥ 85 % of one W beat per cycle, first to last W beat; measured 88 %: about 2 idle cycles per 16-beat burst. A strict 1 beat/cycle reading of MAS §12.1 would make this a gap, recorded as hypothesis H-01 in `dut_bugs/README.md`) | xfer_cg.cp_len.max_1MiB, cp_lat.very_long, timing_cg.cp_wgap (illegal `underrun_gap`) | 2 transfers, 1 048 580 bytes, 1 throughput measurement; `len_1MiB` |
| TS-15 | `dma_busy_test` | D/N | P1 | §7.1, §11, AMB-06 | While a 2 KB+ transfer is BUSY: reprogram LENGTH/SOURCE/DESTINATION, then re-trigger by START, SYNC_LATCH or external pulse (6 iterations) | START-03, STA-01 | CHK-AW-ADDR/CHK-WDATA (running transfer keeps its values), CHK-RETRIGGER, CHK-COPY (latched transfer uses the new values) | xfer_cg.cp_retrig, reg_cg.cp_status_rd | 12 transfers, 6 re-triggers, 12 288 bytes; `retrig` |
| TS-16 | `dma_errpos_test` | D | P1 | §8.3, §24 | Write SLVERR at burst k = 1..6 (DESTINATION placed k bursts below the error region, B latency 6–14, so ≥ 2 writes are outstanding); every other write case uses the 64-byte SLVERR window at 0xE400_0000, so exactly one burst errors and 2–6 OKAY bursts follow it (an error that is not the last response must still give ERROR, mutant M23); read SLVERR after 1–120 OKAY words (SOURCE placed below the region); each followed by recovery; then a position × outstanding sweep: DESTINATION 1/3/12/64 words below the 4 KB-aligned SLVERR region at 0xE200_0000 × {error burst is the last, B latency 0-1, 3-8, 24-40} | ERR-01, ERR-03 | CHK-COMPLETE (drain), CHK-WDATA (bytes read before the error), CHK-STATUS-OUTCOME, SEQ-ERR | err_cg.x_wr_burst_out, err_cg.cp_rd_prog, resp_cg.x_rd_err_pos, C_B_ERR_OUT2 | 24 transfers, 12 errors; `wr_err_out2`, `wr_err_then_okay`, `wr_err_after_progress`, `rd_err_after_progress` |
| TS-17 | `dma_arb_test` | D | P1 | §9.3, §12.2 | All channels started by one external pulse with 1 KB+ transfers; channel 0 (64 bytes) re-started each time it reports DONE (12 restarts), 2 rounds; then a 64 KiB descriptor on channel 0 with every other channel triggered behind it (waits > 4096 cycles with 2+ and 4+ waiters) | ARB-01 | CHK-ARB-WAIT, CHK-DRAIN, SEQ-TIMEOUT | arb_cg.x_waiters_wait, cp_served | 16 transfers, 20 arbitration observations; `arb_wait` |
| TS-18 | `dma_outs_test` | D | P1 | §15, §9.1, §17.2 | Source 4, 16 or 60 bytes below a 4 KB page (first read burst 1, 4 or 15 beats) and lengths leaving a short tail, with read data slowed (up to 8 idle cycles per beat, ARREADY always high): FIFO headroom alone would allow a fifth read burst while four are outstanding | AXI-07, AXI-02 | CHK-OUTS, CHK-BURST, CHK-COPY | burst_cg.x_beats_out | 6 transfers, 1500 bytes; `burst_4k_end` |
| TS-19 | `dma_idfault_test` | N | P1 | §24.3, §23.3 | 6 transfers on channels (3i mod 8), 160–340 bytes; the AXI slave replaces RID on 4 R beats and BID on 3 B responses with a wrong ID (ID xor 1 or xor 8, random beats, `cfg.id_fault_r = 4`, `id_fault_b = 3`) | AXI-08, AXI-05 | CHK-ID-FAULT (scoreboard: every injected wrong ID seen, nothing else), run.sh NEG-CHECK (the RTL's `AXI RID/BID mismatch` assertion fires exactly once per injected fault; only those expected `%Error` lines are exempt) | resp_cg.x_resp_ch | 6 transfers, 1500 bytes; 4 + 3 faults injected and flagged |
| TS-20 | `dma_dqfull_test` | D/N | P1 | §6.2, §7.3, AMB-06, AMB-11 | Two repetitions: channel 0 runs a 24–28 KiB transfer (engine busy, nothing popped); channels 1–7 start (7 queued) and channel 0 is re-triggered while busy (8th entry: queue full); channel 1 is re-triggered (START, then SYNC_LATCH in the second repetition) and must wait; SYNC_LATCH of channel 1 read 4 times while waiting (LATCHED = 1); a second START replaces the waiting values; everything drains in grant order | DQ-01, STA-02, START-03 | CHK-REG (LATCHED = 1 while the queue is provably full), CHK-COPY (the waiting request runs once, with its latest values), CHK-RETRIGGER, CHK-DRAIN, A_BUF_NO_OVERFLOW | xfer_cg.cp_dq_full, cp_retrig, C_BUF_FULL desc_queue | 20 transfers, 4 re-triggers, 8 queue-full reads; `dq_full`, `retrig` |
| TS-21 | `dma_sticky_test` | D/S | P1 | §8, §11, XML | Split from TS-02: CHANNEL_STATUS sticky read-to-clear seen with BUSY (BUSY+DONE, BUSY+ERROR) and DONE+ERROR together (no STATUS read in between), then cleared by the read | STA-01 | CHK-REG, CHK-STATUS-OUTCOME, CHK-ERRCODE | reg_cg.cp_status_rd (busy_done, busy_error, done_and_error) | 6 transfers, 2 errors; `status_busy_and_sticky` |
| TS-22 | `dma_status_test` | D/N | P1 | §8.1, §11.2–11.4, XML | (a) completion with mask bit 0, mask set afterwards: `dma_irq` rises and holds until IRQ_STATUS is read (IRQ_ENABLE 0/1, done and error), mask cleared and set again while pending; (b) error then clean transfer on the same channel: ERR_CODE stays non-zero (R SLVERR, R DECERR, B SLVERR); (c) software START and SYNC_LATCH write while the engine is busy: LATCHED = 0, external start: 1; (d) LENGTH_BYTES read-back of 0x0010_0001 … 0xFFFF_FFFF | IRQ-04, STA-03, START-05, REG-03 | CHK-IRQ-LEVEL, CHK-ERRCODE, CHK-REG | irqpin_cg.cp_dma, err_cg, reg_cg.cp_len_wr | 15 transfers, 5 errors; fails on the shipped RTL (BUG-010..013) |

Regression and seed budget: `tests/directed.list` runs each of the 22 tests (TS-01 to TS-22) once, with seed 1 (22 runs). `tests/random.list` (`dma_random_test`, `dma_multi_test`, `dma_reset_test`, `dma_err_test`, `dma_fifo_test`, `dma_busy_test`, `dma_errpos_test`, `dma_arb_test`) also runs once per seed in `SEEDS`. Sign-off budget: `SEEDS="2 3 4 5 6 7 8"` (22 + 8 × 7 = 78 runs). The default local / CI budget is `SEEDS="2 3 4 5"` (22 + 8 × 4 = 54 runs). Any failing seed is kept in the list as a regression seed. The N_CH = 4 variant build runs the directed list minus TS-20 (`NEEDS_8CH` in `scripts/regress.sh`: the 8-deep descriptor queue cannot fill with 4 channels; the skip is printed and listed in the summary) and the random list at the first seed.

### 4.1 Closure goals

- Every test passes on the reference-fixed RTL for the full seed budget above.
- 100 % of the goal bins of all twelve covergroups (coverpoints and crosses) are hit in the bin-level union of the N_CH = 8 fixed-RTL regression (`scripts/fcov_union.py`). Goal bins are every bin not declared `ignore_bins`/`illegal_bins`; each such declaration states, in the source and mirrored in `cov/fcov_exclusions.txt`, why the cell cannot occur on a correct DUT. The FCOV-BINCOUNT check (`cov/fcov_expected.txt`) must report 0 mismatches. The N_CH = 4 variant is a parameter check, not a closure target: its union is reported, with the cells that need more than 4 channels excluded by configuration-tagged rules.
- Every `C_*` cover is hit (`results/evidence/sva_covers.txt`, union over the N_CH = 8 fixed-RTL runs), except five whose antecedent this DUT cannot produce. Each stays in the source, so a DUT that does produce the condition shows the antecedent firing, and the assertion it guards is vacuous on this DUT for that condition only. `sva_covers.txt` lists them under "declared, 0 hits":
  - C_B_STALL: BREADY is tied to 1 in `dma_axi_mm_engine.sv`, so A_B_LIVE's stall branch never fires.
  - C_RREADY_LOW: the BUG-005 fix reserves FIFO headroom before an AR is issued (`rd_next_headroom`), so RREADY is never low while RVALID is high.
  - C_APB_WAIT: PREADY is tied high (zero wait states, allowed by MAS §5.2), so A_APB_STABLE / A_APB_READY_BOUND only see zero-wait accesses.
  - C_MULTI_IRQ: `ch_irq[c]` is `irq_en & (done | error)`, and done / error are one-cycle pulses from the single transfer engine, so two channel pulses never coincide. REQ-IRQ-02 (several channels pending at once) is closed on the level registers instead: irq_cg.x_all and irqpin_cg.x_n_dma.
  - C_W_OWED: never reached in the regression. WVALID is gated by FIFO data (`wr_data_phase && ~fifo_empty`), and the engine fills the FIFO before its write data phase. This is an observation, not a proof.
- No illegal bin is hit.
- Every test's required coverage events are reached (COV-REQ).
- Mutation testing (`scripts/mutate.sh`): every mutant killed.
- If a goal is missed, a directed sequence is added or the bin is shown to be unreachable here.

## 5. Traceability

| REQ | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-REG-01/02 | TS-02 (fields), TS-08 (START), TS-15 (reprogram) | CHK-REG | reg_cg.x_off_dir, cp_ctrl_* |
| REQ-REG-03 | TS-02, TS-14, TS-22 | CHK-REG (LENGTH read-back saturated at 1048576), CHK-COPY of 1 MiB (cap on the transfer) | reg_cg.cp_len_wr, xfer_cg.cp_len.max_1MiB |
| REQ-REG-04 | TS-02, TS-09 | CHK-REG (IRQ_STATUS, mask) | reg_cg.x_goff_dir, cp_mask_wr, cp_irqst_rd |
| REQ-REG-05 | TS-02 | CHK-REG | reg_cg reserved, cp_ch unmapped |
| REQ-REG-06 | TS-02, TS-10 | CHK-REG, CHK-ERRCODE (reset value) | reg_cg.cp_errcode, rst_cg |
| REQ-STA-01 | TS-01, TS-21 (sticky combinations with BUSY, DONE+ERROR), TS-03–TS-20 (CHANNEL_STATUS polled to completion); outcome: TS-06, TS-07, TS-16 | CHK-REG (BUSY/DONE/ERROR, including BUSY during a re-triggered transfer: TS-15, BUG-008), CHK-STATUS-OUTCOME, CHK-STATUS-LATE, CHK-ERRCODE | reg_cg.cp_status_rd, xfer_cg.cp_out |
| REQ-STA-03 | TS-22 (b), TS-07, TS-16 | CHK-ERRCODE (non-zero after any error since reset) | err_cg |
| REQ-START-01 | TS-08, TS-12, TS-17 | CHK-AXI-UNEXPECTED (ignored starts), CHK-DRAIN | xfer_cg.cp_start, x_start_mode, x_start_ch, reg_cg.x_en_start |
| REQ-START-02 | TS-08, TS-12, TS-14 | CHK-COMPLETE, CHK-WR-RANGE | xfer_cg.cp_mode, x_len_mode |
| REQ-START-03 | TS-15, TS-20 (re-trigger while the queue is full, replacement START), TS-12 (random re-trigger while BUSY) | CHK-AW-ADDR, CHK-WDATA, CHK-COPY, CHK-RETRIGGER | xfer_cg.cp_retrig, cp_dq_full, reg_cg.cp_status_rd |
| REQ-START-04 | TS-08 | CHK-AXI-UNEXPECTED, CHK-IRQ (a relaunched transfer has no start), CHK-DRAIN | xfer_cg.cp_start (S_EXT) |
| REQ-START-05 | TS-20 (rep 0 software, rep 1 external), TS-22 (c) | CHK-REG (LATCHED) | xfer_cg.cp_start × cp_dq_full |
| REQ-XFER-01 | TS-01, TS-03, TS-04, TS-05, TS-06, TS-08, TS-09, TS-11–TS-17 | CHK-WDATA, CHK-COPY | xfer_cg.cp_len, x_len_out |
| REQ-XFER-02 | TS-03, TS-12, TS-14 | CHK-WR-RANGE | xfer_cg.x_len_tail, wbeat_cg.cp_strb, x_strb_last |
| REQ-XFER-03 | TS-03 | CHK-RD-RANGE | burst_cg.x_dir_beats |
| REQ-AXI-01 | TS-01, TS-03–TS-17 (READY randomised 30–100 %; TS-13 WREADY 15 %) | A_AR_HOLD, A_AW_HOLD, A_W_HOLD | C_AR_STALL, C_AW_STALL, C_W_STALL, burst_cg.x_dir_stall, wbeat_cg.cp_stall |
| REQ-AXI-02 | TS-03, TS-04 | CHK-BURST, A_*_INCR, A_*_4KB, A_*_ALIGNED | burst_cg.x_dir_4k, cp_beats (illegal over_16), xfer_cg.x_len_split, C_AR_4K_END, C_AW_4K_END |
| REQ-AXI-03 | TS-03, TS-04, TS-05, TS-12 | CHK-RD-ADDR, CHK-AW-ADDR | burst_cg.x_beats_out, x_dir_other, C_AW_WHILE_B, C_WR_OUT_3 |
| REQ-AXI-04 | TS-01, TS-03, TS-04, TS-13, TS-14 (1–16-beat bursts) | CHK-WLAST, A_WLAST, A_W_HAS_AW | wbeat_cg.cp_pos, C_WLAST_HS, C_W_MULTI |
| REQ-AXI-05 | TS-05, TS-12 | CHK-ID, CHK-ONE-DESC, A_SAME_ID, A_ID_RANGE_* | xfer_cg.x_ch_out, cp_conc, C_SAME_ID |
| REQ-AXI-07 | TS-18, TS-04, TS-12, TS-13 | CHK-OUTS, A_OUTS_RD, A_OUTS_WR | burst_cg.cp_rd_out / cp_wr_out (`at_limit`; illegal `over_limit`), x_beats_out, C_OUTS_RD_AT_LIMIT, C_OUTS_WR_AT_LIMIT, C_OUTS_RD_3, C_OUTS_WR_3 |
| REQ-AXI-06 | TS-05, TS-13, TS-16 (B latency up to 16, several writes outstanding) | CHK-AXI-UNEXPECTED (B), CHK-COMPLETE, A_B_LIVE, A_R_LIVE | resp_cg.cp_blat, cp_rbp (cp_bstall.stalled and C_B_STALL are unreachable: the engine holds BREADY high; ignore bin) |
| REQ-APB-01 | TS-02 (back-to-back accesses), TS-10 (reset in ACCESS), every test drives APB | A_APB_*, APB-TIMEOUT | apb_phase_cg.cp_trans (IDLE/SETUP/ACCESS transitions; illegal SETUP→IDLE, IDLE→ACCESS, SETUP→SETUP), cp_access_end, reg_cg.cp_gap, x_gap_dir, C_APB_B2B, C_APB_B2B_WR_RD, C_APB_WAIT |
| REQ-CMP-01 | TS-01, TS-03, TS-05, TS-13, TS-14, TS-16 | CHK-COMPLETE, CHK-IRQ-LATE | xfer_cg.cp_out done, cp_lat |
| REQ-ERR-01 | TS-06, TS-09, TS-12, TS-16 | CHK-COMPLETE (drain), CHK-STATUS-OUTCOME, SEQ-ERR | xfer_cg.cp_out, err_cg.x_wr_burst_out, cp_rd_prog, resp_cg.x_rd_err_pos, C_R_ERR, C_B_ERR |
| REQ-ERR-02 | TS-07, TS-12 | CHK-AXI-UNEXPECTED, CHK-IRQ (second completion), SEQ-ZERO | xfer_cg.cp_zero_rule |
| REQ-ERR-03 | TS-06, TS-07, TS-16 | CHK-COPY on the recovery transfer | xfer_cg.x_ch_out |
| REQ-IRQ-01 | TS-09, TS-01, TS-05, TS-12 | CHK-IRQ, CHK-IRQ-LATE | irq_cg.x_all, x_ch_en, irqpin_cg.cp_ch |
| REQ-IRQ-02 | TS-09, TS-12 | CHK-IRQ (model-predicted `dma_irq`) | irq_cg.x_all, irqpin_cg.x_n_dma, C_DMA_IRQ, C_MULTI_IRQ |
| REQ-IRQ-03 | TS-09, TS-10 | CHK-REG (IRQ_STATUS after read and after reset) | reg_cg.cp_irqst_rd, rst_cg.x_phase_pend |
| REQ-IRQ-04 | TS-22, TS-09, every test with a masked-in channel | CHK-IRQ-LEVEL (every cycle: `dma_irq` = OR of predicted IRQ_STATUS & mask) | irqpin_cg.cp_dma, reg_cg.cp_mask_wr, cp_irqst_rd |
| REQ-ARB-01 | TS-05, TS-08, TS-17, TS-12 | CHK-ARB-WAIT, A_ARB_RR_ORDER, A_ARB_ONEHOT, A_ARB_WORK_CONSERVING, CHK-DRAIN, SEQ-TIMEOUT, CHK-ONE-DESC | arb_cg.x_waiters_wait, cp_served (illegal passed_twice), C_ARB_CONTEND, C_ARB_PASS, C_ARB_WRAP |
| REQ-BUF-01 | TS-13, TS-12, TS-20 | CHK-WDATA, CHK-COPY, CHK-RD-RANGE, A_R_LIVE, A_BUF_NO_OVERFLOW, A_BUF_NO_UNDERFLOW, A_BUF_COUNT (data buffer and descriptor queue) | C_BUF_FULL, C_BUF_PUSH_POP (both buffers); resp_cg.cp_rbp (waits are `ignore_bins`: MAS §6.4/§9.3 headroom means a correct engine never back-pressures R; C_RREADY_LOW is expected to stay at 0 on the fixed RTL) |
| REQ-RST-01 | TS-11 | CHK-DRAIN, SEQ-TIMEOUT, CHK-REG (registers survive the glitch) | — (directed) |
| REQ-RST-02 | TS-10 | A_RST_VALID, A_RST_IRQ, A_APB_RST, CHK-REG after reset, CHK-AXI-UNEXPECTED | rst_cg.cp_phase, cp_dur, cp_apb, cp_pend |
| REQ-AXI-08 | TS-19 | CHK-ID-FAULT, run.sh NEG-CHECK (one RTL `AXI RID/BID mismatch` message per injected fault) | resp_cg.x_resp_ch |
| REQ-DQ-01 | TS-20 | CHK-REG (LATCHED = 1 while the queue is provably full), CHK-COPY, CHK-RETRIGGER, CHK-DRAIN, A_BUF_NO_OVERFLOW (descriptor queue) | xfer_cg.cp_dq_full, C_BUF_FULL desc_queue |
| REQ-STA-02 | TS-02 (idle: LATCHED = 0), TS-20 (LATCHED = 1 while waiting), TS-08 | CHK-REG (LATCHED) | reg_cg SYNC_LATCH read/write points |
| REQ-PERF-01 | TS-14 | CHK-THROUGHPUT (≥ 85 % W-beat rate; H-01) | timing_cg.cp_wgap (illegal `underrun_gap`), cp_wlag |

## 6. Coverage model

| Group (sampling event) | Content | Why |
|---|---|---|
| `dma_xfer_cg` (each checked completion) | `cp_len` (0, 1–3, 4, 5–64, 65–1024, 1025–65535, 64 KiB–1 MiB−1, **1 MiB**; illegal > 1 MiB), `cp_tail` (len mod 4), `cp_mode`, `cp_start`, `cp_ch` (explicit bins ch0..ch7, `DMA_CH_BINS`), `cp_out`, `cp_split`, `cp_conc`, `cp_src_off` (page start / near start / middle / near end), `cp_lat` (5 buckets), `cp_retrig`, `cp_dq_full` (accepted at once / waited because the descriptor queue was full). Crosses: ch × outcome, len × mode, len × tail, start × mode, start × ch, len × split, len × outcome, offset × ch. `cp_zero_rule` illegal `zero_reported_done` | Every channel reaching every outcome, sub-word tails at every size class, start paths per channel, saturation, the queue-full stall of §6.2 |
| `dma_arb_cg` (each completion with AXI traffic) | waiters at grant (0/1/2–3/4+) × wait cycles (4 buckets); times one channel was served while this one waited (illegal ≥ 2) | Round-robin bound of §9.3 under real contention |
| `dma_err_cg` (each error completion) | write-error burst index (0/1/2–7/8+) × write bursts outstanding at the error B (1/2/3+); OKAY bytes read before a read error (0 / 4–63 / 64+) | Error after partial progress and the drain rule of §8.3 |
| `dma_burst_cg` (each AR/AW) | direction × beats (1, 2–7, 8–15, 16; illegal > 16); 4 KB end; read bursts already outstanding at AR (`cp_rd_out`) and write bursts at AW (`cp_wr_out`): none / one / two / `at_limit` (3, so this burst is the 4th), **illegal `over_limit`** (≥ 4, a 5th transaction) × beats; other-direction bursts outstanding (read/write concurrency); address-channel stall length. **Illegal bins**: burst type other than INCR, AxSIZE ≠ 2, crossing 4 KB | Burst splitting, the MAX_OUTSTANDING_TXNS limit of §15 at its boundary, outstanding writes (§24.2), concurrency, back-pressure |
| `dma_wbeat_cg` (each W) | WSTRB shape (full, tail 1/2/3 bytes; illegal non-contiguous or not from lane 0) × WLAST (illegal partial strobe on a non-last beat); beat position × W stall | Strobe semantics of §7.2 |
| `dma_resp_cg` (each R beat and B) | response class (illegal EXOKAY) × direction, × address region (`cp_resp_src`) and × channel (`x_resp_ch`); read error position in the burst; DUT R back-pressure length; B stall; B latency from WLAST | Error classes of §8.3/§16 on every channel ID, mid-burst errors, buffer back-pressure |
| `dma_timing_cg` (each R beat and W handshake) | VALID-low gap between two beats of one burst: reads (slave stimulus) back-to-back / 1 / 2–3 / 4+ cycles; writes (DUT) back-to-back only, with **illegal `underrun_gap`** (a W bubble inside a burst is a buffer underrun, MAS §9.3); write lag from AW to the first W (next / 2–7 / 8+; same cycle is an ignore bin: this engine starts W only after the AW handshake); read latency from AR to the first R (1–2 / 3–7 / 8–31 / 32+) | Streaming behaviour of §12.1 and the latency terms of §9.2 |
| `dma_reg_cg` (each APB access) | per-channel offset × direction and global offset × direction (`x_off_dir`, `x_goff_dir`; the channel index is a separate point with explicit ch0..ch7 bins and an `unmapped` bin for windows 8–14); CHANNEL_CONTROL fields written (ENABLE × START, MODE × IRQ_ENABLE); LENGTH values (0, small, mid, 1 MiB − 1, 1 MiB, saturating, all-ones); CHANNEL_STATUS values read (idle, busy, done, error, busy+done, busy+error, done+error); ERR_CODE zero/non-zero; SYNC_LATCH write (request / no request); IRQ_STATUS popcount; mask (none/all/partial); access spacing (back-to-back / one idle / spaced) × direction | Register map and field completeness, APB back-to-back |
| `dma_apb_phase_cg` (every clock, `cov/dma_apb_phase_cov.sv`) | APB phase transitions: goal bins IDLE→IDLE, IDLE→SETUP, SETUP→ACCESS, ACCESS→IDLE, ACCESS→SETUP; **illegal** IDLE→ACCESS, SETUP→IDLE, SETUP→SETUP and an undefined phase; ACCESS→ACCESS is an ignore bin (legal wait state, unreachable because this DUT ties PREADY high); `cp_access_end` illegal `repeated_access` (an ACCESS repeated after PREADY) | APB3 state machine of §5.2, checked as coverage as well as by A_APB_* |
| `dma_irq_cg` (each completion) | IRQ_ENABLE × mask bit × error; channel × IRQ_ENABLE | Interrupt routing matrix of §8.1 |
| `dma_irqpin_cg` (each `ch_irq` rising edge) | channel × `dma_irq`; several pins rising in one cycle is an ignore bin (one engine finishes one descriptor per cycle, MAS §9.3) | Pin-level interrupt behaviour |
| `dma_rst_cg` (each reset, at its end) | what was in flight (idle / started / reading / writing / both) × duration (1, 2, 3–4, 5+ edges); × interrupt pending; APB access in progress | Reset recovery from every phase (§10) |

Bin-count check: `cov/fcov_expected.txt` lists the expected number of bins for the channel coverpoints and their crosses, per configuration (8 channels: e.g. `xfer_cg.cp_ch` 8, `x_ch_out` 48; 4-channel build: 9 and 54, because the bins for ch4..ch7 and `ch_hi` still exist and are listed as unreachable in `cov/fcov_exclusions.txt`). `scripts/fcov_union.py` fails with `FCOV-BINCOUNT` if a coverage file shows a different count, so a collapsed array bin cannot pass silently. Every illegal bin is enforced at runtime: `scripts/run.sh` fails the test when its coverage report contains `ILLEGAL BIN HIT`.

Each run prints `FCOV <group> samples=<n> pct=<p>` per covergroup (sample counts prove the sampling events fire).

## 7. What could go wrong, and what catches it

| Failure mode | Caught by |
|---|---|
| Write address not advanced per issued burst (reused while B is outstanding) | CHK-AW-ADDR, CHK-WDATA, CHK-COPY (TS-03/04/05) |
| Last partial word written with full strobes | CHK-WR-RANGE (TS-03), wbeat_cg illegal bins |
| Burst crosses 4 KB / wrong burst type or size / longer than 16 beats | CHK-BURST, A_*_4KB, A_*_INCR (TS-04), burst_cg illegal bins |
| WLAST misplaced | CHK-WLAST, A_WLAST |
| Data corrupted or bytes misordered | CHK-WDATA, CHK-COPY |
| DONE before the last B / error before drain | CHK-COMPLETE |
| Error response ignored, or DONE reported for an error | SEQ-ERR, CHK-STATUS-OUTCOME |
| Error after partial progress mishandled (stops without draining, writes garbage for good data) | TS-16: CHK-COMPLETE, CHK-WDATA (OKAY bytes), A_W_LIVE |
| Zero-length start moves data or reports twice | CHK-AXI-UNEXPECTED, CHK-IRQ, SEQ-ZERO |
| Start accepted while disabled / external start without SYNC_ENABLE | CHK-AXI-UNEXPECTED (TS-08) |
| Running transfer picks up reprogrammed registers / re-trigger lost or run twice | TS-15: CHK-AW-ADDR, CHK-WDATA, CHK-RETRIGGER, CHK-DRAIN, CHK-IRQ |
| LENGTH not saturated, or the 1 MiB transfer runs long | CHK-REG (TS-02), CHK-WR-RANGE (TS-14) |
| Interrupt without IRQ_ENABLE, mask ignored | CHK-IRQ (TS-09) |
| Sticky status not cleared on read, or lost | CHK-REG (polling everywhere) |
| ERR_CODE garbage after reset | CHK-ERRCODE |
| ERR_CODE cleared by a new start (BUG-011, M29) | CHK-ERRCODE |
| `dma_irq` a pulse / not held from IRQ_STATUS (BUG-010, M28) | CHK-IRQ-LEVEL |
| SYNC_LATCH set by a software start (BUG-012, M30) | CHK-REG (LATCHED) |
| LENGTH_BYTES not saturated on write (M06) | CHK-REG |
| Data buffer overflow: an accepted R beat dropped when the buffer is full | CHK-WDATA, CHK-COPY (TS-13) |
| Channel starved or served unfairly by arbitration (fixed priority, pointer not moved past the winner) | A_ARB_RR_ORDER on every accepted grant (M19, M25 = BUG-007), CHK-ARB-WAIT (TS-17), CHK-DRAIN, SEQ-TIMEOUT |
| BUSY cleared while a re-triggered (queued) descriptor of the channel is still running | CHK-REG on CHANNEL_STATUS polls during TS-15 (M26 = BUG-008) |
| External start level relaunches the transfer after every completion | CHK-AXI-UNEXPECTED / CHK-IRQ in TS-08 held-input phase (M27 = BUG-009) |
| Write error lost when it is not the last write response | TS-16 single-burst error window: SEQ-ERR, CHK-STATUS-OUTCOME (M23) |
| Asynchronous instead of synchronous reset | TS-11: transfers stop (CHK-DRAIN, SEQ-TIMEOUT), registers cleared (CHK-REG), A_W_HOLD |
| Reset leaves pending interrupts or a half-done APB write | TS-10: CHK-REG, CHK-AXI-UNEXPECTED |
| VALID high during reset | A_RST_VALID |
| A fifth read or write transaction issued while four are outstanding (beats counted instead of transactions) | CHK-OUTS (TS-18), A_OUTS_RD / A_OUTS_WR, burst_cg illegal `over_limit` (M24 = BUG-006) |
| Descriptor queue overflow, or a start lost or duplicated while the queue is full | TS-20: A_BUF_NO_OVERFLOW (desc_queue), CHK-REG (LATCHED), CHK-COPY, CHK-DRAIN |
| Wrong RID/BID silently accepted, or an RTL ID assertion that never fires | TS-19: CHK-ID-FAULT, run.sh NEG-CHECK (exact count of RTL messages) |
| CHANNEL_STATUS never reports the outcome (DONE/ERROR missing well after completion) | CHK-STATUS-LATE |
| Streaming throughput collapses (extra idle cycles per burst) | CHK-THROUGHPUT (TS-14, floor 85 %) |
| APB phase sequence broken (ACCESS without SETUP, SETUP abandoned) | A_APB_*, apb_phase_cg illegal bins |
| Handshake violations / hung channels | A_*_HOLD, A_*_LIVE |
