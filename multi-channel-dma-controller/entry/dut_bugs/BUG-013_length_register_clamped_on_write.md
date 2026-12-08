# BUG-013: LENGTH_BYTES is clamped to 1 MiB when written, so it does not read back the programmed value

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M06: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-013]`).
**Severity:** low to medium. A write-then-read-back register test fails for any value above 0x0010_0000. Software that reads LENGTH_BYTES back, for example to compute the residual after a capped block transfer or to save and restore channel context, gets a different number from the one it wrote. The cap also applies regardless of MODE, although the MAS ties it to block mode.

## Specification
- Register XML, LENGTH_BYTES.LEN: a 32-bit `read-write` field (bits 31:0, reset 0) with no write constraint or modified-write behaviour. A read-write field reads back the value written.
- MAS §11.2, LENGTH_BYTES: *"Transfer length in bytes (subject to optional block cap)"*. MAS §6.1: *"Modes: block length capping (implementation-defined maximum)"*. MAS §15: *"MAX_BLOCK_BYTES — Optional cap for block-mode transfers."*

The cap limits the length of a block-mode transfer. It is not a property of the register contents (REQ-REG-03). The channel already applies the cap when it builds the descriptor (`dma_channel.sv`, `capped_len`).

## RTL location
`dma_apb_regs.sv`:
```verilog
8'h04: r_len_bytes[ch] <= (apb.Pwdata > MAX_BLOCK_BYTES) ? MAX_BLOCK_BYTES : apb.Pwdata;
```
The written value is saturated before it is stored, so LENGTH_BYTES reads back 0x0010_0000 for every write above 1 MiB. The transfer itself is capped a second time in `dma_channel.sv`.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh               # M06 killed (CHK-REG)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_reg_test 1 baseline        # TS-02 register read-back
bash scripts/run.sh dma_status_test 1 baseline     # TS-22, step (d)
```
Stimulus:
- **TS-02:** write-then-read of every R/W field with random values, walking ones and all ones.
- **TS-22 step (d):** LENGTH_BYTES is written with 0x0010_0001, 0x0020_0000, 0x8000_0000, 0xFFFF_FFFF, 0x0010_0000 and 64, and each value is read back.

First failure on the shipped RTL (seed 1, TS-02):
```
[CHK-REG] read 004 = 00100000, expected ffffffff (checked bits ffffffff)
```

## Expected vs actual
| | Expected (REQ-REG-03) | Shipped RTL |
|---|---|---|
| LENGTH_BYTES read after writing 0xFFFF_FFFF | 0xFFFF_FFFF | 0x0010_0000 |
| Block transfer length with LENGTH_BYTES > 1 MiB | 1 MiB (capped transfer) | 1 MiB |
| LENGTH_BYTES ≤ 1 MiB | as written | as written |

## Checks that catch it
- `CHK-REG`: every LENGTH_BYTES read is compared with the last value written. The predicted transfer length is still `min(LENGTH_BYTES, 1 MiB)` in block mode (`eff_len`, checked by CHK-COPY and CHK-RD-ADDR in TS-15 `dma_max_test`).
- Coverage: `reg_cg` length bins (`len_saturating`).

## Fix used for the reference model (`fixed_rtl`)
Store the value as written. The block cap stays where the MAS places it, on the transfer:
```verilog
8'h04: r_len_bytes[ch] <= apb.Pwdata;   // [FIX BUG-013]
```
The full regression passes on `fixed_rtl`.
