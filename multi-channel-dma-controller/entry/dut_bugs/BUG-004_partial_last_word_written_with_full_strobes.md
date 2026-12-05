# BUG-004: The last partial word is written with all byte strobes set

**Status:** confirmed in simulation (shipped RTL), fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-004]`), isolated by mutant M04.
**Severity:** high. A transfer whose length is not a multiple of 4 overwrites up to 3 bytes past the end of the destination buffer.

## Specification
- MAS §7.2: *"Length fields measured in bytes; write strobes follow AXI4 byte-lane semantics."*
- MAS §5.1: *"data strobe semantics follow AXI4 rules."*
- MAS §6.4 / §7.1: a transfer moves the requested bytes.

LENGTH_BYTES is a byte count, so exactly LENGTH_BYTES destination bytes may change. Under AXI4 byte-lane semantics, bytes past the end of the buffer must have WSTRB = 0.

## RTL location
`dma_axi_mm_engine.sv:201`: `axi.WSTRB = {BYTES{1'b1}};`. Every write beat enables all 4 byte lanes. The engine never tracks how many bytes remain, so the final beat of a 1-, 2- or 3-byte tail writes the whole word.
(The read side rounds up to whole words, which is harmless and allowed. Only the write strobes matter.)

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_len_test 1 baseline
```
TS-03 starts with a 1-byte transfer: channel 0, source 0x1000_0094, destination 0x2000_001C, LENGTH_BYTES = 1.

## Expected vs actual
| | Expected | Shipped RTL |
|---|---|---|
| WSTRB of the single beat to 0x2000_001C | 0001 | **1111** |
| Destination bytes changed | 0x2000_001C only | 0x2000_001C – 0x2000_001F |

```
UVM_ERROR [CHK-WR-RANGE] W @28 data=096d9c38 strb=1111 last=1: byte 2000001d is outside the destination [2000001c, 2000001d) of ch0 len=1 ...
UVM_ERROR [CHK-WR-RANGE] ... byte 2000001e is outside ...
UVM_ERROR [CHK-WR-RANGE] ... byte 2000001f is outside ...
```
Every length in TS-03 that is not a multiple of 4 (1, 2, 3, 5, 6, 7, 63, 65, 66, 67, 1028 + …) shows the same fault on its last beat.

## Fix used for the reference model (`fixed_rtl`)
Track the bytes remaining to be written (`wr_bytes_rem`, loaded with the descriptor length and reduced by 4 per W beat). Drive `WSTRB = (1 << wr_bytes_rem) - 1` when fewer than 4 bytes remain.
With the fix, CHK-WR-RANGE is clean across all regression runs. Mutant M04 restores the original line and is killed by `dma_len_test` (CHK-WR-RANGE).
