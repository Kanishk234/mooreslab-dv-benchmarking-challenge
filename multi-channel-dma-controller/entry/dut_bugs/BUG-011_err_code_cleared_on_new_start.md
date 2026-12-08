# BUG-011: ERR_CODE is cleared when a new transfer starts, so the last failure cause is lost

**Status:** confirmed in simulation, on the shipped RTL and in isolation (mutant M29: every other fix applied, this defect restored); fixed in `dut_bugs/fixed_rtl` (`[FIX BUG-011]`).
**Severity:** medium. If software (or a debugger) restarts a channel after an error, for example a retry loop, it can no longer find out why the earlier transfer failed. CHANNEL_STATUS.ERROR is read-to-clear, and ERR_CODE silently returns to 0 at the next start, so once the channel is restarted nothing records the failure cause.

## Specification
- Register XML, CHANNEL_STATUS.ERR_CODE: *"Last error code captured by the channel."*
- MAS §8.1: *"Optional capture of a compact error code for last failure cause."* MAS §14: *"Status/IRQ and a compact error code per channel"* for debug.
- MAS §16: *"Error reporting (run-time): Per-channel status/IRQ"*.

"Last failure cause" is the cause of the most recent failure. A later successful transfer is not a failure, so it does not replace the code. ERR_CODE holds the code of the last error until the next error, or until reset, whose value is 0 (REQ-STA-03).

## RTL location
`dma_channel.sv`:
```verilog
if (enable && sync_event) begin
  pending        <= 1'b1;
  ...
  last_err_code  <= 8'd0;          // cleared on every start event
end
```
Every start event (software START, a SYNC_LATCH write or an external start) zeroes `last_err_code`, whether or not the following transfer fails.

## Reproduction
Isolated:
```bash
bash scripts/mutate.sh               # M29 killed (CHK-ERRCODE)
```
Shipped RTL:
```bash
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh dma_status_test 1 baseline     # TS-22, step (b)
```
Stimulus (TS-22 step b), on channels 1, 3 and 5:
1. A 24-byte block transfer that fails: SOURCE in the read-SLVERR region (0xE000_0000), the read-DECERR region (0xE100_0000), or DESTINATION in the write-SLVERR region (0xE200_0000).
2. Poll CHANNEL_STATUS until ERROR.
3. A clean 40-byte transfer on the same channel. Poll until DONE.
4. Read CHANNEL_STATUS twice. ERR_CODE must still be non-zero.

First failures on the shipped RTL (seed 1):
```
[CHK-ERRCODE] ch1 CHANNEL_STATUS=00000000: ERR_CODE is 0 after an error completion
[CHK-ERRCODE] ch1 CHANNEL_STATUS=00000001: ERR_CODE is 0 after an error completion
```

## Expected vs actual
| | Expected (REQ-STA-03) | Shipped RTL |
|---|---|---|
| ERR_CODE after an error | non-zero code | non-zero code |
| ERR_CODE after a later clean transfer | the last error's code, unchanged | 0 |
| ERR_CODE from reset until the first error | 0 | 0 |

## Checks that catch it
- `CHK-ERRCODE` (scoreboard, every CHANNEL_STATUS read): ERR_CODE must be non-zero after any error completion since reset, and 0 before the first one. The exact code values are not in the MAS (AMB-01), so only "non-zero" is checked.
- Coverage: `err_cg`, and TS-22 step (b) with read and write error causes.

## Fix used for the reference model (`fixed_rtl`)
Remove the clear on start. ERR_CODE is written only on an error completion and on reset:
```verilog
if (enable && sync_event) begin
  ...
  // [FIX BUG-011] ERR_CODE keeps the last failure cause across new starts (was cleared here)
end
```
The full regression passes on `fixed_rtl`.
