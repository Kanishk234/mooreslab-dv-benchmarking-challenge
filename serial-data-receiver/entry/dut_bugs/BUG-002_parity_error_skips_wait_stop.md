# BUG-002: A parity error with a good stop bit returns to IDLE instead of WAIT_STOP

**Status:** Confirmed by simulation, in isolation (mutant M11: BUG-001 fixed, BUG-002 present) and on the shipped RTL through `WB_STOP_PERR` (FSM-level mismatch with the MAS §6 diagram). **Severity:** Low/medium. This is a spec/RTL mismatch in error recovery: the RTL accepts a frame that starts immediately after a parity-failed frame, where the specified FSM would not.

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
BUG-002 is cleanest in isolation, with BUG-001 fixed, because BUG-001 shifts the shipped receiver's sampling window by one bit (START discards D0, so the shipped STOP state samples the bit *after* the stop bit) and changes which frames reach the faulty arc.

Isolated (reference-fixed RTL with only the BUG-002 line restored, mutant M11):
```
bash scripts/mutate.sh M11                 # killed by smoke, parity_err, err_recovery, reset_wait, reset_glitch, random, line_noise
bash scripts/amb_check.sh                  # run C: the same 7 tests fail; run D: zero checker failures
```
Stimulus (TS-06, `serial_err_recovery_seq`): frame 0x11 with the parity bit flipped and a good stop bit, then frame 0x96 with **no idle bit** (gap 0).

Shipped RTL:
```
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh serial_err_recovery_test 1 baseline
```
Here the faulty arc is taken whenever the shifted window sees a parity error and the sample after the stop bit is high, i.e. a frame followed by at least one idle bit. The gap-0 case above does **not** show it on the shipped RTL (the shifted STOP sample is 0x96's start bit, 0, so the RTL correctly goes to WAIT_STOP). The white-box check `WB_STOP_PERR` reports every occurrence; the port-level failures on the shipped RTL are dominated by BUG-001.

## Expected vs actual
- Expected (MAS §6): STOP sees `in = 1`, `odd_parity = 0` → WAIT_STOP, no `done`.
- Actual: STOP → IDLE. `WB_STOP_PERR` fails with `parity error with a good stop bit did not go to WAIT_STOP (-> state=0) [AMB-04 decision]`.
- Port-level effect (M11, BUG-001 fixed): the frame that follows a parity-failed frame with no idle bit is decoded and produces a `done` (0x96 in TS-06). The spec FSM is in WAIT_STOP while that start bit is on the line, so it never frames 0x96, and the scoreboard reports `CHK-SB-UNEXPECTED`. With one or more idle bits both behaviours agree at the ports.

## Notes
This is listed as a bug because the MAS diagram is explicit and is the only statement on this arc (testplan.md §1.2, AMB-04 decision record). `bash scripts/amb_check.sh` shows the RTL differs from the spec model on this arc only: with BUG-002 re-inserted into the fixed RTL and the alternative reading selected (`+AMB04_IDLE`), no checker fails in any of the 12 tests. The only remaining non-pass is TS-03's required-cover gate for `WC_WAIT_EXIT`, which cannot be hit under that reading because a parity error with a good stop bit then never enters WAIT_STOP. The RTL behavior is arguably more forgiving, though, so the spec owner may prefer to update the diagram instead (see AMB-04 in testplan.md). The reference copy `dut_bugs/fixed_rtl/serial_dp.sv` (tag `[FIX BUG-002]`) follows the diagram.
