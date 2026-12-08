# BUG-002: The read up-sizer returns non-modifiable FIXED read data from the wrong byte lanes

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M11: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-002]`).
**Severity:** high. Read data returned to ports 2, 3 and 4 is wrong from the first beat that leaves the start segment, with RRESP = OKAY.
**Ports affected:** S2 (128-bit), S3 and S4 (256-bit).
**Related:** BUG-008 is the WRAP counterpart on the read side; BUG-001 is the same defect on the write side.

## Specification
- MAS §9: the adapter keeps data *"byte-for-byte correct"*. *"Non-modifiable WRAP/FIXED and all INCR traffic are unaffected"* by the adapter's INCR-only split/merge limitation.
- MAS §8.2: FIXED bursts of 1–16 beats are supported.
- AXI A3.4.1: every beat of a FIXED burst reads the start address.

## RTL location
`axi_adapter_rd.v`, state `STATE_DATA` (the non-split pass-through path):
```verilog
s_axi_rdata_int = m_axi_rdata >> (addr_reg[M_ADDR_BIT_OFFSET-1:S_ADDR_BIT_OFFSET] * S_DATA_WIDTH);   // line 370
...
addr_next = addr_reg + (1 << burst_size_reg);                                                       // line 375
```
`addr_reg` chooses which segment of the 512-bit beat is returned to the narrow port. For FIXED it must stay on the start address, but it advances by one beat size, ignoring `m_axi_arburst_reg`.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh M11           # KILLED by nic_burst_test: CHK-RDATA (201)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_stress_test 1 baseline     # TS-07; also nic_burst_test, nic_bp_test
```
First failure on the shipped RTL (`nic_stress_test`, seed 1):
```
S3 EV_AR @943 id=0 addr=030005d0e0 len=13 size=5 burst=0 (FIXED) cache=c (non-modifiable)
M0 EV_AR @947 id=30 addr=030005d0e0 len=13 size=5 burst=0 cache=c
UVM_ERROR [CHK-RDATA] S3 RD id=0 addr=030005d0e0 len=13 size=5 B_FIXED cache=c -> M0: beat 1 byte 030005d0e0 (lane 0) = 98, expected 6c
```
The target returns the 32 bytes at `0x…d0e0` on lanes 32–63 of every beat, which is correct for FIXED. Beat 0 reaches S3 correctly. From beat 1 on, the adapter takes lanes 0–31 (the lanes of `0x…d100`), which carry no burst data.

First failure under M11 (`nic_burst_test`, seed 1): a 16-beat 2-byte FIXED read from S2:
```
UVM_ERROR ... [CHK-RDATA] S2 RD id=c addr=8200114000 len=15 size=1 B_FIXED cache=d -> M2: beat 8 byte 8200114000 (lane 0) = fb, expected 2b
```
Beats 0–7 stay inside the first 16-byte segment. Beat 8 selects the next segment.

## Expected vs actual
| | Expected (AXI A3.4.1, MAS §9) | Shipped RTL |
|---|---|---|
| FIXED read, beat N > 0 | bytes at the start address | bytes from the segment of start + N × size |
| RRESP | OKAY | OKAY (no indication) |

## Checks that catch it
- `CHK-RDATA` in the scoreboard: a byte-exact compare of every read beat against the reference memory.
- Coverage: `nic_burst_cg.x_port_burst` (FIXED × ports 2/3/4) and `nic_width_cg`.

## Fix used for the reference model (`fixed_rtl`)
```verilog
if (m_axi_arburst_reg == 2'b00) addr_next = addr_reg;    // [FIX BUG-002] FIXED keeps the start address
```
The split path (`STATE_DATA_READ` / `STATE_DATA_SPLIT`) is unchanged, because MAS §9 limits it to INCR. The full regression passes on `fixed_rtl`.
