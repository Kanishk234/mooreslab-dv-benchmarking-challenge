# DUT bug reports: multi-channel DMA controller

Each `BUG-NNN_*.md` file is a separate report that gives the spec reference, the RTL location, the exact
reproduction command, and expected vs actual behaviour. `fixed_rtl/` holds a reference copy of the RTL.
Each fix in it is tagged `[FIX BUG-NNN]`, and the full regression passes on that copy. BUG-014 is the exception: it is documented and reproduced, not fixed (a fix needs a byte-rotating datapath), and its test runs outside the regression. `scripts/mutate.sh`
restores one defect at a time on top of the fixed copy (mutants M01..M30) to show which check catches it.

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
| BUG-010 | `dma_irq` is a one-cycle pulse and ignores pending IRQ_STATUS bits (mask set after a completion never interrupts) | XML IRQ_STATUS / IRQ_ENABLE_MASK, MAS §8.1, §11.3 | `dma.sv` `dma_irq = \|(w_irq_status_ro & mask)` (pulses, not `r_irq_pending_sticky`) | CHK-IRQ-LEVEL (TS-22) |
| BUG-011 | ERR_CODE is cleared when a new transfer starts, losing the last failure cause | XML ERR_CODE "Last error code captured", MAS §8.1 | `dma_channel.sv` `last_err_code <= 0` on every start event | CHK-ERRCODE (TS-22) |
| BUG-012 | SYNC_LATCH.LATCHED is set by software starts, not only external ones | XML SYNC_LATCH.LATCHED, MAS §11.2 | `dma_channel.sv` `sync_latched <= 1` on any start event | CHK-REG (TS-20, TS-22) |
| BUG-014 | Unaligned SOURCE / DESTINATION bytes are neither realigned nor strobed at their address (not fixed in `fixed_rtl`; reproduction: `dma_unaligned_test`, TS-24) | MAS §5.1, §7.2; AXI A3.4.3; testplan AMB-09 | `dma_axi_mm_engine.sv` ARADDR/AWADDR offsets passed through, WSTRB from lane 0, data unshifted | A_W_STRB_UNALIGNED, CHK-WR-RANGE, CHK-WDATA, CHK-COPY, CHK-COMPLETE |

**Withdrawn: BUG-013 of the previous revision** ("LENGTH_BYTES is clamped to 1 MiB on write"). The register XML describes LENGTH_BYTES as "Transfer length in bytes. Writes above 1048576 are saturated to the RTL max block size.", so the saturating write in `dma_apb_regs.sv` is the specified behaviour, not a defect. The report quoted only the field's `read-write` access and missed that register description. REQ-REG-03, the predictor and `fixed_rtl` now follow the XML, and mutant M06 removes the saturation instead of restoring it.

## Hypotheses (not reported as bugs)

H-02, H-03 and H-04 of the previous revision were re-examined against the register XML text and are now confirmed as BUG-010, BUG-011 and BUG-012.

These came out of a full RTL read against the MAS. The spec text does not settle any of them, so none is
claimed as a bug. Each one has a testplan ambiguity entry and an override switch, so if the spec owner rules
the other way, the check can be tightened without rework.

| ID | Observation | Why it is not a confirmed bug | Testplan link |
|---|---|---|---|
| H-01 | Streaming throughput is about 88 % of one beat per cycle on both W and R: no idle cycle inside a burst and no RREADY stall, but 2 idle cycles at each 16-beat burst boundary on a full-rate slave (TS-14 measurement). | MAS §12.1 says one beat per cycle "is attainable ... under appropriate parameter selections", which is not a requirement on the default parameters, and it does not require the next burst's address before the current burst ends. CHK-THROUGHPUT enforces the spec-derived parts exactly (0 idle inside bursts, 0 RREADY stalls) and allows 2 idle cycles per boundary (address handshake + burst switch). | TS-14, REQ-PERF-01 |
| H-05 | `dma_channel.sv` hard-codes `AXI_BYTES = 4` for the packet-mode length. With `AXI_DATA_W = 64`, a packet is half a bus word. | The default 32-bit configuration is unaffected, and the packet-mode length itself is ambiguous. The 64-bit configuration is waived (W-01). | AMB-03, W-01 |
| H-06 | With an unaligned SOURCE, each later burst keeps the misaligned start address, so beats after the first of each INCR burst re-read aligned words. | Unaligned addresses are legal under AMB-09 (no alignment requirement in the MAS). The regression stimulus is word-aligned; TS-24 (`dma_unaligned_test`) drives every source × destination byte offset, observed by C_AR_UNALIGNED / C_AW_UNALIGNED and checked by A_W_STRB_UNALIGNED and the scoreboard; the confirmed failure is BUG-014. | AMB-09 |
