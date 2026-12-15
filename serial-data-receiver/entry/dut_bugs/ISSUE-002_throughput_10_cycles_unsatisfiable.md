# ISSUE-002: MAS §12.1 "1 byte every 10 cycles" cannot be met by an 11-bit frame (spec erratum request)

**Kind:** Specification erratum, raised to the MAS owner. **Not** an RTL bug: the reference-fixed
RTL meets every other requirement and delivers one byte per 11 cycles, which is the most any
receiver of the §5.4 frame can do. **Severity:** Low (documentation). **Status:** Open, query
Q-02 in testplan.md §1.3; waiver W-02 covers verification until it is answered.

## Specification
- MAS §5.4 (Timing): "Data is captured over 10 cycles (1 start + 8 data + 1 parity + 1 stop)."
  The list in parentheses sums to **11** bits.
- MAS §12.1 (Throughput / Bandwidth): "Processes 1 byte every 10 cycles."
- MAS §9.2 / §12.2 (Latency): "Nominal: 10 cycles from start to done" / "Fixed latency: 10 cycles."
- MAS §5.4 and §6: one bit per clock, and the next start bit may follow a good stop bit at once.

A byte needs 11 line bits, one per clock, so back-to-back frames start 11 clocks apart and the
`done` pulses that end them are also 11 clocks apart. "1 byte every 10 cycles" would need the
next start bit to overlap the current stop bit, which §5.4 and the §6 diagram do not allow. The
latency statements are consistent with 11 bits if latency is counted from the start-bit sample
edge (10 clocks later the edge that raises `done`), which is how this plan reads them (REQ-TIM-01).

## Executed evidence
- Default regression (REQ-TIM-02, W-02): back-to-back frames give `done` every 11 cycles on the
  reference-fixed RTL (`cg_out.cp_spacing.back_to_back` = 11 hit; CHK-SB-SPACING and the
  exact-cycle compare pass), and `cp_spacing.too_close` (1..10 cycles, `illegal_bins`) is never hit.
- As-written study (`scripts/amb_check.sh` case G): the same RTL and `serial_b2b_test` with
  `+TPUT10_ASWRITTEN`, which checks every back-to-back `done` against a spacing of at most 10.
  Expected and observed: the test fails, and TPUT10-ASWRITTEN is the only check that fires.
  A receiver that passes every other check therefore cannot meet §12.1 as written.

## Requested resolution
Correct §12.1 to "1 byte every 11 cycles (back-to-back frames)" and the §5.4 parenthetical, so
that "10 cycles" reads as the start-to-done latency of REQ-TIM-01 over an 11-bit frame (the same
request as Q-02 in testplan.md §1.3), or define a different frame or clocking scheme that makes
10 possible.

## Effect on this entry when resolved
If the owner confirms 11: close W-02 / Q-02; no code change (11 is the default model). If the
owner defines a 10-cycle scheme, the predictor's frame model, REQ-TIM-01/02 and `cp_spacing` bins
change as listed in testplan.md W-02 ("Effect if the owner overrides"), and case G becomes the
default check.

## Reproduce
```
bash scripts/amb_check.sh     # line "G fixed RTL, +TPUT10_ASWRITTEN (b2b): fail; TPUT10-ASWRITTEN lines: N; other checks firing: 0"
```
