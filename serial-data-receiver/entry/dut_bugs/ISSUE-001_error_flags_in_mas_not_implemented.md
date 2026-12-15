# ISSUE-001: MAS §8.1 / §16.2 internal error flags are not implemented in the RTL

**Kind:** Specification / RTL discrepancy, raised to the MAS owner and the RTL owner. **Not** a
functional bug: no port-level behaviour is wrong because of it, and it is not counted among
BUG-001..BUG-003. **Severity:** Low (observability). **Status:** Open, query Q-05 in
testplan.md §1.3; waiver W-05 covers verification until it is answered.

## Specification
- MAS §8.1 (Status / Debug): "Error flags are generated internally (not exposed via ports)."
- MAS §16.2 (Error Reporting): "Internal flagging of parity and stop errors."
- MAS §5.2 lists the ports: `clk`, `reset`, `in`, `out_byte`, `done`, consistent with §8.1's
  "not exposed via ports".

So the MAS requires a parity-error flag and a stop-error flag to exist inside the design. It
does not say what sets or clears them, how long they hold, or how they are read (§16.3 only
says debug hooks "can connect to system monitor buses").

## RTL location
`rtl/serial_dp.sv` declares only `odd_parity`, `parity_in`, `parity_reset`, `bit_count[3:0]` and
the `state` / `next_state` enum besides the ports, and `rtl/parity.sv` holds only the running parity bit. No
net or register is a parity-error or stop-error flag: the two verdicts are evaluated inline in
the STOP state's next-state and output logic (`in` and `odd_parity` tested in the `if`
conditions) and are never stored or named.

## What the verification does about it
- The error *decisions* are fully checked through their effect: the STOP-state verdict
  {stop bit, parity} is covered (`cg_fsm.cp_stop_decision`), and the STOP → WAIT_STOP / IDLE
  arc it must cause is asserted (WB_STOP_GOOD, WB_STOP_BAD, WB_STOP_PERR) and covered (`cg_fsm.cp_stop_arc`).
  The port consequence (no `done` on an invalid frame) is checked by CHK-SB-UNEXPECTED and
  A_DONE_PARITY / A_DONE_STOP.
- The flags themselves cannot be checked, not even white-box, because no net exists to observe.

## Requested resolution (either closes it)
1. **MAS change:** state that §8.1 / §16.2 describe the STOP-state decision itself (no stored
   flag is required), or
2. **RTL change:** add the two flags as named internal registers, with the set / clear / hold
   rules written into §16.2 (for example: set on the STOP verdict, cleared by reset and by the
   next start bit), so they can be observed through a debug hook (§16.3).

## Effect on this entry when resolved
Option 1: close W-05 and Q-05, no other change. Option 2: add a white-box (or port) assertion
per flag (set exactly when the STOP verdict is bad, cleared per the new MAS text), a cover per
flag, and a `cg_fsm` coverpoint on the flag values; rerun the regression.

## Reproduce
Not a simulation failure. Inspection: `grep -nE "wire|reg" rtl/serial_dp.sv rtl/parity.sv` lists
every internal signal; none is an error flag.
