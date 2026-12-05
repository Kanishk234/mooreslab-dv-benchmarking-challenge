# BUG-002: The read up-sizer returns non-modifiable FIXED and WRAP read data from the wrong byte lanes

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-002]`).
**Severity:** high. Read data returned to ports 2, 3 and 4 is wrong from the second beat on, with RRESP = OKAY.
**Ports affected:** S2 (128-bit), S3 and S4 (256-bit).

## Specification
- MAS §9: the adapter keeps data *"byte-for-byte correct"*. *"Non-modifiable WRAP/FIXED and all INCR traffic are unaffected"* by the adapter's INCR-only merge limitation.
- MAS §8.2: FIXED (1–16 beats) and WRAP (2/4/8/16 beats) are supported.
- AXI A3.4.1: every beat of a FIXED burst reads the start address. A WRAP burst wraps at `(AxLEN+1) × 2^AxSIZE`.

## RTL location
`axi_adapter_rd.v`, state `STATE_DATA` (the non-split pass-through path):
```verilog
s_axi_rdata_int = m_axi_rdata >> (addr_reg[M_ADDR_BIT_OFFSET-1:S_ADDR_BIT_OFFSET] * S_DATA_WIDTH);   // line 370
...
addr_next = addr_reg + (1 << burst_size_reg);                                                       // line 375
```
`addr_reg` chooses which part of the 512-bit beat is returned to the narrow port. It always advances by one beat size, ignoring `m_axi_arburst_reg`.
- **FIXED:** the segment moves away from the start address after beat 0.
- **WRAP:** the segment does not wrap.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_stress_test 1 baseline     # TS-07; also nic_bp_test
```
The first failing read, `nic_stress_test` seed 1:
```
S3 EV_AR @943 id=0 addr=030005d0e0 len=13 size=5 burst=0 (FIXED) cache=c (non-modifiable)
M0 EV_AR @947 id=30 addr=030005d0e0 len=13 size=5 burst=0 cache=c
UVM_ERROR [CHK-RDATA] S3 RD id=0 addr=030005d0e0 len=13 size=5 B_FIXED cache=c -> M0: beat 1 byte 030005d0e0 (lane 0) = 98, expected 6c
```
- The target returns the 32 bytes at `0x…d0e0` on lanes 32–63 of every 512-bit beat, which is correct for FIXED.
- Beat 0 reaches S3 correctly.
- From beat 1 on, the adapter takes lanes 0–31, the lanes of `0x…d100`. Those carry no burst data, so S3 receives the wrong bytes.

## Expected vs actual
| | Expected (AXI A3.4.1, MAS §9) | Shipped RTL |
|---|---|---|
| FIXED read, beat N > 0 | bytes at the start address | bytes from the lanes of start + N × size |
| WRAP read, beats after the wrap point | bytes at the wrapped addresses | bytes from the lanes of the unwrapped addresses |
| RRESP | OKAY | OKAY (no indication) |

## Checks that catch it
- `CHK-RDATA` in the scoreboard: a byte-exact compare of every read beat against the reference memory.
- Coverage: `nic_burst_cg.x_port_burst` (FIXED and WRAP on ports 2/3/4) and `nic_width_cg`.

## Fix used for the reference model (`fixed_rtl`)
The same rule as BUG-001, on the read side:
```verilog
wire [ADDR_WIDTH-1:0] wrap_mask = ((({{ADDR_WIDTH-8{1'b0}}, m_axi_arlen_reg}) + 1) << burst_size_reg) - 1;
...
if (m_axi_arburst_reg == 2'b00) addr_next = addr_reg;                                    // FIXED
else if (m_axi_arburst_reg == 2'b10) addr_next = (addr_reg & ~wrap_mask) | ((addr_reg + (1 << burst_size_reg)) & wrap_mask);  // WRAP
else addr_next = addr_reg + (1 << burst_size_reg);                                       // INCR
```
The split path (`STATE_DATA_READ` / `STATE_DATA_SPLIT`) is unchanged, because MAS §9 limits it to INCR. With the fix, `nic_stress_test` and `nic_bp_test` pass.
