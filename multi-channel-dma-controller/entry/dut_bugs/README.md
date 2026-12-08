# DUT bug reports: multi-channel DMA controller

Each `BUG-NNN_*.md` file is a separate report that gives the spec reference, the RTL location, the exact
reproduction command, and expected vs actual behaviour. `fixed_rtl/` holds a reference copy of the RTL.
Each fix in it is tagged `[FIX BUG-NNN]`, and the full regression passes on that copy. `scripts/mutate.sh`
restores one defect at a time on top of the fixed copy (mutants M01..M27) to show which check catches it.

## Confirmed bugs

| ID | Title | Spec | RTL | Caught by |
|---|---|---|---|---|
| BUG-001 | Write bursts reuse the destination address while earlier bursts await B | MAS §6.4, addendum §24.2 | `dma_axi_mm_engine.sv` `aw_addr_q <= cur_dst` / `cur_dst` advanced only on B | CHK-AW-ADDR, CHK-COPY |
| BUG-002 | Reset is asynchronous; the MAS requires a synchronous reset | MAS §5.3, §10 | every `always_ff @(posedge clk or negedge rstn)` | A_W_HOLD, CHK-REG, CHK-DRAIN (`dma_glitch_test`) |
| BUG-003 | A zero-length start reports ERROR and then also DONE | MAS §6.1 error policy | `dma.sv` pushes the descriptor; engine completes it | CHK-IRQ, CHK-REG |
| BUG-004 | The last partial word is written with all byte strobes set | MAS §5.1, §7.2 | `dma_axi_mm_engine.sv` `WSTRB = {BYTES{1'b1}}` | CHK-WR-RANGE |
| BUG-005 | The data buffer overflows and silently drops read beats | MAS §6.4, §7.3, §9.3 | `rd_next_headroom` ignores the beat in the `fifo_wr` pipeline register | A_BUF_NO_OVERFLOW, CHK-COPY |
| BUG-006 | The read path limits outstanding beats, not outstanding transactions | MAS §15 MAX_OUTSTANDING_TXNS | `rd_out_beats < OUTS_MAX*BURST_MAX` | CHK-OUTS, A_OUTS_RD |
| BUG-007 | The round-robin pointer advances by one, not past the channel just served | MAS §6.3, §14 | `dma_rr_arbiter.sv` `rr_ptr <= rr_ptr + 1` | A_ARB_RR_ORDER |
| BUG-008 | CHANNEL_STATUS.BUSY clears while a re-triggered transfer is still running | XML BUSY "1 = channel active" | `dma_channel.sv` `busy <= 0` on any completion | CHK-REG (BUSY) |
| BUG-009 | The external start input is level-sensitive | MAS §6.1, XML "external start event" | `dma_channel.sv` `sync_event = sync_en ? ext_sync : 0` | CHK-AXI-UNEXPECTED, CHK-IRQ (TS-08) |

## Hypotheses (not reported as bugs)

These came out of a full RTL read against the MAS. The spec text does not settle any of them, so none is
claimed as a bug. Each one has a testplan ambiguity entry and an override switch, so if the spec owner rules
the other way, the check can be tightened without rework.

| ID | Observation | Why it is not a confirmed bug | Testplan link |
|---|---|---|---|
| H-01 | Streaming throughput is about 88 % of one W beat per cycle: about 2 idle cycles per 16-beat burst on a full-rate slave (TS-14 measurement). | MAS §12.1 says one beat per cycle "is attainable ... under appropriate parameter selections", which is not a requirement on the default parameters. CHK-THROUGHPUT enforces an 85 % floor. | TS-14, REQ-PERF-01 |
| H-02 | `dma_irq` is driven from the one-cycle DONE/ERROR pulses (`w_done \| w_error`), not from the sticky IRQ_STATUS register. A channel whose mask bit is set after its completion shows IRQ_STATUS = 1 with MASK = 1 while `dma_irq` stays 0. | MAS §8.1 describes the global interrupt as an OR of per-channel *events* masked by enables, which the pulse satisfies. §11.3 (IRQ_STATUS as the aggregated OR, MASK controlling contribution) also fits a level that follows IRQ_STATUS. Found by RTL inspection (`dma.sv`, `assign dma_irq`), not simulated. | AMB-05, AMB-02 |
| H-03 | ERR_CODE is cleared to 0 when the channel accepts a new start, so after a later clean transfer it no longer shows the last failure cause. | XML: "Last error code captured by the channel" and MAS §8.1 "last failure cause" could mean either "since the last start" or "since reset". The predictor follows the first reading (`code_nz` cleared in `on_start`). | AMB-01 |
| H-04 | SYNC_LATCH also reads 1 after a software start (the RTL sets it for any start event). | The XML defines LATCHED as "an external sync start was latched", but the same register also accepts the software-start pulse, so whether a software start may set it is unclear. Checked only for the documented window. | AMB-11 |
| H-05 | `dma_channel.sv` hard-codes `AXI_BYTES = 4` for the packet-mode length. With `AXI_DATA_W = 64`, a packet is half a bus word. | The default 32-bit configuration is unaffected, and the packet-mode length itself is ambiguous. The 64-bit configuration is waived (W-01). | AMB-03, W-01 |
| H-06 | With an unaligned SOURCE, each later burst keeps the misaligned start address, so beats after the first of each INCR burst re-read aligned words. | Unaligned addresses are not specified (AMB-09, query Q-02 open). Stimulus is word-aligned, and A_AR_ALIGNED / A_AW_ALIGNED flag any unaligned address. | AMB-09 |
