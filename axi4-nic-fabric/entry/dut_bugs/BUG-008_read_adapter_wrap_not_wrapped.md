# BUG-008: The read up-sizer does not wrap a non-modifiable WRAP read at its window boundary

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M12: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-008]`).
**Severity:** high. A critical-word-first cache-line read through ports 2/3/4 returns the wrong bytes for every beat after the wrap point, with RRESP = OKAY.
**Ports affected:** S2 (128-bit), S3 and S4 (256-bit).
**Related:** BUG-002 is the FIXED counterpart (same statement, different burst type and fix condition); BUG-007 is the same defect on the write side.

## Specification
- MAS §9: *"byte-for-byte correct"*; *"Non-modifiable WRAP/FIXED and all INCR traffic are unaffected."*
- MAS §8.2 and §12.2: WRAP bursts of 2, 4, 8 and 16 beats are supported on every port.
- AXI A3.4.1: a WRAP burst wraps at the lower boundary of its aligned `(AxLEN+1) × 2^AxSIZE` window.

## RTL location
`axi_adapter_rd.v`, state `STATE_DATA`, line 375:
```verilog
addr_next = addr_reg + (1 << burst_size_reg);
```
The lane-select address increments linearly, with no wrap. The target receives the correct WRAP AR and returns the wrapped data on the lanes of the wrapped addresses. After the wrap point, the adapter extracts the segment of the unwrapped address instead. The defect shows whenever the wrap window is smaller than the 64-byte fabric width (at 64 bytes and above, `addr mod 64` wraps by itself).

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh M12           # KILLED by nic_burst_test: CHK-RDATA (160)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_burst_test 1 baseline      # TS-03
```
First failure under M12 (`nic_burst_test`, seed 1): a 16-beat 1-byte WRAP read from S2, starting at `0x82_0010_8008`, in the window `0x…8000–0x…800F`:
```
UVM_ERROR ... [CHK-RDATA] S2 RD id=8 addr=8200108008 len=15 size=0 B_WRAP cache=4 -> M2: beat 8 byte 8200108000 (lane 0) = 47, expected 97
UVM_ERROR ... [CHK-RDATA] S2 RD id=8 addr=8200108008 len=15 size=0 B_WRAP cache=4 -> M2: beat 9 byte 8200108001 (lane 1) = b1, expected ce
```
Beats 0–7 (`0x…8008–0x…800F`) are correct. Beat 8 wraps to `0x…8000`, but the adapter returns the byte from the segment of `0x…8010`.

## Expected vs actual
| | Expected (AXI A3.4.1, MAS §9) | Shipped RTL |
|---|---|---|
| Beat after the wrap point | byte at the wrapped address | byte from the unwrapped address's segment |
| RRESP | OKAY | OKAY |

## Checks that catch it
- `CHK-RDATA`: byte-exact compare against the reference memory.
- Coverage: `nic_burst_cg.x_port_burst` (WRAP × ports 2/3/4, every length).

## Fix used for the reference model (`fixed_rtl`)
```verilog
wire [ADDR_WIDTH-1:0] wrap_mask = ((({{ADDR_WIDTH-8{1'b0}}, m_axi_arlen_reg}) + 1) << burst_size_reg) - 1;   // [FIX BUG-008]
...
else if (m_axi_arburst_reg == 2'b10)
    addr_next = (addr_reg & ~wrap_mask) | ((addr_reg + (1 << burst_size_reg)) & wrap_mask);   // [FIX BUG-008]
```
The full regression passes on `fixed_rtl`.
