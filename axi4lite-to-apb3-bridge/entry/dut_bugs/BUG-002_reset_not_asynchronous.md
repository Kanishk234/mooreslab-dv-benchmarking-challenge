# BUG-002: Reset assertion is synchronous; PSEL/PENABLE/xVALID stay high until the next clock edge

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049) |
| Severity | Medium: during the remainder of the clock cycle in which ARESETn falls, the APB select and AXI response valids remain asserted; the reset-release synchronizer required by the MAS is absent |
| Requirement | REQ-RST-03 (testplan.md) |
| Spec reference | MAS §4.1: "ARESETn is asserted asynchronously and deasserted synchronously to ACLK: while ARESETn is low the bridge is forced into its reset state immediately, without waiting for a clock edge, and reset release is passed through a two-flop synchronizer". §8.2: "If reset occurs during a transfer, outputs return to safe defaults with PSEL = 0, PENABLE = 0, and AXI VALID outputs low." |
| RTL location | `sample/rtl/axi2apb_bridge.sv:211-212` `always_ff @(posedge axi4_lite.ACLK) if (!axi4_lite.ARESETn)` (synchronous reset, no synchronizer); `sample/rtl/bridge_ctrl_blk.sv:114-115` (same) |
| Detected by | `A_RST_ASYNC` (sva/br_sva.sv): checks the outputs 1 ns after ARESETn falls; test TS-08 `br_reset_test` asserts reset 6 ns after an edge (mid-cycle) in every phase of a transaction |

## Reproduction

```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh br_reset_test 1 baseline
```

## Expected vs actual (seed 1)

1 ns after ARESETn falls mid-cycle, `PSEL = PENABLE = BVALID = RVALID = 0` is expected. Observed:

```
[347000]  A_RST_ASYNC: 1 ns after ARESETn fell: ... rvalid=0 psel=1 penable=0     (reset during APB SETUP)
[652000]  A_RST_ASYNC: 1 ns after ARESETn fell: ... rvalid=1 psel=0 penable=0     (reset during the R response)
[937000]  A_RST_ASYNC: 1 ns after ARESETn fell: ... rvalid=0 psel=1 penable=1     (reset during APB ACCESS)
```
`A_RST_ASYNC` fails 37 times in this run. Some of the failures show only the READY outputs high, which is BUG-001; the lines above show the APB/response outputs that are specific to this bug.

## Suggested fix

Asynchronous assertion with a two-flop release synchronizer, used by the FSM, the latches and the register block:
```systemverilog
always_ff @(posedge ACLK or negedge ARESETn)
  if (!ARESETn) rst_sync <= 2'b00; else rst_sync <= {rst_sync[0], 1'b1};
assign rstn_int = rst_sync[1];
always_ff @(posedge ACLK or negedge rstn_int) if (!rstn_int) ... 
```
See `dut_bugs/fixed_rtl/` (`[FIX BUG-002]`).

## Note

The exact release latency through the synchronizer is not specified (AMB-02). The environment therefore does not check it: the driver waits for READY after reset release, and only the values *during* reset are checked.
