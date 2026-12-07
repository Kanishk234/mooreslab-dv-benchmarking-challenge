# DMA bug hunt (working notes, not part of the entry)

Platform v1 result: 4 / 7 known bugs matched (BUG-001, 003, 004, 005). BUG-002 (async reset) in review.
BUG-006 (outstanding limit counts beats) is new since v1, unscored. At least 2 more to find.

## Candidates from RTL review against MAS / register XML (2026-12-07)

| # | Area | RTL | Spec | Status |
|---|---|---|---|---|
| H1 | Arbiter rotation | `dma_rr_arbiter.sv`: `rr_ptr <= rr_ptr + 1` on accept; `grant_idx` computed but unused | MAS §6.3 "fair service", "priority rotates only when a request is accepted"; §14 "bounded wait". True RR moves the pointer past the winner. With +1, a channel just past the pointer wins repeatedly while a lower one waits | Hypothesis. Only visible when channels wait in arbitration, i.e. descriptor queue full (depth 8) -> need re-triggers to fill the queue |
| H2 | Re-trigger while busy | `dma_channel.sv`: `enable && sync_event` sets pending and overwrites eff_* even while busy; the first transfer's xfer_done clears busy while the second is queued / running | Register XML BUSY "1 = channel active"; MAS §9.3 per-channel program order | Hypothesis; v1 rater flagged "busy-channel re-trigger not planned" |
| H3 | SYNC_LATCH on software start | `sync_latched <= 1` for any sync_event incl. sw_start_pulse | XML SYNC_LATCH "Read 1 when an external start event was latched" | Hypothesis |
| H4 | Global IRQ is a pulse | `dma_irq = |((done|error) & mask)` from one-cycle pulses, IRQ_STATUS is sticky | MAS §8.1 "global interrupt can be an OR of per-channel events masked"; XML IRQ_STATUS sticky pending | Weak (pulse may be intended) |
| H5 | Error data written | read beat with RRESP error still pushed into FIFO and written to destination | MAS §8.3 "drains in-flight transactions before reporting completion with error" | Weak |
| H6 | Same-cycle accept + done | `grant&&xfer_accept` then `xfer_done` in the same cycle: busy ends 0 although a new transfer was accepted | XML BUSY | Edge of H2 |

Plan: directed tests for H1 (fill queue by re-triggering, check exact rotation), H2/H6 (BUSY while a re-triggered descriptor runs), H3 (SYNC_LATCH after SW start); run shipped vs fixed; write up only what reproduces and is spec-backed.
