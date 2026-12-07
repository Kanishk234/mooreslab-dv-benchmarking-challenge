# OBS-001: `out_byte` is not held between `done` pulses (conditional finding, AMB-05)

**Status:** Observation, not a bug under this entry's AMB-05 decision. It becomes an RTL bug only if the MAS owner rules that `out_byte` must hold its value between `done` pulses. **Severity if confirmed:** Medium. A consumer that samples `out_byte` without qualifying it by `done` would see partial bytes.

## Specification
- MAS §7.1: "out_byte latched when STOP bit is verified."
- MAS §5.2: `out_byte` is the "Parallel byte output after successful reception".
- MAS §17, both waveforms: `out_byte` is hatched (don't care) in every cycle except the `done` cycle, where it shows `4b` / `62`.

AMB-05 in testplan.md §1.1 / §1.2 decides this with rule 2: the §17 waveform is the normative I/O statement. So `out_byte` is checked only while `done` = 1, by CHK-SB-DATA and A_DONE_DATA. "Latched" in §7.1 is satisfied by the value presented in the `done` cycle.

## RTL behavior
`dut_bugs/fixed_rtl/serial_dp.sv` (and the shipped `rtl/serial_dp.sv`) uses `out_byte` itself as the receive shift register:
- It is cleared at the start of a frame.
- It shifts one bit per clock during DATA.
- It keeps whatever it held after an invalid frame.

So `out_byte` changes on every data bit of every frame, not only on the edge that raises `done`.

## Reproduce (the alternative reading is exercised on every `amb_check.sh` run)
```
bash scripts/amb_check.sh           # case E: fixed RTL with +AMB05_HOLD
# or one test:
bash scripts/build.sh dut_bugs/fixed_rtl fixed
bash scripts/run.sh serial_smoke_test 1 fixed +AMB05_HOLD
```
`+AMB05_HOLD` enables A_OUT_STABLE (`$changed(out_byte) |-> done` after the first reset, sva/serial_if_sva.sv). Its antecedent cover is C_OUT_CHANGED.

## Expected vs actual (under the hold reading)
- **Expected:** `out_byte` changes only on the edge that raises `done`, then holds until the next valid byte.
- **Actual:** A_OUT_STABLE fails on the first data bit of every frame, for example `+AMB05_HOLD: out_byte changed to 01 without done`.

In case E, A_OUT_STABLE is the only check that fires. Data, timing, scoreboard and every other SVA all pass. The RTL therefore differs from the hold reading in exactly this property.

## Fix if the owner rules "hold"
Shift into an internal register and copy it to `out_byte` only in the cycle that raises `done`. The extra cost is 8 flops. If that ruling comes, A_OUT_STABLE moves into the default regression: remove the `+AMB05_HOLD` gate. No other check changes.
