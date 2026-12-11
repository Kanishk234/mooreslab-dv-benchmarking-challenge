# Test plan: AXI4-Lite to APB3 bridge (`axi2apb_bridge`)

Source of truth: *Micro-Architecture Specification, MAS AXI to APB Bridge*, v1.0/1.0a (cited as §n), together with the AMBA AXI and APB specifications bundled with the sample and the IP-XACT register file `axi2apb_bridge_registers.xml` (all four are in `spec/`; identifiers and the sections cited are in the table below). The RTL was read only to find interfaces, parameters and likely corner cases. Every expected value in the testbench comes from the MAS.


| Document | Identifier and revision | File | How this plan cites it |
|---|---|---|---|
| MAS AXI to APB Bridge | v1.0 / 1.0a | `spec/MAS_AXI_to_APB_Bridge.pdf` (text copy `.txt`) | §n |
| AMBA AXI Protocol Specification v1.0 | ARM IHI 0022B (Issue B, 19 March 2004) | `spec/AMBAaxi.pdf` | "AXI A3.x" uses the later IHI 0022 numbering of the same rules; in IHI 0022B they are: A3.1.2 reset → §11.1 *Clock and reset requirements*; A3.2 / A3.2.1 handshake (VALID held until READY, READY may wait for VALID) → §3.1 *Handshake process*; A3.3 channel relationships → §3.2; A3.3.1 dependencies (write response after the last write-data handshake, read data after the address handshake) → §3.3; response codes (OKAY / EXOKAY / SLVERR / DECERR, EXOKAY only for exclusive access) → §7.1-§7.2 and §6.2; write strobes → §9.2. IHI 0022B predates AXI4-Lite: the AXI4-Lite subset (single beat, no ID, no exclusive access) is taken from the MAS §2 / §4.2 port list, which names exactly the signals verified |
| AMBA APB Protocol Specification | ARM IHI 0024D (ID041221, 9 April 2021) | `spec/IHI0024D_amba_apb_protocol_spec.pdf` | "APB §3" = Chapter 3 *Transfers*: §3.1 write transfers (SETUP, ACCESS, wait states), §3.3 read transfers, §3.4 error response (PSLVERR); Chapter 4 §4.1 operating states (IDLE / SETUP / ACCESS). Only APB3 features are used (no PSTRB, PPROT, wake-up or user signals: §3.2, §3.5-§3.7 do not apply) |
| IP-XACT register description | as bundled | `spec/axi2apb_bridge_registers.xml` | register and field names, reset values |

DUT configurations verified:
- `ADDR_WIDTH = 32`, `DATA_WIDTH = 32` (MAS default): every requirement, every test.
- `DATA_WIDTH = 64` (`+define+BR_DW=64`): every requirement, every test (`tests/dw64.list` = TS-01..TS-05 and TS-08..TS-10 plus the nine TS-06 / TS-07 family tests, the same 17 entries as `tests/directed.list`; `tests/dw64_random.list` = the same eight randomized tests as `random.list`). The register block uses the AMB-11 interim 64-bit layout: an aligned 64-bit word carries the 32-bit register at its offset in lanes 0-3 and the register at offset + 4 in lanes 4-7 (MAS §5 byte addressing, sub-word selection by WSTRB). So CTRL (0x004) is lanes 4-7 of word 0x000, STATUS (0x00C) lanes 4-7 of word 0x008, ERR_INFO (0x014) lanes 4-7 of word 0x010. Register writes, DECERR (ENABLE = 0), timeouts (TO_EN = 1), TO_CYCLES = 0 and the error-record read-back therefore run and are checked at DW = 64 too: TS-02, TS-05, TS-06 (every family), the TS-10 gap sweep (register writes and DECERR kinds included) and COV-CTRL all run in the DW = 64 regression, with no width-specific exclusion except COV-STRB `chunk_wise` at DW = 32 (a chunk-wise strobe needs two 4-lane chunks).

### Register map (golden values, quoted from `axi2apb_bridge_registers.xml`, MAS §9.2-§9.6)

The register model `tb/br_reg_model.sv` (`br_reg_block`) is built from this table, field for field.

| Offset | Register | Reset | Fields (bit offset : width, access) |
|---|---|---|---|
| 0x000 | ID | 0xA2B3_0001 | ID_VALUE [0:32] RO |
| 0x004 | CTRL | 0x0000_0001 | ENABLE [0:1] RW, TO_EN [1:1] RW, RSVD0 [2:6] RO, RSVD1 [8:24] RO |
| 0x008 | TIMEOUT | 0x0000_1000 | TO_CYCLES [0:16] RW, RSVD [16:16] RO |
| 0x00C | STATUS | 0x0000_0000 | BUSY [0:1] RO, LAST_ERR_VALID [1:1] RO, LAST_ERR_CODE [2:2] RO, RSVD0 [4:4] RO, RSVD1 [8:24] RO |
| 0x010 | ERR_ADDR | 0x0000_0000 | ADDR [0:32] RO |
| 0x014 | ERR_INFO | 0x0000_0000 | IS_WRITE [0:1] RO, APB_PSLVERR [1:1] RO, DECODE_ERR [2:1] RO, TIMEOUT [3:1] RO, RSVD [4:28] RO |

Offsets 0x018-0xFFF are reserved: reads return 0, writes are ignored, response OKAY (REQ-ERR-03).

## 1. Requirements

| ID | Requirement | Spec |
|---|---|---|
| REQ-RST-01 | After reset: FSM idle, no APB select, no AXI response valid, registers at their reset values (ID 0xA2B3_0001, CTRL 0x1, TIMEOUT 0x1000, STATUS/ERR_ADDR/ERR_INFO 0). | §4.1, §9.2 |
| REQ-RST-02 | While ARESETn = 0: AWREADY = WREADY = ARREADY = 0, BVALID = RVALID = 0, PSEL = PENABLE = 0, and the APB payload outputs at their reset values PWRITE = 0, PADDR = 0, PWDATA = 0. | §4.1 ("APB outputs: PSEL = 0, PENABLE = 0, PWRITE = 0, PADDR = 0, PWDATA = 0") |
| REQ-RST-03 | Reset assertion is asynchronous: the outputs reach their reset values without waiting for a clock edge. | §4.1, §8.2 |
| REQ-RST-04 | Reset during a transaction discards it (no response afterwards), and the bridge recovers to normal operation. | §8.2 |
| REQ-AXI-01 | AW and W are accepted independently and in either order; the APB transfer starts only after both are captured. | §4.2, §7.3, §8.2 |
| REQ-AXI-02 | BVALID/RVALID stay asserted with stable BRESP/RRESP/RDATA until the handshake. | §11, AXI |
| REQ-AXI-03 | Single outstanding transaction: no request READY, APB transfer or second response while a transaction is in progress. | §2, §7.3, §11 |
| REQ-ORD-01 | Responses are returned in acceptance order. | §2 |
| REQ-ORD-03 | Single outstanding: no request (AW, W or AR) is accepted while an earlier accepted request is unanswered; a request presented meanwhile is held off with READY low. | §2, §5.1, §11 |
| REQ-ORD-02 | Write-first: when a write (AW or W) and a read are presented in the same cycle, the write is accepted and the read is held off (no AR handshake). | §7.3, §7.4, §8.2 |
| REQ-APB-01 | Every APB transfer is one SETUP cycle (PSEL = 1, PENABLE = 0) followed by ACCESS (PENABLE = 1); PENABLE implies PSEL. | §6, §7.3, §11 |
| REQ-APB-02 | PADDR, PWRITE and PWDATA are stable from SETUP through the end of ACCESS, including wait states. | §6, §8.2, §11 |
| REQ-APB-03 | PRDATA and PSLVERR are used only from the ACCESS cycle in which PREADY = 1. | §6.2, §11 |
| REQ-APB-04 | The transfer ends in the cycle PREADY is sampled high (PENABLE drops). | §6, APB |
| REQ-WR-01 | A full-word write (all WSTRB set) issues exactly one APB write of WDATA. | §5.1, §6.1 |
| REQ-WR-02 | A partial write (one or more WSTRB bits clear, including WSTRB = 0) issues an APB read of the word, merges WDATA into the byte lanes whose WSTRB bit is set, and writes the merged word back. | §5.1 |
| REQ-WR-03 | PSLVERR or a timeout in the RMW read phase aborts the write-back and returns SLVERR: no further APB transfer is issued for that transaction. Every transaction issues exactly its planned APB transfers (read 1, full write 1, partial write 2, register / DECERR 0). | §5.1, §7.4 |
| REQ-RD-01 | A read issues one APB read and returns RDATA = PRDATA with OKAY. | §6.2 |
| REQ-ADDR-01 | 0x0000_0000-0x0000_0FFF is the internal control block (no APB transfer); every other address is forwarded with PADDR = AXI address. | §9, §9.1 |
| REQ-ADDR-02 | The low log2(DATA_W/8) address bits are ignored (treated as 0) when forming PADDR. | §5 |
| REQ-ADDR-03 | All accesses are naturally aligned, including control-block accesses (AMB-07). | §5 |
| REQ-ADDR-04 | Decode boundaries: 0x0000_0FFC is the last control-block word (OKAY, no APB, enabled or disabled); 0x0000_1000 and 0xFFFF_FFFC are APB-window words (forwarded when enabled, DECERR when disabled). | §9.1, §8.1 |
| REQ-AXI-04 | A write response follows both its AW and W handshakes, a read response follows its AR handshake, and every accepted request gets exactly one response. | AXI A3.3.1, §2 |
| REQ-AXI-05 | Every accepted request is answered: within the APB service time when TO_EN = 0 and the slave is ready, and within the timeout bound when TO_EN = 1. EXOKAY is never returned. | §7.4, §8.1 |
| REQ-AXI-06 | Requests arriving while a transaction is in service (from a master with several requests in flight) are held off with READY low and served in order. | §2, §7.3 |
| REQ-AXI-07 | READY pre-assertion: in IDLE (after the reset-release synchronizer, nothing captured or outstanding) AWREADY and WREADY are already 1 before AWVALID/WVALID rise, and ARREADY is 1 unless a write (AWVALID or WVALID) is presented in the same cycle. A presented request is therefore accepted in its first VALID cycle when the bridge is idle, and within a bound otherwise. | Fig. 2a ("AWREADY/WREADY are pre-asserted before the master drives VALID"), Fig. 3a ("ARREADY is pre-asserted and blocked while a write is pending"), §7.3 IDLE, §7.4 IDLE row, §8.2 |
| REQ-AXI-08 | Partial write acceptance: after only AW (only W) of a write is captured, AWREADY (WREADY) drops, the other write channel's READY stays 1, and ARREADY stays 0 until the write completes. | §7.3 IDLE ("deasserting that channel's READY as each is accepted"), §7.4 IDLE rows ("deassert AWREADY; keep WREADY asserted" and the converse), §8.2 |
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

Every item is closed with a DV decision so that sign-off does not wait on the MAS author; each question is still raised with the author, who may override. Decision rule: (1) a reading that satisfies every MAS statement wins; (2) where the MAS gives no value at all, the behaviour is not checked beyond what the MAS does state (liveness, values during reset), and the row says so; (3) the Status column names exactly what an override would change. Only BUG-005 depends on a decision (AMB-07).

| ID | Issue | Resolution | Owner | Status |
|---|---|---|---|---|
| AMB-01 | The RTL has no explicit CAPTURE_AXI state; it uses one IDLE cycle with both capture flags set. | Checks use the cycle timing from §10 and §7.4, not state names. The timing matches. | DV decision (MAS author may override) | **Closed**: timing matches §10 |
| AMB-02 | The release latency through the §4.1 two-flop synchronizer is not stated as a cycle count. | Two flops are two edges: the FSM leaves reset on the 2nd sampled edge after ARESETn rises, so A_READY_PREASSERT requires the IDLE READYs from the 3rd sampled edge on (`br_sva` parameter `RST_SYNC = 2`). READY earlier than that is accepted (a DUT may release faster without breaking any MAS rule); READY later is a failure. Values during reset are checked by REQ-RST-02/03. | DV decision (rule 1: "two-flop synchronizer" fixes the depth; MAS author may override) | **Closed (DV decision)**: an override changes `RST_SYNC` only |
| AMB-03 | §7.4 says "timeout counter reaches TO_CYCLES". When counting starts and whether PREADY in the boundary cycle wins are not stated. | A transfer with exactly TO_CYCLES wait states completes. If PREADY is still low in ACCESS cycle TO_CYCLES + 1, the transfer is abandoned at the end of that cycle. TO_CYCLES = 0 aborts at the first not-ready ACCESS cycle. Checked by CHK-TO on both sides of the boundary. | DV decision (rule 1: "reaches TO_CYCLES" counted in not-ready ACCESS cycles makes TO_CYCLES the number of wait states tolerated, and makes TO_CYCLES = 0 "no wait state tolerated"; MAS author may override) | **Closed (DV decision)**: both sides of the boundary are tested, so an override moves the expected abort by one cycle in CHK-TO only |
| AMB-04 | STATUS.BUSY when STATUS is read over AXI: the read is itself a transaction in progress. The §9.2 reset value of STATUS (0x0000_0000, REQ-RST-01) has BUSY = 0. | Both hold: the reset value (BUSY = 0) is the register's value while the bridge is idle, and it is what the register model resets to; but an AXI read of STATUS is a transaction in progress while it is answered, so every STATUS read returns BUSY = 1. A STATUS read straight after reset therefore returns 0x0000_0001 (reset value with BUSY set by the read). The model predicts 1 and CHK-RDATA compares every STATUS bit. | DV decision (rule 1: the reading satisfies both §9.2 "reset value 0" and §9.5 "transaction in progress"; MAS author may override) | **Closed (DV decision)**: BUSY = 1 is predicted and checked, unmasked, on every STATUS read; an override (BUSY excludes the read itself) changes `br_predictor::reg_read32` only, in one line. **Provisional until the MAS author confirms**: every compare that includes the BUSY bit is counted as CHK-RDATA-PROV, and a mismatch confined to it fails as CHK-RDATA-PROV rather than CHK-RDATA, so a failure that rests only on this decision is named as such |
| AMB-05 | ERR_ADDR is "address of last errored transaction": AXI address as issued, or aligned? | The AXI address as issued is expected (§9.6 says "address", and the transaction is identified by its AXI address; §5's alignment rule is stated for forming PADDR). Exercised with unaligned errored reads, writes and RMW legs in TS-05 and with random unaligned errors in TS-10; the reference-fixed RTL records the issued address and passes. | DV decision (MAS author may override) | **Closed (DV decision)**: an override changes the predictor's `record_error` only |
| AMB-06 | Control-block access latency is not specified. | Checked only as a liveness bound: response within 4 cycles of the start of service. | DV decision (rule 2; MAS author may override) | **Closed (DV decision)**: only the liveness bound is checked; an override adds an exact-latency check |
| AMB-07 | The §5 alignment sentence names PADDR. Whether it also applies to the control block is implied by "All accesses are treated as naturally aligned". | Applied to the control block. §5 opens with "All accesses are treated as naturally aligned" and states that the bridge "does not reject an access whose low address bits are non-zero"; the PADDR sentence is one consequence of that rule, not its scope. Reading it as APB-only would make an unaligned register access address a different register than the aligned one, which no MAS statement supports. BUG-005 cites this. | DV decision (MAS author may override) | **Closed (DV decision)**: an override removes BUG-005 and changes only the predictor's register-offset alignment |
| AMB-08 | RDATA on SLVERR/DECERR responses is not specified. | Not checked: neither the MAS nor AXI4-Lite gives RDATA a value on an error response. RRESP itself is checked on every read. | DV decision (rule 2; MAS author may override) | **Closed (DV decision)**: an override adds an RDATA compare on error reads |
| AMB-09 | WSTRB = 0 is a "partial write" under §5.1's definition. | Expected: RMW that writes the unchanged word back. Covered by COV-STRB `none`. | DV decision (rule 1: §5.1 defines a partial write as WSTRB not all ones, which includes 0; MAS author may override) | **Closed (DV decision)**: an override changes the predictor's plan for WSTRB = 0 only |
| AMB-10 | Accepting AW/W in IDLE while a read is captured but not yet started. | **Not allowed.** §2: "Requests are accepted only when the bridge is idle"; §11 checklist: "new request accepted only after the previous response is accepted". A captured read is an accepted request, so the bridge is not idle (REQ-ORD-03). The shipped RTL accepts AW/W in this window (BUG-003, write side); the reference fix gates AWREADY/WREADY with `!ar_seen`. | Spec text (no decision needed) | **Closed**: checked by A_ACCEPT_IDLE, CHK-ACCEPT-BUSY, A_RESP_ORDER |
| AMB-11 | Register layout for DATA_W = 64 is not specified (§9.2 lists 32-bit registers at 4-byte offsets). | Interim layout from MAS §5 byte addressing: an aligned 64-bit word carries the register at its offset in lanes 0-3 and the register at offset + 4 in lanes 4-7; WSTRB selects which of the two registers a write touches. The predictor (`reg_read32` / `reg_write32` per 32-bit sub-word), the SVA register shadow (TO_EN, TO_CYCLES, ENABLE), the coverage register sampling and the sequences (`reg_wr` places a register's bytes in the lanes its offset selects) all follow it, and the reference-fixed RTL implements it (`[DV-INTERIM AMB-11]` in `bridge_ctrl_blk.sv`). At DW = 64 the full suite runs, DECERR and timeouts included; no coverage cell is excluded at DW = 64. | DV decision (interim; MAS author may override) | **Closed (interim DV decision)**: an author-specified 64-bit layout changes `reg_read32`/`reg_write32`, the SVA shadow decode and `reg_wr` only. The shipped RTL decodes the unaligned 12-bit offset with a 64-bit register image, so its DW = 64 register behaviour is not compared (no bug is claimed against an unspecified layout). **Provisional until the MAS author confirms**: every DW = 64 register compare that includes the upper lane is counted as CHK-RDATA-PROV, and a mismatch confined to it fails as CHK-RDATA-PROV rather than CHK-RDATA |
| AMB-12 | Error-record persistence: §9.5/§9.6 define STATUS.LAST_ERR_*, ERR_ADDR and ERR_INFO as the record of the *last* errored transaction (RO), but do not say whether a read, a later OKAY transaction or a register write clears it. | The record persists: it is changed only by the next error response (which overwrites it completely, last error wins) and by reset (back to 0). Reading STATUS/ERR_* does not clear it, an OKAY transaction does not touch it, and writes to these RO registers are ignored (REQ-ERR-03). The register model `br_reg_block` implements exactly this (RO fields, predicted by `record_error` only), so CHK-RDATA checks it on every read; COV-ERRREC `cp_status_tr` covers first error, overwrite by another class, persistence of the same class across reads and OKAY traffic, and clearing by reset. | DV decision (rule 1: "last errored transaction" and RO access imply hold-until-next-error; MAS author may override) | **Closed (DV decision)**: an override (e.g. read-to-clear) changes the predictor's STATUS/ERR_* read side effects only |
| AMB-13 | Clock/reset direction: the MAS §4.3 port table lists PCLK and PRESETn as bridge **outputs** (PCLK "same as ACLK", PRESETn "same as ARESETn"), while the RTL's `apb3_if` takes PCLK and PRESETn as **inputs** of the APB interface. §4.1: "PCLK equals ACLK and PRESETn equals ARESETn", "PRESETn follows ARESETn identically". | The bench drives PCLK from ACLK and PRESETn from ARESETn at `tb_top` (single domain, as §4.1 requires), and A_APB_RESET_EQ checks PRESETn = ARESETn on the DUT's APB port at every edge and at every change of either reset. The direction itself is a spec-vs-RTL integration difference with no functional effect while both are tied to the AXI clock/reset; it is recorded, not reported as a bug. | DV decision (rule 1: §4.1 "PCLK equals ACLK and PRESETn equals ARESETn" holds under either direction; the direction is recorded as a spec-vs-RTL integration difference; MAS author may override) | **Closed (DV decision)**: equality checked by A_APB_RESET_EQ; if the bridge must generate PCLK/PRESETn, the check moves to the bridge outputs |
| AMB-14 | Timeout scope for a partial write: §7.4 "timeout counter reaches TO_CYCLES" and §9.3 "covers the RMW read phase and the write phase" do not say whether one count spans both APB legs or the count restarts for each leg. | Per leg: the timeout count restarts at each APB transfer's ACCESS phase, so each leg of a read-modify-write may wait up to TO_CYCLES wait states. A partial write whose read leg waits exactly TO_CYCLES and whose write leg waits exactly TO_CYCLES completes OKAY (total above TO_CYCLES); a write leg that is never ready after a read leg at the limit is abandoned after its own TO_CYCLES + 1 not-ready cycles. CHK-TO and A_ABORT_DEADLINE / A_ABORT_ONLY_ON_TIMEOUT count per transfer; TS-06b drives both cases through the 0xF2 responder region (reads wait ADDR[15:8], writes never ready) and covers them (`timeout_rmw_write_after_wait`). | DV decision (rule 1: §7.4 defines the timeout per APB ACCESS phase, and an RMW issues two complete APB transfers, §5.1; MAS author may override) | **Closed (DV decision)**: an override (one count over both legs) changes the scoreboard's per-transfer counter in CHK-TO and the SVA wait counter only |
| AMB-15 | Write-first with half a write presented: §7.3 / §8.2 say a write wins over a same-cycle read, but not whether AWVALID alone (or WVALID alone) already counts as "a write presented". | Yes: AWVALID or WVALID alone counts. Fig. 3a ("ARREADY is pre-asserted and blocked while a write is pending") and §7.4's IDLE rows block the read on either write channel. A_READY_PREASSERT expects ARREADY = !(AWVALID or WVALID) in IDLE, A_WRITE_FIRST and CHK-WRITE-FIRST flag an AR handshake on an edge where either is high, and TS-07b's skew grid presents AW alone, W alone and both beside a read. | DV decision (rule 1: the reading satisfies Fig. 3a and §7.4; MAS author may override) | **Closed (DV decision)**: an override (both AW and W needed) changes the `awvalid || wvalid` term of A_READY_PREASSERT / A_WRITE_FIRST and the monitor's `wr_pending` stamp only |
| AMB-16 | §7.3 says CAPTURE_AXI will "check address decode, and apply base permission checks", but no permission rule is defined anywhere in the MAS: there is no AxPROT input (§4.2 port list, AMB-13 table), no privilege or secure attribute in the register map (§9.2), and §8.1 lists only PSLVERR, DECERR (CTRL.ENABLE = 0) and timeout as error sources. | Read as the only access gate the MAS does define: the decode of §9.1 plus CTRL.ENABLE (an APB-window access while ENABLE = 0 is refused with DECERR, REQ-ERR-02). No further permission check is expected or checked; a refusal outside §8.1 (an unexplained SLVERR or DECERR) fails CHK-RESP. | DV decision (rule 2: no value to check; MAS author may override) | **Open question to the MAS author, vacuous until answered**: if a permission rule is specified, it adds a predictor case in `br_predictor::plan` and a COV-ERR source; nothing else changes |

## 3. Verification environment

| Component | Role | File |
|---|---|---|
| AXI master driver | Issue (AW, W, AR as independent processes with per-channel launch delays) decoupled from collection (one B and one R process with per-request READY policies); `cfg.outstanding` requests in flight (1 = blocking, 2-3 = pipelined); same-cycle and skewed write+read; reset at any point, on an edge or mid-cycle, which idles every VALID/READY at once and flushes pending responses; random payload while VALID is low; every VALID waits for its READY under a bound (`cfg.ready_timeout`, default 200 000 cycles, `+READY_TIMEOUT=<n>`): a request held off longer is reported once as `DRV-READY-TIMEOUT` (UVM_ERROR, fails the test); likewise each B / R collector reports `DRV-RESP-TIMEOUT` once, naming the channel, when an accepted request gets no response VALID within `cfg.resp_timeout` (default 200 000 cycles, `+RESP_TIMEOUT=<n>`) | tb/br_axi_agent.sv |
| AXI monitor | Every handshake at the rising edge, with the edge its VALID rose (request stall, response back-pressure) and, for AR, why it was held off (`ar_cause`); reset edges, and a check that every ARESETn pulse spans a clock edge so the scoreboard sees it in-stream (`MON-RST-PULSE`) | tb/br_axi_agent.sv |
| APB slave responder | Reactive: wait states and PSLVERR chosen per transfer, by address region (§3.2) or by a per-transaction plan from the test layer (`br_apb_mem::plan`, which overrides the region for the next transfer to that word and direction); memory model; random PRDATA/PREADY/PSLVERR outside the completing ACCESS cycle | tb/br_apb_agent.sv |
| APB monitor | Reconstructs SETUP/ACCESS/wait transfers, including aborted ones; re-samples PADDR / PWRITE / PWDATA at every ACCESS edge, the completing one included, against the SETUP values (`MON-APB-STABLE`) | tb/br_apb_agent.sv |
| Predictor | Register model, decode, enable/DECERR, RMW plan, merge, timeout rule, error recording, all from the MAS | tb/br_predictor.sv |
| Scoreboard | Per-edge ordered processing of AXI and APB events; transfer, data, response and cycle-timing checks | tb/br_scoreboard.sv |
| Assertions | Reset, APB protocol (incl. ACCESS after SETUP, abort only on timeout), AXI response dependencies, no duplicate response, bounded liveness, no EXOKAY, single outstanding, write-first, alignment, stimulus-side rules; each with an antecedent cover | sva/br_sva.sv |
| Coverage | Fifteen covergroups (COV-TXN, COV-STRB, COV-ERR, COV-TO, COV-TO-OFF, COV-CSR, COV-CTRL, COV-ERRREC, COV-ERRADDR, COV-LAT, COV-DATA from checked transactions; COV-REQ from request handshakes; COV-APB phase arcs and transfers from the APB monitor; COV-RST reset hits, phase x kind) | cov/br_coverage.sv |

### 3.1 DUT boundary: ports, parameters, clock and reset

| Signal / parameter | Direction (DUT view) | Driven by | Observed by | Notes |
|---|---|---|---|---|
| `ACLK` | in | `tb_top` clock, 10 ns | every component | Single clock: the APB side runs on ACLK (PCLK = ACLK, MAS §4.1); no second clock exists |
| `ARESETn` | in | AXI driver (BR_RESET items, on an edge or mid-cycle) | AXI monitor (reset edges), scoreboard, SVA | Active low, asynchronous assert / synchronous release (§4.1); PRESETn is driven from the same net (APB side shares the AXI reset, §4.1); A_APB_RESET_EQ checks PRESETn = ARESETn on the DUT pins (AMB-13: the MAS lists PCLK/PRESETn as outputs, the RTL takes them as inputs) |
| AW channel `AWADDR/AWVALID/AWREADY` | in / in / out | AXI driver | AXI monitor, SVA | No AWPROT: neither the MAS §4.2 port list nor `axi4lite_if` has a PROT signal, so none is driven or checked |
| W channel `WDATA/WSTRB/WVALID/WREADY` | in / in / in / out | AXI driver | AXI monitor, SVA | WSTRB width DATA_WIDTH/8 |
| B channel `BRESP/BVALID/BREADY` | out / out / in | DUT; BREADY by AXI driver | AXI monitor, scoreboard, SVA | |
| AR channel `ARADDR/ARVALID/ARREADY` | in / in / out | AXI driver | AXI monitor, SVA | No ARPROT (as for AW) |
| R channel `RDATA/RRESP/RVALID/RREADY` | out / out / out / in | DUT; RREADY by AXI driver | AXI monitor, scoreboard, SVA | |
| APB `PADDR/PSEL/PENABLE/PWRITE/PWDATA` | out | DUT | APB monitor, scoreboard, SVA | PSTRB/PPROT do not exist (APB3, and not in the MAS §4.3 port list) |
| APB `PRDATA/PREADY/PSLVERR` | in | APB responder (reactive) | APB monitor, SVA | Random values outside the completing ACCESS cycle |
| `ADDR_WIDTH` | parameter | 32 | | Only value in the MAS |
| `DATA_WIDTH` | parameter | 32 (default) or 64 via `+define+BR_DW=64` | | AXI and APB data width are equal (§10) |


### 3.2 APB responder regions and the response READY notation

Tests select APB slave behaviour by address (`br_apb_responder::pick_waits` / `pick_err`); the rows of §5 name the region, not its encoding. A per-transaction plan (`br_apb_mem::plan`, used by TS-05) overrides the region for the next transfer to one word and direction.

| Region (PADDR[31:24]) | Name in §5 | Wait states | PSLVERR |
|---|---|---|---|
| 0xD0 | 8-bit wait window | PADDR[15:8] | never |
| 0xD1 | 16-bit wait window (reaches TO_CYCLES = 0x1000 and 0xFFFF) | PADDR[23:8] | never |
| 0xE0 | error region | random (normal) | every transfer |
| 0xE1 | write-error region | random (normal) | writes only (RMW write leg) |
| 0xF0 | never-ready region | never ready (only a timeout ends it) | never |
| 0xF1 | never-ready write region | writes never ready, reads 0 | never |
| 0xF2 | never-ready write-leg region | writes never ready, reads PADDR[15:8] (RMW: the read leg completes, the write leg times out) | never |
| any other | normal region | 0 with `cfg.zero_wait_pct` %, else 0..`cfg.max_wait` | with `cfg.err_pct` % |

Response READY notation (B and R, `br_axi_item.resp_delay`, constraint `c_resp`): **-1** = BREADY / RREADY already high before VALID rises, so the handshake completes in the first VALID cycle; **n ≥ 0** = READY rises n cycles after the edge that first samples VALID, so VALID is held for n + 1 edges without READY. "Back-pressure -1..4" means every value from -1 to 4.

## 4. Checks

| ID | What is checked | Where |
|---|---|---|
| CHK-APB-UNEXPECTED | No APB transfer for control-block, DECERR or idle cycles; no extra transfers | scoreboard |
| CHK-APB-DIR / CHK-APB-ADDR | Direction and aligned PADDR of every planned transfer | scoreboard |
| CHK-APB-WDATA | Full write: WDATA. RMW: read-leg PRDATA merged with WDATA per WSTRB | scoreboard |
| CHK-APB-TIMING | First SETUP at acceptance + 2; RMW write SETUP the cycle after the read leg ends | scoreboard |
| CHK-TO | Abort only with TO_EN = 1 and exactly TO_CYCLES + 1 not-ready ACCESS cycles; no completion after more than TO_CYCLES waits | scoreboard |
| CHK-RESP | BRESP/RRESP code; B for writes, R for reads | scoreboard |
| CHK-RDATA | RDATA = PRDATA (APB read), or the mirrored value of the `uvm_reg` model `br_reg_block` (control block; writes predicted through the field access policies) | scoreboard, `tb/br_reg_model.sv` |
| CHK-RESP-EARLY | No response before all planned APB transfers | scoreboard |
| CHK-RESP-TIMING | VALID at last-ACCESS + 1; DECERR at acceptance + 2; register access within 4 cycles | scoreboard |
| CHK-CSR-LAT-CONST | Every register read answers at the same cycle offset from the start of service, and every register write likewise (AMB-06: no figure is imposed, a varying latency is reported) | scoreboard |
| CHK-RDATA-PROV | A CHK-RDATA mismatch confined to bits that rest on a provisional decision (STATUS.BUSY, AMB-04; the DW = 64 upper register lane, AMB-11); still a failure, named separately; its compare count shows how many checks depend on those decisions | scoreboard |
| DRV-RESP-TIMEOUT / DRV-READY-TIMEOUT | No response VALID within `cfg.resp_timeout` of acceptance, per channel; no READY within `cfg.ready_timeout` of VALID | AXI driver |
| MON-APB-STABLE | PADDR / PWRITE / PWDATA at every ACCESS edge equal their SETUP values | APB monitor |
| MON-RST-PULSE | Every ARESETn pulse is sampled low on at least one clock edge (the scoreboard's reset is in-stream) | AXI monitor |
| CHK-RESP-UNEXPECTED | No response without an accepted transaction | scoreboard |
| CHK-DRAIN | Nothing accepted and unanswered at end of test | scoreboard |
| CHK-NONVACUOUS | Per-test floors on responses, APB transfers and error responses; in any test that moved APB data, each core check (CHK-APB-DIR/ADDR/TIMING, CHK-RESP, CHK-RESP-TIMING) must have compared at least once. Whenever OKAY reads were observed on the pins, CHK-RDATA (and CHK-WRITE-FIRST, on every AR) must have compared; whenever an APB write leg was observed, CHK-APB-WDATA must have compared (counted from the pins, independent of the prediction). Every log prints `SB-CHECKS` (comparisons per check ID); `results/evidence/sb_checks.txt` sums them over the regression | scoreboard |
| CHK-COV | Per-test target behaviours (`need_cov`) all exercised | coverage |
| A_RST_OUTPUTS | REQ-RST-02 at every edge in reset: READY/VALID/PSEL/PENABLE 0, PWRITE 0, PADDR 0, PWDATA 0 | sva |
| A_RST_ASYNC | REQ-RST-03: the same outputs and values 1 ns after ARESETn falls (no clock edge) | sva |
| A_PENABLE_PSEL, A_ACCESS_AFTER_SETUP, A_SETUP_ACCESS, A_WAIT_HOLD, A_ACCESS_END | REQ-APB-01/02/04. A_WAIT_HOLD allows leaving a wait state without PREADY only while the CTRL.TO_EN shadow (rebuilt from OKAY register writes on the AXI pins) is 1 | sva |
| A_ABORT_DEADLINE | REQ-TO-01: with TO_EN = 1, a transfer still not ready in its TO_CYCLES + 1-th not-ready cycle is abandoned at the end of that cycle (scheduled deadline: a missing or late abort fails at the deadline edge, not at the liveness bound) | sva |
| A_ABORT_ONLY_ON_TIMEOUT, A_ABORT_SLVERR | REQ-TO-01/02: an abandoned transfer has exactly TO_CYCLES + 1 not-ready ACCESS cycles with TO_EN = 1, and is answered SLVERR | sva |
| A_B_AFTER_AW_W, A_R_AFTER_AR | REQ-AXI-04: response VALID only with an accepted, unanswered request (handshake counters) | sva |
| A_NO_DUP_B, A_NO_DUP_R | REQ-AXI-04: responses never outnumber requests | sva |
| A_RESP_LIVENESS / A_RESP_LIVENESS_TO_OFF | REQ-AXI-05: with TO_EN = 1 an outstanding request gets VALID within max(1024, 2 x TO_CYCLES + 32) cycles, the bound the timeout guarantees. With TO_EN = 0 the MAS allows an indefinite wait (§9.3), so the 1024-cycle bound is an environment property (`ENV_LIVE = 1`: the APB responder answers within 255 wait states); `ENV_LIVE = 0` removes it, and under `BR_SVA_FORMAL` an `s_eventually` form with a PREADY fairness assumption replaces both | sva |
| A_NO_EXOKAY_B, A_NO_EXOKAY_R | REQ-AXI-05 / §8.1 | sva |
| A_KNOWN_PAYLOAD | No X/Z on VALID-qualified payload (4-state simulators; run on Icarus as X4-PAYLOAD in TS-11, §5.3) | sva, TS-11 |
| M_NO_VALID_IN_RESET | The driver drives no VALID while ARESETn is low | sva |
| A_PADDR_ALIGNED, A_PADDR_WINDOW | REQ-ADDR-02, REQ-ADDR-01 | sva |
| A_PADDR_MAP, A_PWRITE_MAP | REQ-ADDR-01/02, REQ-WR-01/02, REQ-RD-01: every SETUP addresses the accepted AXI address (low bits cleared) with the planned direction (read; full write; partial write = read leg then write leg) | sva |
| A_PWDATA_MAP | REQ-WR-01/02: PWDATA = WDATA for a full write, merge(read-leg PRDATA, WDATA, WSTRB) for a partial write | sva |
| A_RDATA_MAP | REQ-RD-01: OKAY read data of an APB-window read = PRDATA of its transfer | sva |
| A_RESP_MAP | REQ-ERR-01/02/03, REQ-TO-01: register access -> OKAY, no APB; disabled window access -> DECERR, no APB; enabled APB access -> SLVERR iff a leg ended in PSLVERR or a timeout, else OKAY | sva |
| A_BVALID_HOLD, A_RVALID_HOLD | REQ-AXI-02 | sva |
| A_ONE_RESP, A_RESP_NO_APB, A_READY_IDLE | REQ-AXI-03 | sva |
| A_WRITE_FIRST | REQ-ORD-02 | sva |
| A_READY_PREASSERT | REQ-AXI-07: on every pin-observed IDLE edge (RST_SYNC edges after release, nothing captured or outstanding, no response VALID, no PSEL), AWREADY = WREADY = 1 and ARREADY = !(AWVALID or WVALID), independent of the VALIDs otherwise | sva |
| A_PARTIAL_READY | REQ-AXI-08: AW captured alone -> WREADY 1, AWREADY 0, ARREADY 0; W captured alone -> AWREADY 1, WREADY 0, ARREADY 0 | sva |
| A_REQ_ACCEPT_LIVENESS | REQ-AXI-07: no request VALID waits longer than 2 x the response-liveness bound + 64 edges for its READY (one transaction in service plus one write-first winner) | sva |
| A_APB_XFER_COUNT | REQ-WR-02/03, REQ-RD-01, REQ-ADDR-01: at each SETUP, the transaction has issued fewer than its allowed transfers (read / full write 1, partial write 2, register access 0) and no earlier leg of it failed (no RMW write-back after an errored read leg) | sva |
| A_ACCEPT_IDLE | REQ-ORD-03: an AW/W/AR handshake while an accepted request is unanswered, or a second AW (W) of an unanswered write | sva |
| CHK-ACCEPT-BUSY | REQ-ORD-03: the scoreboard saw a request accepted while another was in service or pending, or a read accepted while a write was half-captured (one of AW / W accepted) | scoreboard |
| CHK-WRITE-FIRST | REQ-ORD-02: no AR handshake on an edge where AWVALID or WVALID is high (a same-cycle write wins, §8.2); the AXI monitor stamps the write-pending state on each AR event | scoreboard |
| A_RESP_ORDER | REQ-ORD-01: at every response VALID the oldest pin-observed accepted request is of the same direction; at most 1 accepted and unanswered (single outstanding) | sva |
| A_KNOWN | No X/Z on control outputs (4-state simulators; run on Icarus as X4-CTRL in TS-11, §5.3) | sva, TS-11 |
| M_*VALID_HOLD | The AXI driver obeys VALID/payload hold (stimulus legality) | sva |
| M_APB_KNOWN | The APB responder drives known PREADY in ACCESS and known PSLVERR / PRDATA in the completing cycle (4-state simulators; stimulus legality) | sva |
| A_APB_RESET_EQ | REQ-RST-02, AMB-13: PRESETn = ARESETn on the DUT's APB port at every edge and at every change of either reset (§4.1) | sva |
| A_APB_NEEDS_REQ | REQ-AXI-03, REQ-ADDR-01, REQ-RST-04: PSEL only while exactly one accepted AXI request is unanswered (pin-observed handshake counters): no APB transfer from idle, after a reset discarded the transaction, for a register access already answered, or beside a second request. The SVA counterpart of CHK-APB-UNEXPECTED | sva |
| A_SETUP_LATENCY | REQ-PERF-01: an APB-window request accepted with ENABLE = 1 while idle (the completing AW/W handshake, or the AR handshake) is followed by SETUP (PSEL = 1, PENABLE = 0) exactly 2 edges later (CAPTURE_AXI, then APB_SETUP; §10, §7.4) | sva |
| A_DECERR_LATENCY | REQ-PERF-02, REQ-ERR-02: the same acceptance with ENABLE = 0 gives BVALID / RVALID exactly 2 edges later (CAPTURE_AXI, then the response; no APB phase, §7.4) | sva |
| A_RESP_LATENCY | REQ-PERF-01, REQ-TO-01: the response VALID rises on the edge after the transaction's final APB leg ends (PREADY completing the last planned leg, or a failing read leg of an RMW), and in the cycle a timeout abandons a transfer (§10 RETURN_RESP) | sva |
| M_AXI_KNOWN | Stimulus legality: the AXI master drives known AWVALID / WVALID / ARVALID / BREADY / RREADY, and known payload while VALID is high (4-state simulators) | sva |

## 5. Tests

Type: D = directed, R = constrained-random (seeded), M = mixed. Priority: P1 = must pass for sign-off, P2 = closure. Pass = simulator exit 0, `TEST PASSED`, no `%Error` or UVM_ERROR (SVA failures raise both), the per-test floors (resp / APB / err responses) met (CHK-NONVACUOUS), and every target behaviour listed for the test in `br_tests.sv` (`need_cov`, e.g. `rst_phase4` = reset during the RMW write-back) hit at least once (CHK-COV); and `scripts/run.sh` found a goal-only percentage for every covergroup of the run (a missing coverage file fails the run, `FCOV-MISSING`). TS-06 (timeout) and TS-07 (ordering) are split into scenario families TS-06a..d and TS-07a..e: each family is its own test class (`br_env_cfg.ts_case`, set by the test) with its own requirements, expected result, target behaviours and floors, and runs in both directed lists. There is no umbrella test, so no scenario runs twice in a regression. **Expected** states the observable result the checks require; the APB responder regions and the READY notation (-1..4) are defined in §3.2.

| ID | Test | Type | Priority | Scenario | Expected | Spec ref | REQ (REQ-) | Checks | Coverage | Pass (floors) |
|---|---|---|---|---|---|---|---|---|---|---|
| TS-01 | `br_smoke_test` | Smoke (D) | P1 | ID, CTRL, TIMEOUT read/write; full write and read back; partial write (RMW) and read back; unwritten location; 3 wait states | All responses OKAY; ID / CTRL / TIMEOUT read their §9.2 values, then the written ones; read-back equals the data written; the RMW leaves unstrobed bytes unchanged; with no wait states the response VALID is 4 cycles after acceptance (6 for a partial write) | §5.1, §6, §9.2 | RST-01/02, AXI-03/04/05/07, APB-01/02/04, WR-01/02, RD-01, ADDR-01, PERF-01 | CHK-RDATA, CHK-APB-*, CHK-RESP-TIMING, all SVA | COV-TXN, COV-CSR | 12 / 8 / – |
| TS-02 | `br_csr_test` | D+R | P1 | All registers and reserved offsets at reset; writes to RO/reserved ignored; TIMEOUT and CTRL byte strobes incl. WSTRB = 0, every single byte lane into each (TIMEOUT lane 1 alone = TO_CYCLES[15:8], lanes 2-3 reserved; CTRL lanes 1-3 reserved) and two-lane strobes; reserved bits; register access while disabled; 60 random register operations; decode boundaries 0x0FFC / 0x1000 / 0xFFFF_FFFC enabled and disabled | Reset values ID 0xA2B3_0001, CTRL 0x1, TIMEOUT 0x1000, all others 0; writes to RO and reserved offsets ignored (OKAY, value unchanged / 0); only strobed bytes of CTRL / TIMEOUT change; every register access OKAY with no APB transfer, enabled or disabled; 0x0FFC decodes to the register block, 0x1000 and 0xFFFF_FFFC to the APB window (DECERR while disabled) | §8.1, §9.1-§9.6 | RST-01/02, AXI-03/04/05/07, APB-01/02/04, ADDR-01/04, ERR-03, CSR-01/02, PERF-01 | CHK-RDATA, CHK-RESP, CHK-APB-UNEXPECTED, A_PADDR_WINDOW | COV-CSR x_reg_wstrb, x_reg_en, cp_wr_lanes; COV-TXN x_region_en | 100 / – / – |
| TS-03 | `br_apb_rw_test` | R | P1 | 300 random reads and full writes (address pool plus random window addresses), random channel delays, back-pressure, 0-4 wait states; then 16-24 wait states (timeout off out of reset) completing OKAY and PSLVERR, full and partial writes and reads, B/R held 1-3 cycles; data corners (all-0, all-1, 0x55, 0xAA, walking one in each byte, on every lane) written and read back | Each full write issues one APB write of WDATA at the aligned address; each read returns the PRDATA of its single APB read; OKAY, or SLVERR when PSLVERR; B / R held stable until READY | §6, §7.4, §8.1, §10 | RST-02, AXI-01/02/03/04/05/07, APB-01/02/03/04, WR-01, RD-01, PERF-01 | CHK-APB-*, CHK-RDATA, CHK-RESP-TIMING | COV-TXN x_kind_waits, x_kind_bp; COV-REQ; COV-DATA | 300 / 300 / – |
| TS-04 | `br_strobe_test` | D | P1 | All 16 WSTRB values with 0-2 wait states, read back; partial writes into read-leg and write-leg error regions; data corners per lane plus a single 1 walked across all DW bits, written and read back | Full strobe: one APB write. Partial strobe (incl. 0): APB read, then APB write of the merge (strobed bytes from WDATA, others from PRDATA); read-leg PSLVERR: SLVERR and no write leg; write-leg PSLVERR: SLVERR; read-back equals the merge | §5.1 | RST-02, AXI-03/04/05/07, APB-01/02/03/04, WR-01/02/03, RD-01, ERR-01, PERF-01 | CHK-APB-DIR, CHK-APB-WDATA, CHK-RESP | COV-STRB x_strb_resp, COV-ERR, COV-DATA x_lane_class_dir, x_lane_walk | 80 / 100 / 32 |
| TS-05 | `br_error_test` | D+R | P1 | PSLVERR on read, full write, RMW read leg, RMW write leg; DECERR on read, full and partial write while disabled (also into the error region); register access while disabled; error registers after every case; 120 operations with 30 % random PSLVERR; PSLVERR on a read and a write in every PADDR region (first window word, low 64 KB, lower half, upper half, last window word) | SLVERR for PSLVERR on any leg; DECERR and no APB transfer while ENABLE = 0; register block OKAY while disabled; after each error STATUS / ERR_ADDR / ERR_INFO hold that error (ERR_ADDR = the AXI address as issued, AMB-05), and an OKAY transaction leaves them unchanged | §5.1, §8.1, §9.5, §9.6 | RST-02, AXI-03/04/05/07, APB-01/02/04, WR-03, ERR-01/02/03, CSR-03, PERF-01/02 | CHK-RESP, CHK-RDATA (error registers), CHK-APB-UNEXPECTED | COV-ERR x_src_leg, COV-TXN x_kind_resp, COV-APB x_region_err | 150 / – / 30 |
| TS-06a | `br_timeout_limits_test` | D | P1 | TS-06 family `limits`: TO_CYCLES ∈ {0, 1, 3, 8, 16}, exactly at the limit and one beyond, on reads, full writes, RMW read leg, RMW write leg, never-ready slave | At exactly TO_CYCLES wait states the transfer completes OKAY; at TO_CYCLES + 1 not-ready cycles PSEL / PENABLE drop at the end of that cycle and the response is SLVERR, recorded as TIMEOUT; never-ready slave aborted at the same deadline | §7.4, §9.3 | RST-02, AXI-03/04/05/07, APB-01/02/04, WR-03, TO-01/03, PERF-01 | CHK-TO, A_ABORT_DEADLINE, A_ABORT_ONLY_ON_TIMEOUT, A_ABORT_SLVERR | COV-TO x_thr_out; need_cov timeout_read/write/rmw_read, timeout_at_limit | 40 / – / 20 |
| TS-06b | `br_timeout_rmw_legs_test` | D | P1 | TS-06 family `rmw_legs` (AMB-14): TO_CYCLES ∈ {1, 3, 8}; partial write whose read leg waits exactly TO_CYCLES and whose write leg is never ready (never-ready write-leg region, §3.2): the write leg is abandoned after its own TO_CYCLES + 1 cycles, SLVERR, ERR_INFO read back; partial write with both legs at exactly TO_CYCLES completes OKAY | The write leg is abandoned after its own TO_CYCLES + 1 not-ready cycles even though the read leg waited TO_CYCLES (count restarts per leg, AMB-14): SLVERR, ERR_INFO = TIMEOUT with IS_WRITE; both legs at exactly TO_CYCLES: OKAY | §5.1, §7.4, §9.3 | RST-02, AXI-03/04/05/07, APB-01/02/04, WR-03, TO-01/03, CSR-03, PERF-01 | CHK-TO (per transfer), CHK-RESP, CHK-RDATA (error record), A_ABORT_DEADLINE, A_RESP_LATENCY | COV-ERR timeout × write; need_cov timeout_rmw_write_after_wait | 12 / – / 3 |
| TS-06c | `br_timeout_off_test` | D | P1 | TS-06 family `off`: TO_EN = 0 with 90-200 wait states; TO_EN = 0 with TO_CYCLES = 0 and 0-20 wait states | With TO_EN = 0 no transfer is abandoned however long it waits, TO_CYCLES = 0 included; every response OKAY with the PRDATA / write data of the completed transfer | §9.3 | RST-02, AXI-03/04/05/07, APB-01/02/04, TO-02, PERF-01 | CHK-TO, A_WAIT_HOLD, A_ABORT_ONLY_ON_TIMEOUT | COV-TO-OFF x_thr_waits; need_cov to_off_zero_threshold | 10 / – / – |
| TS-06d | `br_timeout_wide_test` | D | P1 | TS-06 family `wide`: reset-value threshold 0x1000 and maximum 0xFFFF, at the limit (16-bit wait-window region, §3.2) and aborted (never-ready region) | Completes at exactly 0x1000 and 0xFFFF wait states; aborts after exactly 0x1001 and 0x10000 not-ready cycles (no 16-bit wrap of the counter) | §9.4 | RST-02, AXI-03/04/05/07, APB-01/02/04, TO-01, PERF-01 | CHK-TO, A_ABORT_DEADLINE, A_RESP_LIVENESS | COV-TO cp_thr reset / max; need_cov timeout_reset_thr/max_thr, limit_reset_thr/max_thr | 8 / – / 2 |
| TS-07a | `br_ordering_order_test` | D | P1 | TS-07 family `order`: AW before W and W before AW by 1-4 cycles | AWREADY (WREADY) drops after its channel is captured while the other write READY stays 1 and ARREADY stays 0; the APB SETUP comes 2 cycles after the later handshake | §7.3, §8.2 | RST-02, AXI-01/03/04/05/07/08, APB-01/02/04, WR-01, PERF-01 | A_PARTIAL_READY, CHK-APB-TIMING (from the later handshake) | COV-TXN x_kind_order; need_cov aw_first, w_first | 12 / 12 / – |
| TS-07b | `br_ordering_race_test` | D+R | P1 | TS-07 family `race`: 25 same-cycle write + read races and the AW/W/AR launch-delay grid 0-2 (27 cases; AW alone, W alone and both beside a read, AMB-15) | A write and a read presented together: the write is accepted (AW and W), the AR is held off until that write is answered, then served; no AR handshake while AWVALID or WVALID is high in the same cycle | §7.3, §8.2 | RST-02, AXI-01/03/04/05/07, ORD-01/02, APB-01/02/04, PERF-01 | A_WRITE_FIRST, CHK-WRITE-FIRST, A_READY_PREASSERT | COV-REQ x_ch_stall; C_RACE, C_AR_WAITS_FOR_WRITE; need_cov ar_stall | 50 / 40 / – |
| TS-07c | `br_ordering_bp_test` | D+R | P1 | TS-07 family `bp`: B / R READY policy -1..4 (§3.2: -1 = READY before VALID; n = VALID held n + 1 edges) and 60 back-to-back requests | BVALID / RVALID and BRESP / RRESP / RDATA stay stable until READY; with READY-first (-1) the handshake completes in the first VALID cycle; a back-to-back request is accepted on the edge after the response handshake | §11, AXI | RST-02, AXI-02/03/04/05/07, APB-01/02/04, PERF-01 | A_BVALID_HOLD, A_RVALID_HOLD, CHK-RESP-TIMING | COV-TXN x_kind_bp, x_resp_bp; need_cov resp_backpressure | 70 / 50 / – |
| TS-07d | `br_ordering_busy_test` | D | P1 | TS-07 family `busy`: a write presented while a read is in service and a read while a full / RMW write is in service | A request presented while another is in service is held off with READY low and accepted only after that response handshake; responses return in acceptance order | §2, §11 | RST-02, AXI-03/04/05/06/07, ORD-01/03, APB-01/02/04, WR-02, PERF-01 | A_ACCEPT_IDLE, CHK-ACCEPT-BUSY, A_RESP_ORDER | COV-TXN cp_queued; C_WR_WAITS_FOR_RD, C_RD_WAITS_FOR_WR; need_cov queued | 12 / 8 / – |
| TS-07e | `br_ordering_pipe_test` | R | P1 | TS-07 family `pipe`: 60 pipelined requests with 2-3 in flight | At most one transaction accepted at a time with 2-3 requests in flight; responses in acceptance order; no request lost, duplicated or answered twice | §2, §7.3 | RST-02, AXI-03/04/05/06/07, ORD-01/03, APB-01/02/04, PERF-01 | A_READY_IDLE, A_RESP_ORDER, A_APB_NEEDS_REQ | COV-TXN cp_queued; COV-REQ x_ch_stall; need_cov queued | 50 / 30 / – |
| TS-08 | `br_reset_test` | D+R | P1 | directed resets on half-captured writes of both orders (AW captured with W pending, and W captured with AW pending, on an edge and mid-cycle), across the RMW phases, and on register and DECERR transactions (0-3 cycles in, with the response held); reset while a transfer waits with the timeout armed (TO_EN = 1, TO_CYCLES = 12; never-ready read and RMW read leg, 6 and 11 cycles in): registers back to reset values (TO_EN = 0, TIMEOUT 0x1000), no stale abort, the next long wait completes; then 40 transactions with reset asserted 0-9 cycles in (idle, half-captured write, capture, APB, RMW write-back, response), on an edge or mid-cycle; registers back to reset values; traffic recovers | During reset every READY / VALID / PSEL / PENABLE and the APB payload are 0; a transaction hit by reset gets no response; afterwards registers and the error record are back at their reset values, no stale timeout fires, and the next transaction is correct | §4.1, §8.2 | RST-01/02/03/04, AXI-03/04/05/07/08, APB-01/02/04, CSR-01/02/03, PERF-01 | A_RST_OUTPUTS, A_RST_ASYNC, CHK-RESP-UNEXPECTED, CHK-DRAIN, M_NO_VALID_IN_RESET | COV-RST x_phase_kind, x_phase_mid; need_cov rst_in_armed_wait | 80 / – / – |
| TS-09 | `br_unaligned_test` | D | P1 | APB reads, writes and partial writes with every low address bit offset (1-3 at DW = 32, 1-7 at DW = 64); ID, CTRL, TIMEOUT and reserved space through unaligned offsets; unaligned accesses on every decode edge, enabled and disabled: last control-block word (0x0FFD-0x0FFF), first window word (0x1001-0x1003, PADDR 0x1000), last window word (up to 0xFFFF_FFFF) | PADDR has its low log2(DW/8) bits zero; a register is selected by its aligned offset; each decode edge decodes by the aligned word (0x0FFD-0x0FFF register block, 0x1001-0x1003 → PADDR 0x1000) | §5, §8.1 | RST-02, AXI-03/04/05/07, APB-01/02/04, ADDR-02/03/04, PERF-01 | A_PADDR_ALIGNED, A_PADDR_WINDOW, CHK-APB-ADDR, CHK-APB-UNEXPECTED, CHK-RDATA, CHK-RESP | COV-TXN x_kind_low, x_region_low, x_region_en | 20 / 12 / – |
| TS-10 | `br_random_test` | R | P2 | Decode boundaries, then 600 weighted items (table below), in phases of 50 with 1-3 requests in flight, random AW/W/AR skew on races; PADDR region sweep without and with PSLVERR; gap sweep | Every response, APB transfer, data word and register value equals the prediction; no assertion fails; the listed target behaviours are exercised | §2, §4.1, §5, §5.1, §6, §7.3, §7.4, §8.1, §8.2, §9.1-§9.6 | RST-02/03/04, AXI-01/03/04/05/06/07/08, ORD-01/02/03, APB-01/02/03/04, WR-02, RD-01, ADDR-01/02/03/04, ERR-01/02, TO-01, CSR-03, PERF-01/02 | CHK-APB-DIR/ADDR/WDATA/TIMING/UNEXPECTED, CHK-RDATA, CHK-RESP, CHK-RESP-TIMING, CHK-TO, CHK-DRAIN; A_WRITE_FIRST, A_RESP_ORDER, A_READY_IDLE, A_ONE_RESP, A_PADDR_ALIGNED, A_WAIT_HOLD, A_RST_OUTPUTS | COV-TXN (x_kind_resp, x_kind_waits, x_kind_low, x_region_en, x_resp_bp), COV-STRB, COV-ERR, COV-RST, COV-REQ, COV-APB; need_cov: rmw decerr pslverr_read queued unaligned ar_stall rst_mid (br_tests.sv; same goal at both widths) | 450 / 300 / 10 |

### 5.0 Why each test is directed or random

| Test | Type | Rationale |
|---|---|---|
| TS-01 `br_smoke_test` | D | Bring-up: one of each transaction class with known data, so a failure points at one path |
| TS-02 `br_csr_test` | D+R | Reset values, RO/reserved behaviour and exact byte-strobe merges need chosen values (directed); 60 random register operations then mix orders the directed list does not enumerate |
| TS-03 `br_apb_rw_test` | R | Data-path correctness is value-independent: random addresses, data, delays and wait states find lane and timing slips faster than lists; the long-wait tail is directed so its bins close at both widths |
| TS-04 `br_strobe_test` | D | The strobe space is small (16 patterns per chunk), so it is enumerated exhaustively rather than sampled |
| TS-05 `br_error_test` | D+R | Each error source on each leg is a distinct corner placed deterministically; a random 30 % PSLVERR mix then checks the error record under arbitrary interleavings |
| TS-06a..d `br_timeout_{limits,rmw_legs,off,wide}_test` | D | Timeout boundaries are exact cycle counts (TO_CYCLES and TO_CYCLES + 1, 0x1000, 0xFFFF); random wait states would almost never land on them. Split into four families so a failing boundary class (limits, per-leg RMW, disabled, wide thresholds) reruns alone |
| TS-07a..e `br_ordering_{order,race,bp,busy,pipe}_test` | D+R | Same-edge races and the AW/W/AR skew grid are enumerated (every delay combination 0-2); back-to-back and pipelined phases are random to vary what is held off. Split into five families (order, race, back-pressure, busy, pipelined) with their own targets |
| TS-08 `br_reset_test` | D+R | Every phase × on-edge/mid-cycle × kind is placed directly (directed sweep), then 40 random reset points catch phases the sweep's timing assumptions miss |
| TS-09 `br_unaligned_test` | D | Every low-bit offset at the configured width is enumerated |
| TS-10 `br_random_test` | R | Constrained-random interaction of all features with seeds 1-5 (item constraints plus randcase weights); finds combinations no directed list names |

Randomization style: transaction fields that have legal ranges and relations (launch delays, READY policy, strobes, data, reset point) are `rand` members of `br_axi_item` with named constraints (`c_delays`, `c_resp`, `c_strb`, `c_rst`, `c_idle`) and are drawn with `randomize() with {...}`. Scenario choice (which kind next, which region, which threshold) is procedural (`randcase`, `$urandom_range`) inside the sequences, because it steers coverage by phase (e.g. every 50th item re-enables the bridge) and the weights are clearer as a table (§5.1) than as a distribution constraint. Both draw from the one seeded RNG, so TEST + SEED reproduces a run.

### 5.1 TS-10 weights (randcase)

| Weight | Item |
|---|---|
| 30 | write (random strobe 50 % full), AW/W delay 0-3, B back-pressure -1..3 |
| 30 | read, AR delay 0-3, R back-pressure -1..3 |
| 6 | register read (incl. reserved) |
| 2 | CTRL write (ENABLE / TO_EN random) |
| 2 | TIMEOUT write (0-12) |
| 6 + 6 | write / read into the fixed-wait region (0-14 wait states) |
| 4 | write + read with independent AW/W/AR skew 0-3 |
| 4 | PSLVERR region (write, or RMW write-leg error) |
| 2 | transaction with reset 0-8 cycles in |
| 2 | idle 1-6 cycles |

Every 50th item re-enables the bridge; after the mix, a PADDR region sweep (first window word, low 64 KB, lower and upper half, last word; read and write) and a PSLVERR region sweep (the same addresses with the responder's error probability at 100 %, COV-APB x_region_err) and a gap sweep (every transaction kind, register writes and DECERR kinds included, after a 2- and a 6-edge idle gap, at both widths) close COV-APB cp_region / x_region_err and COV-TXN x_kind_gap; 25 % of addresses are random window addresses and 20 % unaligned. The write, read, race and reset-in-flight items are `br_axi_item::randomize() with {kind == ...; addr == ...}`: launch delays, READY policy, data, strobes and the reset point come from the item's named constraints (`c_delays`, `c_resp`, `c_strb`, `c_rst`, `c_idle`).

### 5.2 Seeds and closure

- Seed policy: directed tests run with seed 1. `random.list` tests (TS-02/03/05/07b/07c/07e/08/10) also run with seeds 2-5 in the standard regression; `SEEDS="..."` extends it. The seed is the only source of randomness (`+verilator+seed+<n>`, passed by `scripts/run.sh`; all stimulus uses `$urandom`), so TEST + SEED + RTL reproduces a run exactly.
- Seed budget: standard regression = 17 directed runs (8 tests + 9 family tests) + 8 tests x 4 seeds = 49 runs at 32-bit, and the same 17 + 8 x 4 = 49 runs at 64-bit (`dw64.list`, `dw64_random.list`); 86 runs in all. Sign-off budget: `SEEDS="2..21"` (20 seeds: 19 + 120 = 139 runs per width); a new failing seed is added to the directed list until fixed.
- Closure targets: all P1 tests pass on the reference-fixed RTL; every SVA cover `C_*` hit at least once across the regression; every legal bin of COV-REQ, COV-STRB, COV-ERR, COV-TO, COV-TO-OFF, COV-CSR and COV-RST hit; COV-TXN crosses at 100 % of legal cells, measured over the bin-level union by `scripts/fcov_union.py`; every run ends with one `FCOV <covergroup> samples=<n> pct=<p>` line per covergroup (goal-only percentage of that run, illegal and ignore cells removed; a missing percentage fails the run); no illegal bin hit; every mutant in `scripts/mutate.sh` killed.
- 64-bit: every test of `dw64.list` (TS-01..TS-05, TS-08..TS-10 and the TS-06 / TS-07 families) passes with `+define+BR_DW=64` on seed 1, and the eight `dw64_random.list` tests (TS-02/03/05/07b/07c/07e/08/10) on seeds 2-5.


### 5.3 TS-11: 4-state X/Z run (Icarus, outside the UVM suite)

Verilator is 2-state, so the X/Z rules (A_KNOWN, A_KNOWN_PAYLOAD, M_APB_KNOWN) cannot fire in the UVM regression. `scripts/run_x4.sh` runs them on Icarus Verilog (4-state) with `tests/x4/br_x4_tb.sv`, a self-checking bench that states the same rules as procedural checks (Icarus does not run concurrent SVA). TS-11 is not a UVM test, so it has no row in the §5 test table and the §6 inverse; it adds 4-state evidence to REQ-RST-02 (reset outputs), REQ-APB-03 (PRDATA / PSLVERR used only from the completing ACCESS cycle: X there elsewhere must not reach the AXI side), REQ-WR-02 (the RMW merge) and REQ-RD-01.

| Run | Stimulus | Checks | Required verdict |
|---|---|---|---|
| clean | X on AWADDR / WDATA / WSTRB / ARADDR while their VALID is low; X on PRDATA / PSLVERR outside the completing ACCESS cycle and on PREADY outside ACCESS; traffic: ID read, TIMEOUT write, APB full write and read-back, RMW (merge checked), unaligned write / read, PSLVERR read and RMW, STATUS after PSLVERR, DECERR read / write, timeout read and RMW (TO_EN = 1), reset in the middle of a never-ready wait, recovery | X4-CTRL (READY / VALID / PSEL / PENABLE known every falling edge, and 0 in reset); X4-PAYLOAD (PADDR / PWRITE with PSEL, PWDATA with an APB write, BRESP with BVALID, RRESP with RVALID, RDATA with an OKAY RVALID); X4-DATA (read-back and response values) | PASS on the reference-fixed RTL |
| x_prdata | as clean, PRDATA X in the completing ACCESS cycle of reads | as clean | FAIL by X4-PAYLOAD (negative control) |
| x_ready | as clean, DUT AWREADY forced X for two cycles after reset | as clean | FAIL by X4-CTRL (negative control) |

On the shipped RTL the clean run fails on BUG-001 (READYs high during reset, X4-CTRL), recorded for information.

## 6. Traceability

| Requirement | Tests | Checks | Coverage |
|---|---|---|---|
| REQ-RST-01 | TS-01, TS-02, TS-08 | CHK-RDATA (register reset values), A_RST_OUTPUTS | COV-CSR |
| REQ-RST-02 | all (power-on), TS-08 | A_RST_OUTPUTS, A_RST_ASYNC (incl. PADDR/PWRITE/PWDATA = 0), A_APB_RESET_EQ | COV-RST |
| REQ-RST-03 | TS-08, TS-10 | A_RST_ASYNC | COV-RST x_phase_mid |
| REQ-RST-04 | TS-08, TS-10 | CHK-RESP-UNEXPECTED, CHK-APB-UNEXPECTED, A_APB_NEEDS_REQ, CHK-DRAIN, recovery reads, M_NO_VALID_IN_RESET | COV-RST x_phase_kind (incl. rmw_writeback × wr_part); need_cov rst_in_armed_wait (reset during a timeout-armed wait) |
| REQ-AXI-01 | TS-07a, TS-07b, TS-03, TS-10 | CHK-APB-TIMING (from the later handshake), CHK-APB-WDATA | COV-TXN cp_order, x_kind_order |
| REQ-AXI-02 | TS-07c, TS-03 | A_BVALID_HOLD, A_RVALID_HOLD | COV-TXN cp_bp, x_kind_bp |
| REQ-AXI-03 | all | A_ONE_RESP, A_RESP_NO_APB, A_READY_IDLE, A_APB_NEEDS_REQ, CHK-RESP-UNEXPECTED, CHK-APB-UNEXPECTED | COV-TXN cp_queued; C_APB_NEEDS_REQ |
| REQ-ORD-01 | TS-07b, TS-07d, TS-07e, TS-10 | A_RESP_ORDER; scoreboard acceptance-order queue (CHK-RESP, CHK-RDATA) | COV-TXN cp_queued; C_ORDER_WR_THEN_RD, C_ORDER_RD_THEN_WR, C_ORDER_SAME_EDGE |
| REQ-ORD-03 | TS-07d, TS-07e, TS-10 (requests presented while busy) | A_ACCEPT_IDLE, CHK-ACCEPT-BUSY (incl. a read accepted while a write is half-captured), A_RESP_ORDER (queue depth 1) | COV-TXN cp_queued (presented while busy); C_WR_WAITS_FOR_RD, C_RD_WAITS_FOR_WR, C_ACCEPT_AFTER_RESP |
| REQ-ORD-02 | TS-07b, TS-10 | A_WRITE_FIRST, CHK-WRITE-FIRST | C_RACE, C_AR_WAITS_FOR_WRITE, COV-REQ ar × stall |
| REQ-APB-01/02/04 | all with APB traffic | A_PENABLE_PSEL, A_ACCESS_AFTER_SETUP, A_SETUP_ACCESS, A_WAIT_HOLD, A_ACCESS_END | COV-TXN cp_waits, C_SETUP, C_ACCESS, C_ACCESS_DONE, C_WAIT_STATE, C_LONG_WAIT |
| REQ-APB-03 | TS-03, TS-04, TS-10 (responder noise) | CHK-RDATA, CHK-APB-WDATA (RMW merge), CHK-RESP | COV-TXN x_kind_waits |
| REQ-WR-01 | TS-01, TS-03, TS-04, TS-07a | CHK-APB-DIR/ADDR/WDATA, CHK-APB-UNEXPECTED, A_PWRITE_MAP, A_PWDATA_MAP | COV-STRB full; COV-DATA x_lane_class_dir (write), x_lane_walk |
| REQ-WR-02 | TS-01, TS-04, TS-07d, TS-10 | CHK-APB-DIR (read then write), CHK-APB-WDATA (merge), CHK-APB-TIMING (write leg), A_PWRITE_MAP, A_PWDATA_MAP | COV-STRB all bins, C_RMW |
| REQ-WR-03 | TS-04, TS-05, TS-06a, TS-06b | CHK-APB-UNEXPECTED (no write-back), A_APB_XFER_COUNT (no SETUP after a failed leg; transfer count per kind), CHK-RESP | COV-ERR x_src_leg rmw_read; C_RMW_RD_ERR |
| REQ-RD-01 | TS-01, TS-03, TS-04, TS-10 | CHK-RDATA, CHK-RESP, A_RDATA_MAP | COV-TXN apb_rd; COV-DATA x_lane_class_dir (read) |
| REQ-ADDR-01 | TS-01, TS-02, TS-10 | CHK-APB-UNEXPECTED, CHK-APB-ADDR, A_PADDR_WINDOW, A_PADDR_MAP, A_APB_NEEDS_REQ | COV-TXN cp_kind; COV-APB cp_region |
| REQ-ADDR-02 | TS-09, TS-10 | A_PADDR_ALIGNED, CHK-APB-ADDR, A_PADDR_MAP | COV-TXN cp_low, x_kind_low, x_region_low |
| REQ-ADDR-03 | TS-09, TS-10 | CHK-RDATA | COV-TXN x_kind_low, x_region_low |
| REQ-ADDR-04 | TS-02, TS-09, TS-10 | CHK-APB-UNEXPECTED, CHK-APB-ADDR, CHK-RESP, A_PADDR_WINDOW | COV-TXN cp_region, x_region_en, x_region_low |
| REQ-AXI-04 | all | A_B_AFTER_AW_W, A_R_AFTER_AR, A_NO_DUP_B, A_NO_DUP_R, CHK-RESP-UNEXPECTED | C_B_DEP, C_R_DEP, C_B_HS, C_R_HS |
| REQ-AXI-05 | all, TS-06a, TS-06d | A_RESP_LIVENESS, A_NO_EXOKAY_*, CHK-DRAIN | COV-TXN cp_resp (illegal exokay), C_LONG_SERVICE |
| REQ-AXI-06 | TS-07d, TS-07e, TS-10 | A_READY_IDLE, scoreboard acceptance order, M_*VALID_HOLD | COV-REQ x_ch_stall, C_AW_STALL, C_W_STALL, C_AR_STALL |
| REQ-AXI-07 | all (every request after an idle cycle), TS-07b, TS-07c, TS-10 | A_READY_PREASSERT, A_REQ_ACCEPT_LIVENESS, A_WRITE_FIRST, CHK-RESP-TIMING (§10 4-cycle best case from the VALID cycle) | COV-REQ x_ch_stall (stall none), COV-TXN cp_gap b2b; C_IDLE_READY_NOVALID, C_IDLE_READY_WR, C_IDLE_READY_RD |
| REQ-AXI-08 | TS-07a (AW-first / W-first by 1-4 cycles), TS-08, TS-10 | A_PARTIAL_READY, A_ACCEPT_IDLE, CHK-APB-TIMING (from the later handshake) | COV-TXN cp_order; C_AW_ONLY_HELD, C_W_ONLY_HELD, C_AW_BEFORE_W, C_W_BEFORE_AW |
| REQ-ERR-01 | TS-04, TS-05, TS-10 | CHK-RESP, A_RESP_MAP | COV-ERR pslverr, COV-STRB x_strb_resp, COV-APB x_region_err |
| REQ-ERR-02 | TS-05, TS-10 | CHK-RESP, CHK-APB-UNEXPECTED, CHK-RESP-TIMING, A_RESP_MAP, A_DECERR_LATENCY | COV-ERR decerr, COV-TXN dec_* |
| REQ-ERR-03 | TS-02, TS-05 | CHK-RESP, CHK-RDATA, A_RESP_MAP | COV-CSR x_reg_en |
| REQ-TO-01 | TS-06a, TS-06b, TS-06d, TS-10 | CHK-TO, CHK-RESP, CHK-RESP-TIMING, A_ABORT_ONLY_ON_TIMEOUT, A_ABORT_DEADLINE, A_ABORT_SLVERR, A_RESP_LATENCY | COV-TO x_thr_out, C_TIMEOUT_ABORT, C_ABORT_DEADLINE |
| REQ-TO-02 | TS-06c | CHK-TO, A_WAIT_HOLD, A_ABORT_ONLY_ON_TIMEOUT (abort with TO_EN = 0 is an error) | COV-TO-OFF x_thr_waits, illegal timeout_while_disabled |
| REQ-TO-03 | TS-06a, TS-06b | CHK-TO (counted per leg, AMB-14), CHK-APB-UNEXPECTED | COV-ERR timeout × rmw_read / write; need_cov timeout_rmw_write_after_wait (TS-06b) |
| REQ-CSR-01/02 | TS-02, TS-08 | CHK-RDATA | COV-CSR x_reg_dir, x_reg_wstrb, cp_wr_lanes (per-lane partial strobes into CTRL / TIMEOUT); COV-CTRL cp_tr (enable/disable, timeout arm/disarm) |
| REQ-CSR-03 | TS-05, TS-06b, TS-08, TS-10 | CHK-RDATA on STATUS/ERR_ADDR/ERR_INFO after each error (persistence: AMB-12), A_RESP_MAP | COV-ERR, COV-ERRREC cp_status, cp_info, cp_status_tr (first error / overwrite / persist / reset clears); COV-ERRADDR x_state_src, x_src_dir (ERR_ADDR at reset, cleared by reset, aligned / unaligned per source) |
| REQ-PERF-01 | all with APB traffic | CHK-APB-TIMING, CHK-RESP-TIMING, A_SETUP_LATENCY (SETUP at acceptance + 2), A_RESP_LATENCY (VALID on the edge after the final leg) | COV-TXN cp_waits, cp_bp; COV-LAT x_akind_extra (latency beyond the §10 best case per APB kind); C_SETUP_LATENCY, C_FINAL_LEG |
| REQ-PERF-02 | TS-05, TS-10 | CHK-RESP-TIMING, A_DECERR_LATENCY (VALID at acceptance + 2) | COV-TXN dec_*; C_DECERR_LATENCY |

## 7. Functional coverage

Sampling: COV-REQ at each AXI request handshake (AXI monitor); COV-RST at each reset hit (scoreboard, with the phase it interrupted); all others at the response handshake of each checked transaction, with the response the bridge returned. COV-DATA at the same response handshake, from the stimulus side (strobed WDATA bytes of APB writes; PRDATA bytes of OKAY APB reads). The simulator prints `FCOV <name> samples=<n>` per covergroup at the end of every test; `scripts/run.sh` then computes the run's goal-only percentage from its coverage file and appends `FCOV <name> samples=<n> pct=<p>` per covergroup (the run fails if any percentage is missing).

| ID | Covergroup | Content |
|---|---|---|
| COV-TXN | `br_txn_cg` | kind (7) × observed response (illegal: EXOKAY; register SLVERR/DECERR; DECERR from APB; OKAY/SLVERR on DECERR kinds), × wait class (0/1/2-4/5-15/16+), × AW/W order, response × back-pressure (x_resp_bp), × address low bits, × B/R back-pressure; queued flag (request presented while the previous one was in service, REQ-ORD-03); decode region (control-block base/top word, APB base/top word, middles) × enabled; × CTRL configuration (kind × ENABLE × TO_EN, `x_kind_cfg`; illegal: an APB transfer while disabled, DECERR while enabled). Inter-request gap (queued behind the previous transaction / back-to-back on the edge after its response / 2-4 / 5+ idle edges) × kind (x_kind_gap). Every bin is a goal at both widths (no width-specific exclusion in COV-TXN). |
| COV-STRB | `br_strb_cg` | The SW-bit WSTRB sampled per 4-lane chunk (chunk 0 = lanes 3..0, chunk 1 = lanes 7..4 at 64-bit): all 16 patterns per chunk in named groups (full, none, byte, half, three-byte, sparse) × chunk, × observed OKAY/SLVERR; whole-strobe shape (full / none / chunk-wise / partial) so a half-full 64-bit strobe is never counted as full |
| COV-APB | `br_apb_phase_cg`, `br_apb_xfer_cg` | Fed by the APB monitor. Every clock: phase arc prev → cur (IDLE→SETUP, SETUP→ACCESS, ACCESS wait, ACCESS→IDLE, ACCESS→SETUP back-to-back); illegal bins IDLE→ACCESS, SETUP→IDLE, SETUP→SETUP, PENABLE without PSEL. Every transfer: direction × wait class × PSLVERR, direction × gap to the previous transfer (back-to-back / 2-4 / 5+; a gap of 1 and read × back-to-back are `illegal_bins` (`one_impossible`, `read_b2b`): only the RMW write leg follows ACCESS directly and independent transfers are separated by response, IDLE and CAPTURE cycles, so a hit is a DUT error; the first transfer after reset has no predecessor and is an `ignore_bins`, `no_predecessor`), completed vs timeout-aborted. `br_apb_xfer_cg` also covers the PADDR region of every transfer (first window word, low 64 KB, lower half, upper half incl. PADDR[31] = 1, last window word) × direction, and region × PSLVERR (`x_region_err`: an error from every region). |
| COV-ERR | `br_err_cg` | Error source (PSLVERR/timeout/DECERR) × leg (read, RMW read, write) |
| COV-TO | `br_to_cg` | TO_CYCLES class (0 / 1 / 2-15 / 16+ / reset value 0x1000 / maximum 0xFFFF) × outcome (below limit / exactly at limit / aborted); zero × below pruned as unreachable; the at-limit cells of 0x1000 and 0xFFFF are reached through the 16-bit wait window 0xD1 (TS-06) |
| COV-TO-OFF | `br_to_off_cg` | TO_EN = 0: TO_CYCLES zero/non-zero × wait states (none / 1-15 / 16+); illegal bin for any timeout while disabled |
| COV-CSR | `br_csr_cg` | Each register and the reserved space × read/write, × enabled/disabled, × write strobe class (full / none / partial); `cp_wr_lanes`: which byte lanes a partial write strobes into CTRL and TIMEOUT (lane 0 / 1 / 2 / 3 alone, multi-lane), sampled per 32-bit sub-word (AMB-11 at DW = 64) |
| COV-ERRREC | `br_errrec_cg` | Error record read back (sampled on every checked STATUS / ERR_INFO read): STATUS no error / PSLVERR / DECERR / TIMEOUT code; ERR_INFO none and each source × read/write. Illegal bins: valid with code 00, a code without valid, IS_WRITE alone, more than one source bit Transitions between consecutive STATUS reads ({previous, current} LAST_ERR fields, `cp_status_tr`): stay none, first error per class, overwrite by another class, same class persisting, cleared by reset (AMB-12). Sampled with the RDATA the bridge returned. |
| COV-ERRADDR | `br_erraddr_cg` | ERR_ADDR read back (every checked OKAY read of 0x010), classified against an error record the coverage tracks itself from the checked responses and the resets (not read from the predictor): zero at reset; zero after a reset cleared a recorded error (AMB-12); the recorded AXI address aligned / unaligned to the data word (AMB-05); illegal: any other value. Crossed with the recorded error source (PSLVERR / DECERR / timeout) and with its direction |
| COV-RST | `br_rst_cg` | Phase hit by reset (idle / half-captured write / captured / APB / RMW write-back / response) × on-edge vs mid-cycle, × kind in service |
| COV-REQ | `br_req_cg` | AW / W / AR handshake × cycles held off with READY low (0 / 1 / 2-4 / 5+); for AR, the hold-off cause (none / busy = a transaction in service / write_first = a write presented on the AR's first VALID edge, MAS §8.2, AMB-15) × stall length |
| COV-LAT | `br_lat_cg` | APB-window kind (read / full write / partial write) × response latency beyond the §10 best case (exactly best / +1 / +2-4 / +5-15 / +16 or more), measured from acceptance to the first response VALID edge |
| COV-CTRL | `br_ctrl_cg` | CTRL {TO_EN, ENABLE} transitions made by OKAY register writes: disable, re-enable, arm timeout, disarm timeout, rewrite same value (both widths; at DW = 64 CTRL is lanes 4-7 of word 0x000, AMB-11) |
| COV-DATA | `br_data_cg` | Data-value corners per byte lane: lane (SW lanes) × class (0x00 / 0xFF / 0x55 / 0xAA / walking one) × direction (strobed WDATA of APB writes, PRDATA of OKAY APB reads), and lane × walking-one bit position (each of the 8 bit lines of every lane driven alone) |
| SVA covers | `C_*` in br_sva.sv | Every handshake (C_AW/W/AR/B/R_HS); request stalls (C_AW/W/AR_STALL, C_AR_WAITS_FOR_WRITE); response dependency (C_B_DEP, C_R_DEP); APB phases (C_SETUP, C_ACCESS, C_ACCESS_DONE, C_WAIT_STATE, C_LONG_WAIT, C_TIMEOUT_ABORT, C_ABORT_DEADLINE, C_PSLVERR, C_RMW); long service; race; AW-before-W; W-before-AW; DECERR; unaligned; TO_EN shadow; reset held / during APB / during response; latency antecedents (C_APB_NEEDS_REQ, C_SETUP_LATENCY, C_DECERR_LATENCY, C_FINAL_LEG) |

## 8. Failure modes and the checks that catch them

| Fault | Caught by ("first" = the check `scripts/mutate.sh` reports first; README mutation table) |
|---|---|
| READY high during reset | A_RST_OUTPUTS (BUG-001, M01) |
| Synchronous reset | A_RST_ASYNC (BUG-002, M02) |
| Read accepted beside a pending write | A_READY_PREASSERT first, then A_WRITE_FIRST / CHK-WRITE-FIRST (BUG-003, M03) |
| PADDR not aligned | A_PADDR_MAP first, A_PADDR_ALIGNED, CHK-APB-ADDR (BUG-004, M04) |
| Unaligned register decode | CHK-RDATA (BUG-005, M05) |
| Wrong RMW merge lanes | A_PWDATA_MAP first, CHK-APB-WDATA (M06) |
| Partial write without RMW | A_PWDATA_MAP first, CHK-APB-DIR (M07) |
| Timeout off by one | A_ABORT_DEADLINE first, CHK-TO (M08) |
| Read data corruption | A_RDATA_MAP first, CHK-RDATA (M09) |
| Wrong STATUS error code | CHK-RDATA (M10) |
| Wrong register reset value | CHK-RDATA / CHK-RESP (M11) |
| Response dropped without READY | A_BVALID_HOLD first (M12); A_ACCEPT_IDLE when the next request is accepted while the dropped B is still owed |
| Wait states ignored | A_RESP_MAP first, CHK-RDATA / CHK-RESP-TIMING (M13) |
| Wrong ERR_ADDR | CHK-RDATA (M14) |
| Timeout while disabled | A_ABORT_ONLY_ON_TIMEOUT first, CHK-TO (M15) |
| AW/W accepted while a read is captured | A_ACCEPT_IDLE / CHK-ACCEPT-BUSY (BUG-003 write side, M16) |
| No READY pre-assertion in IDLE | A_READY_PREASSERT (M17) |
| WREADY dropped after AW alone | A_PARTIAL_READY (M18) |
| RMW write-back after a failed read leg | A_APB_XFER_COUNT, CHK-APB-UNEXPECTED (M19) |
| Timeout never fires | A_ABORT_DEADLINE, CHK-TO (M20) |
| PADDR not 0 while idle | A_RST_OUTPUTS (M21) |

`SB_ONLY=1 scripts/mutate.sh` rebuilds every mutant with `+define+BR_SVA_MUTE` (assertions compiled silent; no run-time switch exists) and counts a kill only from a scoreboard `[CHK-*]` error (`results/evidence/mutation_sb_only.txt`): 16 / 21. The scoreboard independently kills every data-path, response, error-record, timeout and ordering mutant (M03-M16, M19, M20); M01, M02, M17, M18 and M21 are pin-level reset / READY-timing faults that are assertion-only by design (A_RST_OUTPUTS, A_RST_ASYNC, A_READY_PREASSERT, A_PARTIAL_READY) and are killed by those assertions in the full run.
