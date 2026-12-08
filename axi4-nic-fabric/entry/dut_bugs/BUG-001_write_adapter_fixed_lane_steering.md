# BUG-001: The write up-sizer moves the beats of a non-modifiable FIXED write onto the wrong byte lanes

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M9: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-001]`).
**Severity:** high. Write data from ports 2, 3 and 4 lands at the wrong address with BRESP = OKAY. The bytes at the FIXED address are not written.
**Ports affected:** S2 (128-bit), S3 and S4 (256-bit), the ports behind `axi_adapter`.
**Related:** BUG-007 is the WRAP counterpart. It has the same root statement but a different burst type, symptom and fix condition.

## Specification
- MAS §9: *"In every case the adapter places each narrow beat on the correct byte lanes of the 512-bit fabric and steers WSTRB by the low address bits, so data is byte-for-byte correct."*
- MAS §9, constraint box: on ports 2/3/4, FIXED bursts must be issued non-modifiable (`AxCACHE[1] = 0`) *"so they take the pass-through path ... Non-modifiable WRAP/FIXED and all INCR traffic are unaffected."*
- MAS §8.2: FIXED bursts of 1–16 beats are supported.
- AXI A3.4.1: in a FIXED burst *the address is the same for every transfer*. AXI A3.4.3: a narrow beat uses the byte lanes of its own address.

So every beat of a non-modifiable FIXED write from S2/S3/S4 must reach the 512-bit side on the lanes of the start address.

## RTL location
`axi_adapter_wr.v`, state `STATE_DATA` (the non-merged pass-through path):
```verilog
m_axi_wstrb_int = s_axi_wstrb << (addr_reg[M_ADDR_BIT_OFFSET-1:S_ADDR_BIT_OFFSET] * S_STRB_WIDTH);   // line 419
...
addr_next = addr_reg + (1 << burst_size_reg);                                                       // line 423
```
`addr_reg[5:S_ADDR_BIT_OFFSET]` selects which narrow segment of the 512-bit beat carries the data. For a FIXED burst it must stay at the start address, but it advances by one beat size on every beat. `m_axi_awburst_reg` is available but never consulted. Once the walk leaves the start address's segment, the data and strobes go to the next segment up.

## Reproduction
Isolated (only this defect present):
```bash
bash scripts/mutate.sh M9            # KILLED by nic_burst_test: CHK-M-WSTRB (193), CHK-WDATA-AMB (15)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_burst_test 1 baseline      # TS-03 (also fails nic_reset_test, nic_random_test)
```
Stimulus: `nic_burst_vseq` issues FIXED bursts of 1–16 beats at every legal AxSIZE on S2/S3/S4, with `AxCACHE[1] = 0`. First failure under M9, seed 1: a 16-beat, 2-byte FIXED write from S2 to `0x82_0011_4000`:
```
UVM_ERROR ... [CHK-M-WSTRB] M2: WSTRB lane 16 is outside the valid bytes of beat 8 (addr 8200114000, 2 bytes)
UVM_ERROR ... [CHK-M-WSTRB] M2: WSTRB lane 17 is outside the valid bytes of beat 8 (addr 8200114000, 2 bytes)
UVM_ERROR ... [CHK-M-WSTRB] M2: WSTRB lane 16 is outside the valid bytes of beat 9 (addr 8200114000, 2 bytes)
```
- Beats 0–7 walk `addr_reg` from `0x…4000` to `0x…400E`. That stays inside the first 16-byte segment, so the lanes are still 0–15 and happen to be right.
- At beat 8, `addr_reg` reaches `0x…4010`. The data and the strobes for `0x…4000` (lanes 0–1) go out on lanes 16–17.

## Expected vs actual
| | Expected (AXI A3.4.1, MAS §9) | Shipped RTL |
|---|---|---|
| FIXED beat N > 0 | lanes of the start address | lanes of the segment of start + N × size |
| Memory contents | the last beat's bytes at the start address | bytes written in the next segment(s); start address keeps an earlier beat |
| BRESP | OKAY | OKAY (no indication) |

## Checks that catch it
- `CHK-M-WSTRB` in the responder: a strobe outside the beat's valid bytes on the manager port.
- `CHK-WDATA` / `CHK-RDATA` / `CHK-WDATA-AMB` in the scoreboard: the target bytes after the write.
- Coverage: `nic_burst_cg.x_port_burst` (FIXED × port 2/3/4 bins) and `nic_width_cg.x_mod_size`.

## Fix used for the reference model (`fixed_rtl`)
```verilog
if (m_axi_awburst_reg == 2'b00) addr_next = addr_reg;    // [FIX BUG-001] FIXED keeps the start address
```
The merge path (`STATE_DATA_2`) is unchanged, because MAS §9 limits merging to INCR. With this fix, M9 is killed only by the restored defect, and the full regression passes on `fixed_rtl`.
