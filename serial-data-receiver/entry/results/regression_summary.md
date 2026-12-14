# Local regression summary (serial_dp)

Regression, `mutate.sh`, `amb_check.sh`, `run_x4.sh` and `run_x4.sh --negative` and `seed_sweep.sh` (seeds 6–20) from GitHub Actions run 49172934685 on 2026-12-13 (`.github/workflows/regress.yml`, one job per stage, same toolchain as local; the fixed-RTL stage also supplied the seed 1–5 byte counts in `seed_sweep.txt`, and the shipped-RTL TS-10 result is the TS-10 run inside the shipped-RTL regression) with Verilator 5.049 + uvm-core 2020.3.1 (`UVM_NO_DPI`) and Icarus Verilog 14.0 (devel, oss-cad-suite 2026-06-29) for TS-10.
Each figure below was produced by the command beside it. Full logs are under `build/` (not shipped); the lines each figure rests on are copied into `results/evidence/` by `scripts/collect_evidence.sh` (per-run verdicts, first failing checks on the shipped RTL, SVA cover hit counts, FCOV lines, mutation and AMB-04 output).

## Pass/fail

| Command | DUT | Runs | Result |
|---|---|---|---|
| `bash scripts/regress.sh dut_bugs/fixed_rtl fixed` | reference-fixed RTL | 4 fully directed × seed 1, 5 directed × seeds 1–3, 2 random × seeds 1–5, TS-07d (external reset owner, seed 101), TS-10 (31 distinct runs) | **31 passed, 0 failed** |
| `bash scripts/regress.sh ../sample/rtl baseline` | shipped RTL | same 31 | **0 passed, 31 failed** (BUG-001 and BUG-003 in every run; BUG-002 where a parity error is followed by a frame) |
| `bash scripts/mutate.sh` | 12 single-fault mutants of fixed_rtl | 11 tests per mutant | **12 killed, 0 survived**; 12 of 12 also caught by the scoreboard alone with SVA and coverage muted (`+SB_ONLY`, `CHK-SB-*`, README table) |
| `bash scripts/run_x4.sh` | reference-fixed RTL, Icarus 4-state | TS-10 | **PASS on seeds 1–5** (`X4-SEED <n>: PASS`): pre-reset X seen, every expected byte received (40/40, 43/43, 41/41, 56/56, 38/38: directed phases plus 60 random items per seed), each at its exact `done` cycle (X4_TIME, 40/43/41/56/38 done cycles checked), zero X4_* failures; `serial_x_sva` zero A_KNOWN_DONE/DATA/HOLD failures, A_KNOWN_IN / A_KNOWN_RST fire 2–10 times per seed in the X windows (`results/evidence/x4.txt`) |
| TS-10 inside `bash scripts/regress.sh ../sample/rtl baseline` | shipped RTL | TS-10 | **FAIL** on every seed, as expected: X4_MODEL first (BUG-003, `out_byte` shifts after reset with no `done`), then X4_MODEL/X4_DATA on `done` timing and missing bytes (BUG-001/BUG-002; each phase alone 4/6, 0/2, 19/32 bytes); no X after reset (`results/evidence/x4.txt`) |
| `bash scripts/run_x4.sh --negative` | fixed RTL with M9 (reset does not clear `done`) | TS-10 | **caught** by A_KNOWN_DONE (the authored assertion), X4_KNOWN, X4_RST_DONE and X4_MODEL (3 model failures per seed, `TS10 model` lines in `x4.txt`) |
| `bash scripts/seed_sweep.sh` | reference-fixed RTL | 2 random tests × seeds 6–20 | **30 passed, 0 failed**: every required cover and the min_matches floor hold beyond the regression seeds (lowest valid-byte count TS-08 88, TS-09 825; `results/evidence/seed_sweep.txt`) |
| `bash scripts/amb_check.sh` | fixed RTL and fixed RTL + BUG-002 under both AMB-04 readings; fixed RTL + BUG-003 under both AMB-05 readings; fixed RTL under the MAS §12.1 10-cycle reading (AMB-02); fixed RTL and the BUG-001 datapath (M10) under the START-clock reading of AMB-01 (`+AMB01_START`) | 11 tests × 8 + `serial_b2b_test` | **as expected**: A 11/11 pass; B 6 fail; C the same 6 fail; D zero checker failures (one required-cover gate, WC_WAIT_EXIT, unreachable under that reading); E 11 fail, only the hold-rule checks (A_OUT_STABLE / CHK-SB-HOLD / CHK-SB-STABLE) fire; F 11/11 pass with `+AMB05_DONTCARE`; G `serial_b2b_test` with `+TPUT10_ASWRITTEN` fails with only TPUT10-ASWRITTEN firing (63 lines, no other check), so the 10-cycle figure is unsatisfiable by a spec-correct receiver (ISSUE-002); H all 11 fail on black-box checks with `+AMB01_START` on the fixed RTL; I zero black-box checker failures on M10 with `+AMB01_START +AMB05_DONTCARE` (4 required-cover gates only). See testplan §1.2. |

A run passes only with exit status 0, `TEST PASSED`, and no `%Error`. `TEST PASSED` requires zero UVM errors, zero SVA failures (counted through `serial_sva_pkg`), the per-test non-vacuity floor, no pending predictions at end of test, and every required SVA cover of that test hit (CHK-COVER-REQ).

## Assertion antecedent coverage

Union of the `SVA-COVER <label> hits=<n>` lines over the fixed-RTL regression: **38 of 38** cover labels in `sva/` hit at least once (`results/evidence/sva_covers.txt`).

## Functional coverage (`serial_random_test`, seed 1)

| Group | Samples | Local % |
|---|---|---|
| cg_frame | 1319 | 98.0 |
| cg_reset | 97 | 88.0 |
| cg_out | 888 | 100.0 |
| cg_glitch | 34 | 91.7 |
| cg_toggle | 3558 bit toggles over 888 dones | 100.0 |
| cg_rst_pin | 97 | 83.3 |
| cg_fsm (bound in `serial_dp`) | 23937 clocks, 23840 transitions, 1319 STOP decisions | 100.0 |

Outcome mix in that run: 888 valid, 209 parity error, 147 stop error, 75 both, 97 resets.
The percentages are from Verilator (`results/evidence/fcov.txt`, copied from the regression logs). cg_out, cg_fsm and cg_toggle reach 100% in this seed; cg_glitch closes in the union (TS-07c drives every glitch position), and cg_rst_pin too (its `next_edge` bin comes from TS-07's reset released for one edge). cg_frame and cg_reset close only in the union, since each now has one bin per ones-count and per data-bit reset position: the bin-level union over all fixed-RTL runs is 379/379, with every point at its declared goal-bin count (FCOV-BINCOUNT, 0 mismatches). Per-test sample counts are in the README and in `fcov.txt`.
