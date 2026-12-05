# BUG-001: The write up-sizer puts non-modifiable WRAP and FIXED write beats on the wrong byte lanes

**Status:** confirmed in simulation; fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-001]`).
**Severity:** high. Write data from ports 2, 3 and 4 lands at the wrong address, with no error response.
**Ports affected:** S2 (128-bit), S3 and S4 (256-bit), the ports behind `axi_adapter`.

## Specification
- MAS §9: *"In every case the adapter places each narrow beat on the correct byte lanes of the 512-bit fabric and steers WSTRB by the low address bits, so data is byte-for-byte correct."*
- MAS §9, constraint box: on ports 2/3/4, WRAP and FIXED bursts must be issued **non-modifiable** (`AxCACHE[1] = 0`) *"so they take the pass-through path ... Non-modifiable WRAP/FIXED and all INCR traffic are unaffected."*
- MAS §8.2: INCR, WRAP and FIXED are all supported.
- AXI A3.4.1: the address of beat N of a FIXED burst equals the start address. A WRAP burst wraps at the `(AxLEN+1) × 2^AxSIZE` boundary.
- AXI A3.4.3: a narrow beat uses the byte lanes of its own address, i.e. lane = address mod bus width.

A non-modifiable FIXED or WRAP write from S2/S3/S4 must therefore reach the 512-bit side with every beat on the lanes of that beat's AXI address.

## RTL location
`axi_adapter_wr.v`, state `STATE_DATA` (the non-merged pass-through path):
```verilog
m_axi_wstrb_int = s_axi_wstrb << (addr_reg[M_ADDR_BIT_OFFSET-1:S_ADDR_BIT_OFFSET] * S_STRB_WIDTH);   // line 419
...
addr_next = addr_reg + (1 << burst_size_reg);                                                       // line 423
```
`addr_reg` selects the 512-bit segment for each beat. It always advances by one beat size, as if the burst were INCR.
- **WRAP:** it never wraps, so the beats after the wrap point go to the next segment up.
- **FIXED:** it walks forward instead of staying on the start address.

`m_axi_awburst_reg` and `m_axi_awlen_reg` are available but are not used.

## Reproduction
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_burst_test 1 baseline      # TS-03; also nic_reset_test, nic_random_test
```
The first failing burst, `nic_burst_test` seed 1:
```
S2 EV_AW @12507 id=e addr=8200108008 len=15 size=0 burst=2 (WRAP) cache=8 (non-modifiable)
M2 EV_AW @12511 id=2e addr=8200108008 len=15 size=0 burst=2 cache=8
UVM_ERROR [CHK-M-WSTRB] M2: WSTRB lane 16 is outside the valid bytes of beat 8 (addr 8200108000, 1 bytes)
UVM_ERROR [CHK-M-WSTRB] M2: WSTRB lane 17 is outside the valid bytes of beat 9 (addr 8200108001, 1 bytes)
```
This is a 16-beat, 1-byte WRAP burst in the 16-byte window `0x…8000–0x…800F`:
- Beats 0–7 cover `0x…8008–0x…800F` on lanes 8–15.
- Beat 8 wraps to `0x…8000`, which is lane 0, but the DUT drives lane 16 (the lane of `0x…8010`).

`nic_reset_test` and `nic_random_test` show the same failure for 32-byte beats from S3/S4, for example *"WSTRB lane 32 is outside the valid bytes of beat 1 (addr 430005e100, 32 bytes)"*.

## Expected vs actual
| | Expected (AXI A3.4.1, MAS §9) | Shipped RTL |
|---|---|---|
| WRAP beat after the wrap point | lanes of the wrapped address (`0x…8000` → lane 0) | lanes of the unwrapped address (lane 16) |
| FIXED beat N > 0 | lanes of the start address | lanes of start + N × size |
| Memory contents | source bytes at the burst's addresses | bytes written outside the burst; burst bytes left unwritten |
| BRESP | OKAY | OKAY (no indication) |

## Checks that catch it
- `CHK-M-WSTRB` in the responder: a strobe outside the beat's valid bytes on the manager port.
- `CHK-WDATA` / `CHK-RDATA` in the scoreboard: the read-back after the write returns the wrong data.
- Coverage: `nic_width_cg` (`x_mod_size`), and `nic_burst_cg.x_port_burst` with the WRAP and FIXED bins on ports 2/3/4.

## Fix used for the reference model (`fixed_rtl`)
Step the lane address as AXI defines it for the burst type:
```verilog
wire [ADDR_WIDTH-1:0] wrap_mask = ((({{ADDR_WIDTH-8{1'b0}}, m_axi_awlen_reg}) + 1) << burst_size_reg) - 1;
...
if (m_axi_awburst_reg == 2'b00) addr_next = addr_reg;                                    // FIXED
else if (m_axi_awburst_reg == 2'b10) addr_next = (addr_reg & ~wrap_mask) | ((addr_reg + (1 << burst_size_reg)) & wrap_mask);  // WRAP
else addr_next = addr_reg + (1 << burst_size_reg);                                       // INCR
```
The merge path (`STATE_DATA_2`) is left unchanged, because MAS §9 limits merging to INCR bursts. With this fix and BUG-002's, `nic_burst_test`, `nic_reset_test` and the WSTRB failures in `nic_random_test` pass.
