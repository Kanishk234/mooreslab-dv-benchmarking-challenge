# BUG-003: `out_byte` is the receive shift register, so it is not latched on `done`

**Status:** Confirmed by simulation on the shipped RTL and in isolation (mutant M12: BUG-001 and BUG-002 fixed, BUG-003 present). **Severity:** Medium. A consumer that samples `out_byte` outside the `done` cycle (the MAS §7.1 "latched" output, e.g. a register read or a slower clock domain) sees partial bytes during every frame and garbage after an invalid frame.

## Specification
- MAS §7.1: "out_byte latched when STOP bit is verified."
- MAS §5.2: `out_byte` is the "Parallel byte output after successful reception".
- MAS §17, both waveforms: `out_byte` shows `4b` / `62` in the `done` cycle and is hatched elsewhere. A held value is one of the values those cycles allow.

A latched output satisfies all three statements, and it is the only reading that does (testplan.md AMB-05, decision rule 1). So `out_byte` may change only on the edge that raises `done`, and then holds the last valid byte until the next one (REQ-OUT-04). The reset value is not specified and is not checked.

## RTL location
`rtl/serial_dp.sv`, sequential block. `out_byte` is used directly as the shift register:
- `START: out_byte <= 8'd0;`: cleared at the start of every frame, valid or not.
- `DATA: out_byte <= {in, out_byte[7:1]};`: shifted on every data bit.
- STOP with a bad parity or stop bit leaves the partial value in `out_byte`.

There is no separate capture register, so nothing is "latched when the STOP bit is verified".

## Reproduce
Isolated (fixed RTL with only BUG-003 restored, mutant M12):
```
bash scripts/mutate.sh M12        # killed by all 12 tests; scoreboard alone (+SB_ONLY): 12/12 via CHK-SB-HOLD
bash scripts/amb_check.sh         # case E: only A_OUT_STABLE / CHK-SB-HOLD / CHK-SB-STABLE fire; case F (+AMB05_DONTCARE): all pass
```
Shipped RTL (BUG-001 also present):
```
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh serial_smoke_test 1 baseline
```
Stimulus (TS-01, MAS §17 waveform): idle, frame 0x4B, 4 idle cycles, frame 0x62.

## Expected vs actual
- **Expected:** after the `done` for 0x4B, `out_byte` stays 0x4B through the idle cycles and the whole 0x62 frame, and changes to 0x62 on the edge that raises the second `done`. In TS-01's second waveform, 0x62 with a bad parity bit produces no `done`, so `out_byte` must keep the 0x4B received just before it.
- **Actual:** `out_byte` drops to 0x00 in the START cycle of the next frame and then shifts in one bit per clock. On the shipped RTL (`results/evidence/regress_baseline.txt`) the first failure in 8 of the 12 UVM tests (smoke, stop_err, err_recovery, reset, reset_wait, reset_glitch, random on every seed, and line_noise on seeds 1, 2, 4 and 5; the others first hit BUG-001's WB_FRAME_TIMING) is `A_OUT_STABLE: out_byte changed 00 -> 80 without done (MAS §7.1: latched on a verified stop bit)` at the first data bit of the first frame, and the scoreboard's CHK-SB-HOLD reports the same change. In the other four (all_data, parity_err, b2b, ext_reset) the white-box WB_FRAME_TIMING for BUG-001 fires first, at the first frame. Both fire again on every data bit of every frame. After an invalid frame the partial byte stays on `out_byte`.

Under the §17-only reading (`+AMB05_DONTCARE`) the same RTL passes every test (amb_check case F), so this bug is exactly the hold property and nothing else.

## Suggested fix (one option)
Shift into an internal 8-bit register and copy it to `out_byte` in the STOP cycle that raises `done`. The cost is 8 flops. `dut_bugs/fixed_rtl/serial_dp.sv` does this (tag `[FIX BUG-003]`: `shift` register, `out_byte <= shift` together with `done <= 1`) and passes the full regression.
