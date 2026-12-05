# BUG-004: PADDR carries the low address bits of an unaligned AXI address

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049) |
| Severity | Medium: APB peripherals that decode PADDR[1:0] see a sub-word address the MAS says can never occur |
| Requirement | REQ-ADDR-02 (testplan.md) |
| Spec reference | MAS §5: "All accesses are treated as naturally aligned. The low log2(AXI_DATA_W/8) address bits (AxADDR[1:0] for a 32-bit data bus, AxADDR[2:0] for a 64-bit data bus) are ignored when forming PADDR — they are treated as 0 — so a transfer can never span a word boundary." |
| RTL location | `sample/rtl/axi2apb_bridge.sv:154, 161, 168, 176` (`PADDR = aw_addr`) and `:188, 195` (`PADDR = ar_addr`) |
| Detected by | `A_PADDR_ALIGNED` (sva/br_sva.sv) and scoreboard `CHK-APB-ADDR`; tests TS-09 `br_unaligned_test`, TS-10 `br_random_test` |

## Reproduction

```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh br_unaligned_test 1 baseline
```
Stimulus: write `0x4000_0101` (full strobes), read `0x4000_0101`, partial write `0x4000_0201`, and so on for low bits 1..3.

## Expected vs actual

| AXI address | Expected PADDR | Actual PADDR |
|---|---|---|
| 0x4000_0101 | 0x4000_0100 | 0x4000_0101 |

```
[75000] %Error: br_sva.sv:59: ... A_PADDR_ALIGNED: PADDR=40000101 has non-zero low bits
UVM_ERROR ... [CHK-APB-ADDR] APB WR addr=40000101 ...: expected PADDR=40000100 ...
```
Seed 1: 36 `A_PADDR_ALIGNED` and 12 `CHK-APB-ADDR` failures in `br_unaligned_test`; 267 and 79 in `br_random_test`.

## Suggested fix

`PADDR = {aw_addr[ADDR_WIDTH-1:LSB], {LSB{1'b0}}}` with `LSB = $clog2(DATA_WIDTH/8)`; the same for `ar_addr`. See `dut_bugs/fixed_rtl/` (`[FIX BUG-004]`).
