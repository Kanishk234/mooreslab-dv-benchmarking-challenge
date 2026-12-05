# BUG-003: A read is accepted in the same cycle as a pending write (write-first policy violated)

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049) |
| Severity | Medium: ARREADY handshakes a read while AWVALID/WVALID are pending, which the MAS forbids; see the consequence note below |
| Requirement | REQ-ORD-02 (testplan.md) |
| Spec reference | MAS §7.3 IDLE: "fixed write-first arbitration policy (a write pending in the same cycle as a read wins)". §7.4 IDLE row: "on a same-cycle read race the write wins ... ARREADY held low while a read waits". §8.2: "when an AW/W request and an AR request are pending in the same cycle, the write is accepted first and the read is held off (ARREADY deasserted) until the write transaction's response has been accepted." |
| RTL location | `sample/rtl/axi2apb_bridge.sv:137` `if (!aw_seen && !w_seen && !ar_seen) ARREADY = 1;`: ARREADY ignores AWVALID/WVALID presented in the same cycle |
| Detected by | `A_WRITE_FIRST` (sva/br_sva.sv: `arvalid && arready |-> !awvalid && !wvalid`); tests TS-07 `br_ordering_test` (`BR_RACE` items), TS-10 `br_random_test` |

## Reproduction

```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh br_ordering_test 1 baseline     # 25 A_WRITE_FIRST failures (one per race item)
```

Stimulus: AWVALID, WVALID and ARVALID rise together 1 ns after the same rising edge, with the bridge idle.

## Expected vs actual

Expected (MAS §8.2): AWREADY and WREADY handshake, ARREADY stays 0, and the read is accepted only after BREADY completes the write response.
Actual: all three READYs are 1 in that cycle, so the AR handshake completes alongside the write:
```
[1295000] %Error: br_sva.sv:80: ... A_WRITE_FIRST: ARREADY high while a write is pending (awvalid=1 wvalid=1)
```

## Consequence (from reading the RTL, not separately reproduced)

When AW and AR handshake together but W arrives later, the FSM's `else if (ar_seen)` branch services the read first, although the write's AW was accepted in the same cycle. The scoreboard services transactions in acceptance order, with writes first for ties, so it would flag the reordering only after W arrives. TS-07 drives AW, W and AR together, so this sub-case has not been exercised.

## Suggested fix

```systemverilog
if (!aw_seen && !w_seen && !ar_seen && !AWVALID && !WVALID) ARREADY = 1'b1;
```
(READY may depend on VALID in AXI.) See `dut_bugs/fixed_rtl/` (`[FIX BUG-003]`).
