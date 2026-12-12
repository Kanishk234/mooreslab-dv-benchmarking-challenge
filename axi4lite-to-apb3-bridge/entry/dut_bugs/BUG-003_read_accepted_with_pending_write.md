# BUG-003: IDLE READY decode violates write-first arbitration and single-outstanding acceptance

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049), both sides: (a) read side, (b) write side |
| Severity | Medium: (a) ARREADY handshakes a read while AWVALID/WVALID are pending; (b) AWREADY/WREADY handshake a write while a read is already captured. Both accept a second request while the bridge is not idle |
| Requirement | REQ-ORD-02 (write-first), REQ-ORD-03 (single outstanding) (testplan.md) |
| Spec reference | MAS Fig. 3a caption ("ARREADY is pre-asserted and blocked while a write is pending"). MAS §7.3 IDLE: "fixed write-first arbitration policy (a write pending in the same cycle as a read wins)". §7.4 IDLE row: "on a same-cycle read race the write wins ... ARREADY held low while a read waits". §8.2: "when an AW/W request and an AR request are pending in the same cycle, the write is accepted first and the read is held off (ARREADY deasserted) until the write transaction's response has been accepted." §2: "Requests are accepted only when the bridge is idle". §11 checklist: "new request accepted only after the previous response is accepted". |
| RTL location | `sample/rtl/axi2apb_bridge.sv`, `ST_IDLE` READY decode: (a) `if (!aw_seen && !w_seen && !ar_seen) ARREADY = 1;` ignores AWVALID/WVALID presented in the same cycle; (b) `if (!aw_seen) AWREADY = 1;` and `if (!w_seen) WREADY = 1;` ignore `ar_seen`, so AW/W are accepted in the IDLE cycle in which a captured read has not yet started |
| Detected by | (a) `A_WRITE_FIRST`, and `A_READY_PREASSERT` already in the IDLE cycle where a write is presented and ARREADY is 1 (MAS Fig. 3a: "ARREADY is pre-asserted and blocked while a write is pending"; first message on the shipped RTL in `br_smoke_test` seed 1: `IDLE with awready=1 wready=1 arready=1 (awvalid=1 wvalid=1 arvalid=0), expected 1/1/0`); (b) `A_ACCEPT_IDLE` and scoreboard `CHK-ACCEPT-BUSY`; for both, `A_RESP_ORDER` (acceptance queue deeper than one). Tests TS-07 `br_ordering_test` (same-cycle races and the AW/W/AR skew sweep), TS-10 `br_random_test` |

## Reproduction

```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh br_ordering_race_test 1 baseline
```

(a) Stimulus: AWVALID, WVALID and ARVALID rise together 1 ns after the same rising edge, with the bridge idle (`BR_RACE` items).
(b) Stimulus: the TS-07 skew sweep launches AR one or two cycles before AW/W; the read is captured in IDLE, and AW/W are presented in the next IDLE cycle.

Isolated write side (reference-fixed RTL with only the write-side gating removed, mutant M16):
```bash
MUTANTS=M16 bash scripts/mutate.sh
```

## Expected vs actual

(a) Expected (§8.2): AWREADY and WREADY handshake, ARREADY stays 0, and the read is accepted only after BREADY completes the write response. Actual: all three READYs are 1 in that cycle, so the AR handshake completes alongside the write (`A_WRITE_FIRST: AR handshake while a write is pending (awvalid=1 wvalid=1 ...)`).

(b) Expected (§2, §11): with a read captured, AWREADY and WREADY stay 0 until the read's R handshake. Actual: AWREADY/WREADY are 1 in the IDLE cycle after the AR handshake, so the write is accepted while the read is outstanding (`A_ACCEPT_IDLE: handshake aw=1 w=1 ar=0 while busy (reads outstanding=1, ...)`; `CHK-ACCEPT-BUSY`). When AW and AR are both captured before W arrives, the FSM's `else if (ar_seen)` branch then services the read first.

## Suggested fix

```systemverilog
if (rstn_int && !aw_seen && !ar_seen)            AWREADY = 1'b1;
if (rstn_int && !w_seen  && !ar_seen)            WREADY  = 1'b1;
if (rstn_int && !aw_seen && !w_seen && !ar_seen &&
    !AWVALID && !WVALID)                         ARREADY = 1'b1;
```
(READY may depend on VALID in AXI.) See `dut_bugs/fixed_rtl/` (`[FIX BUG-003]`).
