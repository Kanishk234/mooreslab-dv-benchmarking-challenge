# BUG-001: AWREADY/WREADY/ARREADY are high while ARESETn is asserted

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049); fails in every test at power-on reset |
| Severity | High: a master that presents a request during reset sees it accepted (handshake completes) by a bridge that then discards it |
| Requirement | REQ-RST-02 (testplan.md) |
| Spec reference | MAS §4.1: "AXI handshake outputs: AWREADY = WREADY = ARREADY = 0 during reset (re-asserted in IDLE after release per the write-first policy)". §11 checklist: "Reset: outputs deasserted". |
| RTL location | `sample/rtl/axi2apb_bridge.sv:134-137`: in `ST_IDLE` the READYs depend only on `aw_seen`/`w_seen`/`ar_seen`; reset puts the FSM in `ST_IDLE` with those flags clear, so all three READYs are 1 throughout reset |
| Detected by | `A_RST_OUTPUTS` (sva/br_sva.sv), and `A_RST_ASYNC` for a reset asserted mid-cycle |

## Reproduction

```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh br_smoke_test 1 baseline      # any test: power-on reset is 5 cycles
```

## Expected vs actual

At every rising edge while `ARESETn = 0`, the spec requires `AWREADY = WREADY = ARREADY = 0`.

```
[5000] %Error: br_sva.sv:29: ... A_RST_OUTPUTS: outputs not at reset values while ARESETn=0
       (awready=1 wready=1 arready=1 bvalid=0 rvalid=0 psel=0)
```
The same message repeats at each of the 5 power-on reset edges, and at every edge of every reset in `br_reset_test` (111 failures, seed 1).

## Suggested fix

Qualify the IDLE READY terms with the (internal, synchronized) reset, e.g. `if (rstn_int && !aw_seen) AWREADY = 1;`.
See `dut_bugs/fixed_rtl/axi2apb_bridge.sv` (`[FIX BUG-001]`).
