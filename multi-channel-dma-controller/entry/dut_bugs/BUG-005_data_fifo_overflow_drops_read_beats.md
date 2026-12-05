# BUG-005: The data buffer overflows and silently drops read beats

**Status:** confirmed in simulation. It is found by seeded random regression on the reference-fixed RTL, has a deterministic directed reproducer (TS-13), and is isolated by mutant M18. It is fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-005]`).
**Severity:** high. Under write-side back-pressure, read data accepted from AXI is lost. Every later destination word is shifted, so the copy is corrupted and no error is reported.

## Specification
- MAS §7.3: *"Watermarks/occupancy are used to throttle issuance of new read bursts to avoid buffer overflow and to prevent write underrun."*
- MAS §9.3: *"Buffer headroom checks avoid read-induced overflow."*
- MAS §6.4: the read path issues bursts *"respecting outstanding transaction limits and buffer headroom"*.
- MAS §7.1: the destination receives the source bytes.

Every R beat the DMA accepts (RVALID && RREADY) must be stored and written out exactly once.

## RTL location
`dma_axi_mm_engine.sv`
- lines 358–361 (read scheduler): an accepted beat is **registered** before it enters the FIFO: `fifo_wdata <= axi.RDATA; fifo_wr <= 1'b1;`. It reaches `u_fifo` one cycle after the handshake.
- line 204: `axi.RREADY = ~fifo_full;`. Back-pressure looks only at the FIFO's current count and ignores the beat held in `fifo_wdata`.
- line 150: `rd_next_headroom = FIFO_D - fifo_count - rd_out_beats;`. `rd_out_beats` drops at the R handshake, but `fifo_count` rises a cycle later, so the headroom is over-estimated by one beat during that cycle.
- `dma_fifo.sv:23`: `if (wr_en && !full)`. A write to a full FIFO is discarded with no indication.

Sequence when the FIFO holds `FIFO_D-1` = 63 words and a beat is in the write register:
1. Count = 63, so `full` = 0 and RREADY = 1. A new beat is accepted.
2. The registered beat is written; count = 64 and `full` = 1.
3. The new beat's write arrives while `full` = 1 and is dropped.

The read-headroom error lets the engine issue reads that rely on this path.

## Reproduction
```bash
# mutant M18 = fixed_rtl with the two [FIX BUG-005] lines restored to the shipped code:
MUTANTS="M18" bash scripts/mutate.sh
# seeded random runs that first exposed it (reference RTL with BUG-001..004 fixed, before the BUG-005 fix):
bash scripts/run.sh dma_random_test 3 <tag>
bash scripts/run.sh dma_random_test 5 <tag>
# directed reproducer:
bash scripts/run.sh dma_fifo_test 1 <tag>
```
TS-13 (`dma_fifo_test`) runs six long transfers with these slave settings:
- reads at full rate: READY 100 %, no R gaps;
- write side throttled: WREADY 15 %, B latency 4–16 cycles.

With these settings the 64-word data FIFO fills.

## Expected vs actual
| | Expected | RTL without the fix |
|---|---|---|
| R beat accepted while the FIFO is almost full | stored and written out | **dropped** (FIFO write while `full`) |
| Destination data | equal to source | one word missing: later words shift down one word (CHK-WDATA), or, if the dropped beat is the last, DONE is reported with the final word never written (CHK-COMPLETE, CHK-COPY) |
| CHANNEL_STATUS | DONE | DONE (no error reported) |

`dma_random_test` seed 3 (ch7, 2965 bytes, src 0x1070_0290, dst 0x2070_0658):
```
PROBE FIFO_OVERFLOW at 30465 ns (write dropped)      <- temporary probe on the FIFO, not part of the entry
UVM_ERROR [CHK-WDATA] W @3131 data=2a6af912 strb=1111 last=0: byte 2070108c = 12, source byte = c6 ...
```
Destination offset 0xA34 receives the source word from offset 0xA38: one word went missing. Seed 5 (ch1, 1728 bytes) shows the same pattern, with three dropped writes before its first CHK-WDATA. On the shipped RTL, BUG-001 is hit first in the same tests.

## Fix used for the reference model (`fixed_rtl`)
Count the beat held in the FIFO write register in both places:
```systemverilog
axi.RREADY  = ((32'(fifo_count) + 32'(fifo_wr)) < FIFO_D);                 // [FIX BUG-005]
assign rd_next_headroom = FIFO_D - fifo_count - 32'(fifo_wr) - rd_out_beats;  // [FIX BUG-005]
```
With the fix, `dma_fifo_test` and the seeded random tests pass. Mutant M18 restores the original two lines and is killed by `dma_fifo_test` seed 1: the 777-byte transfer on ch4 completes with DONE after 776 bytes (CHK-COMPLETE "776 bytes written, expected 777", then CHK-COPY for the missing last byte).
