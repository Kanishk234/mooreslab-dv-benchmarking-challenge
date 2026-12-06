# BUG-001: Reset is asynchronous; the MAS requires a synchronous reset

| Field | Value |
|---|---|
| Status | **Confirmed** in simulation (Verilator 5.049) |
| Severity | High: a reset glitch that covers no clock edge wipes all arbitration state (priorities, credits, pointer); grant outputs change during a reset cycle before the edge |
| Requirement | REQ-RST-01, REQ-RST-02 (testplan.md) |
| Spec reference | WRR-MAS-001 §5 port table: `rst` "Active-high synchronous reset". §10.2: "Synchronous reset (rst) active high"; "All internal state (credits, priorities, pointer) is reset synchronously". §4.4: "Must operate within a single synchronous domain". §7.3: "State held entirely in synchronous flip-flops". |
| RTL location | `sample/rtl/weighted_round_robin.sv:142`: `always_ff @(posedge clk or posedge rst)` |
| Detected by | Scoreboard `CHK-GNT-W`; white-box SVA `WB_PTR_ADVANCE`, `WB_CREDIT_KEEP[i]` (sva/wrr_wb_sva.sv); test TS-06 `wrr_reset_test`, TS-08b `wrr_random_glitch_test` |

## Description

The state register block is sensitive to `posedge rst`, so `prio_reg`, `credit_r` and `pointer_r` reset as soon as `rst` rises, not at the next rising clock edge. That gives two spec deviations:

1. **A glitch resets the arbiter.** A `rst` pulse that starts and ends between two rising edges is never sampled by a synchronous design. In this RTL it clears every credit to 1, every priority to 0 and the pointer to 0.
2. **Outputs show the reset state during the reset cycle.** `gnt_w`/`gnt_id` are combinational from the state (MAS §5, §9.1). With a synchronous reset, the cycle in which `rst` is high still shows the grant computed from the pre-reset state, and the reset takes effect at the edge. Here the grant jumps to the post-reset winner (lowest requestor index) as soon as `rst` rises.

## Reproduction

```bash
source <your env>        # verilator 5.049 + UVM_HOME (see README)
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh wrr_reset_test 1 baseline           # fails
bash scripts/run.sh wrr_random_glitch_test 1 baseline   # fails
# Same tests on the reference-fixed copy (only line 142 changed) pass:
bash scripts/build.sh dut_bugs/fixed_rtl fixed && bash scripts/run.sh wrr_reset_test 1 fixed
```

Stimulus (TS-06 glitch phase, `wrr_reset_seq`): requests held, ack follows the grant, and at +4 ns into one cycle (right after the ack decision) `rst` is driven high for 2 ns and released at +6 ns. No rising clock edge samples `rst = 1`.

## Expected vs actual (seed 1, `wrr_reset_test`)

Glitch case: cycle 1083 (`rst = 0` at every sampled edge):

| | Expected (spec: glitch ignored) | Actual |
|---|---|---|
| pointer during cycle 1083 | 21 (unchanged from before the glitch) | 0 |
| grant | `gnt_w = 0x01000000` (id 24) | `gnt_w = 0x00000001` (id 0) |
| credits | unchanged | requestors that had used their credit (0) are back at 1 |

Log excerpt:
```
UVM_ERROR ... [CHK-GNT-W] @1083 rst=0 req=711cef37 ack=1 ... gnt_w=00000001 gnt_id=0 : expected gnt_w=01000000 (ptr=21)
%Error: wrr_wb_sva.sv:28: ... WB_PTR_ADVANCE: pointer_r=0 after grant to 20
%Error: wrr_wb_sva.sv:57: ... g_req[0].WB_CREDIT_KEEP: WB_CREDIT_KEEP[0]: 0 -> 1
```

Reset-cycle case: cycle 48 (`rst = 1` at the edge):
```
UVM_ERROR ... [CHK-GNT-W] @48 rst=1 req=e164c8cf ack=1 ... gnt_w=00000001 gnt_id=0 : expected gnt_w=00400000 (ptr=22)
```
The spec-correct grant during the reset cycle comes from the current state (pointer 22). The DUT already shows the reset state.

## Suggested fix

```systemverilog
always_ff @(posedge clk) begin   // synchronous active-high reset (MAS §5, §10.2)
  if (rst) begin ... end
```
`dut_bugs/fixed_rtl/weighted_round_robin.sv` applies exactly this change. The entire regression passes on that copy (see README "Results").

## Note on the checker

The predictor resets its model only when it samples `rst = 1` at a rising edge (MAS §10.2/§10.3). That is the spec contract. The check does not depend on any RTL detail.
