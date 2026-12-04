# BUG-002: A parity error with a good stop bit returns to IDLE instead of WAIT_STOP

**Status:** Confirmed by simulation (FSM-level mismatch with the MAS §6 diagram). **Severity:** Low/medium. This is a spec/RTL mismatch in error recovery: the RTL accepts a frame that starts immediately after a parity-failed frame, where the specified FSM would not.

## Specification
MAS §6 state diagram, STOP state: `in == 1 && odd_parity == 1` → IDLE ("Valid Byte: done asserted"); `in == 0 or odd_parity == 0 (Invalid frame)` → WAIT_STOP. WAIT_STOP → IDLE on `in == 1`. §6.1 lists WAIT_STOP as a state of the receive FSM.

## RTL location
`rtl/serial_dp.sv`, next-state logic, `STOP:` case:
```
if (in == 1'b1) next_state = IDLE;   // ignores odd_parity
else            next_state = WAIT_STOP;
```
The `done` generation correctly requires `odd_parity`, but the state transition does not, so a bad-parity frame with stop = 1 goes STOP → IDLE.

## Reproduce
```
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh serial_err_recovery_test 1 baseline
```
Stimulus (TS-06): frame 0x11 with the parity bit flipped and stop = 1, followed by frame 0x96 with zero idle cycles. The same happens in TS-01 for frame 0x62 with bad parity.

## Expected vs actual
- Expected (MAS §6): STOP sees `in = 1`, `odd_parity = 0` → WAIT_STOP, no `done`.
- Actual: STOP → IDLE. The white-box assertion `WB_STOP_BAD` fails with `invalid frame did not go to WAIT_STOP (in=1 odd=0 -> state=0)`.
- At the ports, the frame that immediately follows (gap 0) is decoded by the RTL. The spec FSM would be in WAIT_STOP while that start bit is on the line, so the scoreboard reports a `done` the spec model does not predict.

## Notes
This is listed as a bug because the MAS diagram is explicit. The RTL behavior is arguably more forgiving, though, so the spec owner may prefer to update the diagram instead (see AMB-04 in testplan.md). The reference copy `dut_bugs/fixed_rtl/serial_dp.sv` (tag `[FIX BUG-002]`) follows the diagram.
