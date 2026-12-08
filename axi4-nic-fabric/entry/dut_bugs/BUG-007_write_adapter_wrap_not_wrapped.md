# BUG-007: The write up-sizer does not wrap a non-modifiable WRAP write at its window boundary

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M10: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-007]`).
**Severity:** high. Beats after the wrap point are written outside the burst's wrap window with BRESP = OKAY. The bytes at the start of the window are never written. A cache-line fill-back or a critical-word-first write corrupts the neighbouring line.
**Ports affected:** S2 (128-bit), S3 and S4 (256-bit).
**Related:** BUG-001 is the FIXED counterpart. The same statement (`axi_adapter_wr.v` line 423) is involved, but the burst type, symptom and fix condition differ: FIXED must hold the address, WRAP must wrap it.

## Specification
- MAS §9: the adapter keeps data *"byte-for-byte correct"*. *"Non-modifiable WRAP/FIXED and all INCR traffic are unaffected"* by the merge limitation.
- MAS §8.2 and §12.2: WRAP bursts of 2, 4, 8 and 16 beats are supported and must be covered on every port.
- AXI A3.4.1: a WRAP burst's address wraps at the lower boundary of the aligned window of `(AxLEN+1) × 2^AxSIZE` bytes. AXI A3.4.3: each narrow beat uses the byte lanes of its own address.

## RTL location
`axi_adapter_wr.v`, state `STATE_DATA`, line 423:
```verilog
addr_next = addr_reg + (1 << burst_size_reg);
```
The lane-select address increments linearly. `m_axi_awburst_reg` and `m_axi_awlen_reg` are registered but never used to wrap it. The address on the manager-side AW is correct and the target wraps correctly, but the data and strobes after the wrap point go to the lanes of the unwrapped address.

The defect shows whenever the wrap window is not a multiple of the 64-byte fabric width. At 64 bytes and above, `addr mod 64` wraps by itself. Examples are a 16-beat 1-byte WRAP on S2 (16-byte window) and a 2-beat 32-byte WRAP on S3/S4 (64 bytes: unaffected) versus a 4-beat 8-byte WRAP (32 bytes: affected).

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh M10           # KILLED by nic_burst_test: CHK-M-WSTRB (97), CHK-RDATA (73), CHK-WDATA (33)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh nic_burst_test 1 baseline      # TS-03 (also nic_reset_test, nic_random_test)
```
First failure, seed 1. The run is identical under M10 and on the shipped RTL:
```
S2 EV_AW @12507 id=e addr=8200108008 len=15 size=0 burst=2 (WRAP) cache=8 (non-modifiable)
M2 EV_AW @12511 id=2e addr=8200108008 len=15 size=0 burst=2 cache=8
UVM_ERROR ... [CHK-M-WSTRB] M2: WSTRB lane 16 is outside the valid bytes of beat 8 (addr 8200108000, 1 bytes)
UVM_ERROR ... [CHK-M-WSTRB] M2: WSTRB lane 17 is outside the valid bytes of beat 9 (addr 8200108001, 1 bytes)
```
This is a 16-beat 1-byte WRAP in the window `0x…8000–0x…800F`, starting at `0x…8008`. Beats 0–7 cover `0x…8008–0x…800F` on lanes 8–15. Beat 8 wraps to `0x…8000` (lane 0), but the DUT drives lane 16, the lane of `0x…8010`.

## Expected vs actual
| | Expected (AXI A3.4.1, MAS §9) | Shipped RTL |
|---|---|---|
| Beat after the wrap point | lanes of the wrapped address (`0x…8000` → lane 0) | lanes of the unwrapped address (lane 16) |
| Memory contents | all bytes of the window written | bytes past the window written; window start left unwritten |
| BRESP | OKAY | OKAY |

## Checks that catch it
- `CHK-M-WSTRB` in the responder, then `CHK-WDATA` / `CHK-RDATA` on the read-back.
- Coverage: `nic_burst_cg.x_port_burst` (WRAP × ports 2/3/4, every length 2/4/8/16) and the WRAP window-size bins.

## Fix used for the reference model (`fixed_rtl`)
```verilog
wire [ADDR_WIDTH-1:0] wrap_mask = ((({{ADDR_WIDTH-8{1'b0}}, m_axi_awlen_reg}) + 1) << burst_size_reg) - 1;   // [FIX BUG-007]
...
else if (m_axi_awburst_reg == 2'b10)
    addr_next = (addr_reg & ~wrap_mask) | ((addr_reg + (1 << burst_size_reg)) & wrap_mask);   // [FIX BUG-007]
```
With this fix, M10 is killed only by the restored defect, and the full regression passes on `fixed_rtl`.
