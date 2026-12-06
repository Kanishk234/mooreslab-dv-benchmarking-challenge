# BUG-001: START state swallows data bit D0, so every byte is shifted by one bit and accepted one cycle late

**Status:** Confirmed by simulation on the shipped RTL. **Severity:** High: every valid byte is corrupted or lost.

## Specification
- MAS §2.1, §3.2: LSB-first reception. The frame is start bit (0), 8 data bits, odd parity, stop bit (1).
- MAS §5.4: "Data is captured over 10 cycles"; "Done signal is asserted for a single clock cycle on successful reception".
- MAS §9.2 / §12.2: "Nominal / Fixed latency: 10 cycles from start to done signal."
- MAS §17 waveforms: the start bit is one clock wide. Data follows immediately, and `done` pulses in the cycle after the stop bit, with `out_byte = 0x4b` for the first frame.

With one bit per clock, if the start bit is sampled at edge E, then D0..D7 are sampled at E+1..E+8, the parity bit at E+9, the stop bit at E+10, and `done` is high in the following cycle.

## RTL location
`rtl/serial_dp.sv`:
- next-state logic, `IDLE: if (in == 1'b0) next_state = START;` and `START: next_state = DATA;`. START spends one clock and ignores `in`.
- sequential block, `START: out_byte <= 8'd0;`. The sample taken in START (which is D0 on the line) is discarded.
- `DATA` then shifts 8 samples (E+2..E+9). These are D1..D7 plus the **parity bit**. The parity checker counts the same off-by-one window, and STOP checks the sample at E+11 (the first idle bit) as the stop bit.

## Reproduce
```
source ../../common/setup_env.sh          # or set VERILATOR / UVM_HOME yourself
bash scripts/build.sh ../sample/rtl baseline
bash scripts/run.sh serial_smoke_test 1 baseline
```
Stimulus (TS-01, the MAS §17 waveform): idle, then frame 0x4B = `0 | 1 1 0 1 0 0 1 0 | 1 | 1` (start | D0..D7 | odd parity | stop), then 4 idle cycles, then frame 0x62 = `0 | 0 1 0 0 0 1 1 0 | 0 | 1`.

## Expected vs actual
| Frame | Expected | Actual (shipped RTL) |
|---|---|---|
| 0x4B (valid) | `done` @ cycle 22, `out_byte = 0x4B` | `done` @ cycle 23, `out_byte = 0xA5` (D1..D7 plus the parity bit as the MSB) |
| 0x62 (valid) | `done` @ cycle 37, `out_byte = 0x62` | no `done`: the shifted window has even parity, so the byte is lost |
| 0x62, parity bit flipped (invalid) | no `done` | `done`, `out_byte = 0xB1`: **a corrupted frame is accepted** |

Failing checks in the log: `CHK-SB-MISSING`, `CHK-SB-UNEXPECTED`, `A_DONE_START`, `WB_FRAME_TIMING`, and the port-level forward rules `A_VALID_FRAME_DONE` (`valid frame: expected done with 4b, got done=0 out_byte=a5`) and `A_DONE_ONLY_VALID`.
Characterization: the shipped RTL only decodes correctly when the start bit is held low for **2** clocks, which the MAS never allows.

## Suggested fix (one option)
Treat START as the D0 sample cycle: shift `in` and set `bit_count <= 1` in START. Feed START into the parity checker, and clear the parity TFF combinationally in IDLE instead of with the registered pulse (that pulse would clear the TFF during START). The reference copy in `dut_bugs/fixed_rtl/serial_dp.sv` (tagged `[FIX BUG-001]`) passes the full regression.
