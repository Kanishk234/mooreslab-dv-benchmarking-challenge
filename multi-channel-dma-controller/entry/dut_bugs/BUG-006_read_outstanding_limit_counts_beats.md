# BUG-006: The read path limits outstanding beats, not outstanding transactions

**Status:** confirmed in simulation on the shipped RTL (Verilator 5.049): TS-18 `dma_outs_test` seed 1 fails CHK-OUTS three times (one per channel tested) and ends TEST FAILED; the same test passes on `dut_bugs/fixed_rtl`. Mutant M24, which restores only this defect on the fixed RTL, is killed by CHK-OUTS (GitHub Actions run 47903067260). Found by RTL inspection against MAS §15; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-006]`).
**Severity:** medium. The DMA can have five or more read bursts in flight although the configured limit is four. An interconnect or slave sized for MAX_OUTSTANDING_TXNS can stall or drop the excess requests.

## Specification
- MAS §15: `MAX_OUTSTANDING_TXNS` is the *"Limit on concurrently outstanding transactions"*.
- MAS §9.1, stage 2: the read schedule runs *"respecting buffer/outstanding limits"*. MAS §6.4: the read path *"Issues read bursts while respecting outstanding transaction limits and buffer headroom"*.

The limit and the buffer headroom are listed separately. A transaction is one AR handshake; it remains outstanding until its last R beat (RLAST) is accepted. With the default `OUTS_MAX = 4`, a fifth AR must wait until one of the four earlier read bursts has returned all its beats.

## RTL location
`sample/rtl/dma_axi_mm_engine.sv`:
- line 6: `parameter int OUTS_MAX = 4`;
- line 333: `if (rd_out_beats < (OUTS_MAX*BURST_MAX))`. The only transaction gate is a beat count (64 beats). Together with the headroom test at line 150, it limits beats in flight, not bursts. No read-burst counter exists. The write path, by contrast, does count bursts (`wr_out_bursts < OUTS_MAX`).

## When it happens
Read bursts are shorter than 16 beats at a 4 KB split (MAS §17.2) and at the tail of a transfer. Example: the source is 16 bytes below a 4 KB page, LENGTH = 240, read data is slow and ARREADY is high. The bursts are 4 beats (up to the page), then 16, 16 and 16 (52 beats outstanding), then the 8-beat tail. 8 ≤ 64 − 52, so the engine issues a fifth AR while four are outstanding.

## Reproduce
```
bash scripts/build.sh ../sample/rtl shipped
bash scripts/run.sh dma_outs_test 1 shipped          # fails: CHK-OUTS "read transaction 5 issued while 4 are outstanding"
bash scripts/build.sh dut_bugs/fixed_rtl fixed && bash scripts/run.sh dma_outs_test 1 fixed   # passes
MUTANTS=M24 bash scripts/mutate.sh                   # the fix removed again: killed by dma_outs_test (CHK-OUTS)
```
Stimulus (TS-18): source at page offset 0xFFC, 0xFF0 or 0xFC4 (first burst 1, 4 or 15 beats); lengths leave a short tail; slave inserts up to 8 idle cycles before each R beat (`r_gap_max = 8`), `ready_pct = 100`.

## Expected vs actual
| | Expected (MAS §15) | Shipped RTL |
|---|---|---|
| ARs outstanding at most | 4 | 5 (bursts 4+16+16+16 then the 8-beat tail) |

Seed 1 on the shipped RTL (first three errors of the run, which ends `TEST FAILED (uvm errors=254, sva failures=0)`):

```
[CHK-OUTS] AX_AR @379  id=1 addr=101010c0 len=7  ...: read transaction 5 issued while 4 are outstanding (limit MAX_OUTSTANDING_TXNS = 4)
[CHK-OUTS] AX_AR @744  id=2 addr=102010c0 len=11 ...: read transaction 5 issued while 4 are outstanding (limit MAX_OUTSTANDING_TXNS = 4)
[CHK-OUTS] AX_AR @1089 id=3 addr=103010c0 len=10 ...: read transaction 5 issued while 4 are outstanding (limit MAX_OUTSTANDING_TXNS = 4)
```
The fifth AR is the short tail burst. It is issued because the RTL's limit counts outstanding read beats (4+16+16+16 = 52 is below its beat budget), not outstanding read transactions.

## Suggested fix
Count read transactions: increment on the AR handshake, decrement on `RVALID && RREADY && RLAST`, and add `rd_out_bursts < OUTS_MAX` to the read-issue condition. `dut_bugs/fixed_rtl/dma_axi_mm_engine.sv` does this (`[FIX BUG-006]`).
