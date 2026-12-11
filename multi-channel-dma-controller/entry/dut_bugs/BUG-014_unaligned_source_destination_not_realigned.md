# BUG-014: Unaligned SOURCE / DESTINATION bytes are neither realigned nor strobed at their address

**Status:** confirmed in simulation on `dut_bugs/fixed_rtl` (BUG-001..012 fixed). The same engine code is in the shipped RTL (`sample/rtl/dma_axi_mm_engine.sv`). Not fixed in `fixed_rtl`, because a fix needs a byte-rotating datapath between the read and write sides. `dma_unaligned_test` (TS-24) is therefore kept out of `tests/directed.list` and run as this bug's reproduction.
**Severity:** high if unaligned buffers are in scope (see AMB-09). The transfer writes bytes before DESTINATION, leaves destination bytes unwritten, and stores source bytes in the wrong lanes. DONE is still reported.

## Specification
- MAS §5.1: *"Address/length/size fields comply with AXI4 incrementing bursts; data strobe semantics follow AXI4 rules."*
- MAS §7.2: *"Length fields measured in bytes; write strobes follow AXI4 byte-lane semantics."*
- MAS §6.1 / §11: SOURCE and DESTINATION are 32-bit byte addresses. No section requires them to be word aligned (testplan AMB-09 records this resolution).
- AXI4 A3.4.3: for an unaligned start address, the strobes of the first beat must not enable lanes below the address. A3.4.1: later beats are aligned.

A transfer therefore moves byte SOURCE + i to DESTINATION + i for i in [0, LENGTH). Only those destination bytes may change.

## RTL location
`dma_axi_mm_engine.sv`:
- `axi.ARADDR = cur_src;` and `axi.AWADDR = aw_addr_q;` pass the byte offset through. Read beats go into the data FIFO, and from there to WDATA, unshifted.
- `axi.WSTRB` comes from the remaining byte count starting at lane 0 (`{BYTES{1'b1}}` in the shipped RTL, BUG-004). AWADDR[1:0] is never used.
- The beat count `(len + BYTES - 1) / BYTES` ignores the offset, so a transfer whose bytes span one more word than LENGTH / 4 loses its tail.

## Reproduction
```bash
bash scripts/build.sh dut_bugs/fixed_rtl fixed     # or ../sample/rtl baseline
bash scripts/run.sh dma_unaligned_test 1 fixed     # TS-24: 4 source x 4 destination offsets x lengths 1/3/5/8/63
```
The random test can draw byte offsets too: `bash scripts/run.sh dma_random_test 1 fixed +DMA_UNALIGNED`.

## Expected vs actual (seed 1, fixed RTL)
| Transfer | Expected | Actual |
|---|---|---|
| ch5, SOURCE 0x1050_0500, DESTINATION 0x2050_0501, LENGTH 1 | one byte written at 0x2050_0501 (WSTRB 0010) | WSTRB 0001: byte **0x2050_0500** (before the destination) written, 0x2050_0501 unchanged (CHK-WR-RANGE, CHK-COPY, CHK-COMPLETE "0 bytes written, expected 1") |
| ch6, SOURCE 0x1060_0600, DESTINATION 0x2060_0601, LENGTH 3 | bytes 0x2060_0601..603 = source bytes 0..2 (WSTRB 1110) | WSTRB 0111: 0x2060_0600 overwritten, 0x2060_0601 = 0x66 where the source byte is 0x3e (CHK-WR-RANGE, CHK-WDATA) |
| first beat of any burst at AWADDR offset 3 | WSTRB lanes 0..2 clear | WSTRB 1111 (A_W_STRB_UNALIGNED) |

The run ends with `TEST FAILED`. There are 156 A_W_STRB_UNALIGNED failures and 237 CHK-WDATA, 108 CHK-WR-RANGE and 60 CHK-COMPLETE errors (the UVM report caps the printed count). The errors name 75 distinct transfers: every one of the 80 whose source or destination is unaligned. The 5 aligned-to-aligned transfers of the sweep raise none.

## Checks that catch it
A_W_STRB_UNALIGNED (`sva/dma_sva.sv`), plus CHK-WR-RANGE, CHK-WDATA, CHK-COPY and CHK-COMPLETE (`tb/dma_scoreboard.sv`). The read side is judged by CHK-RD-RANGE, which allows the words spanned by [SOURCE, SOURCE + LENGTH).

## If unaligned buffers are ruled out of scope
If the MAS owner answers query Q-02 with "word-aligned only", this is a documentation gap instead: the MAS would have to state the restriction, and the configuration check (MAS §6.1 error policy) should reject unaligned SOURCE / DESTINATION. TS-24 then becomes a negative test that expects that error.
