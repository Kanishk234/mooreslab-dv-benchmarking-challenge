# BUG-001: Write bursts reuse the destination address while earlier bursts await B

**Status:** confirmed in simulation (shipped RTL), fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-001]`), isolated by mutant M01.
**Severity:** high. Data is written to the wrong destination addresses, so the copy is corrupted.

## Specification
- Addendum §24.2 "Correct Address Advancement with Multiple Outstanding Write Bursts": *"When multiple write bursts are issued before earlier bursts return responses, the DMA must still advance its destination address correctly."*
- Addendum §22.1: *"Within a transfer, the engine can issue multiple outstanding bursts while maintaining correct destination/source address advancement."*
- MAS §7.1 / §6.4: the engine moves all requested bytes from source to destination.

## RTL location
`dma_axi_mm_engine.sv`
- line 419, write scheduler `WR_IDLE`: `aw_addr_q <= cur_dst;` gives the address of the next burst.
- line 193: `axi.AWADDR = aw_addr_q;`
- line 451: `cur_dst <= cur_dst + ((wrq_len[wrq_rptr] + 1) * BYTES);` advances `cur_dst` only when a **B response** is received.

The engine issues up to `OUTS_MAX` = 4 write bursts before their responses arrive. Every burst issued while an earlier one is still waiting for B therefore takes the same `cur_dst` value.
The AWLEN-tracking FIFO described in §24.2 moves the pointer by the right amount on each B. However, the address of each **new** AW does not include the bursts still in flight.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_smoke_test 1 baseline
```
TS-01 copies 64 bytes on channel 0 from 0x1000_0000 to 0x2000_0000. The AXI slave model returns B a random 0–6 cycles after WLAST.

## Expected vs actual
| | AW #1 | AW #2 | AW #3 |
|---|---|---|---|
| Expected (destination + bytes already issued) | 0x2000_0000 | 0x2000_0004 | … |
| Shipped RTL | 0x2000_0000 (len 0) | **0x2000_0000** (len 0) at cycle 30 | 0x2000_0008 (expected 0x2000_000C) |

First failing checks:
```
UVM_ERROR [CHK-AW-ADDR] AX_AW @30 id=0 addr=20000000 len=0 size=2 burst=1: expected AWADDR 20000004 (destination + bytes already issued) for ch0 len=64 ...
UVM_ERROR [CHK-WDATA]   W @31 data=142b096d strb=1111 last=1: byte 20000000 = 6d, source byte = fc ...
```
The second source word is written over the first destination word, and every later word lands one or more words too low. The destination copy is wrong (CHK-COPY).
On the shipped RTL, 10 of the 13 tests hit this first: every test that moves more than one burst while a B is outstanding.

## Fix used for the reference model (`fixed_rtl`)
Advance `cur_dst` by `(AWLEN+1)*BYTES` when the AW handshake completes, and stop advancing it on B. Each new burst then starts where the previous one ended.
With the fix, all 45 regression runs pass the address, data and copy checks. Mutant M01 restores the original line and is killed by `dma_smoke_test` (CHK-AW-ADDR).
