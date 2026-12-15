#!/usr/bin/env bash
# TS-10: 4-state X/reset sign-off on Icarus Verilog (REQ-OUT-03).
#
#   scripts/run_x4.sh [RTL_DIR]      run tests/x4state/serial_x4_tb.sv against RTL_DIR
#                                    (default dut_bugs/fixed_rtl), once per seed in X4_SEEDS
#                                    (default "1 2 3 4 5", phase 3 random items); every seed must pass,
#                                    and then each phase alone on the first seed (+X4_PHASES=1/2/4,
#                                    "X4-PHASE <n>: PASS"), so a failure is attributed to one phase
#   scripts/run_x4.sh --negative     negative control: mutant M9 (reset does not clear done)
#                                    applied to a copy of fixed_rtl; TS-10 must FAIL
#
# Exit status: 0 when the outcome is the expected one (pass, or fail for --negative).
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${BUILD_ROOT:-$ENTRY/build}/x4"
mkdir -p "$OUT"
NEG=0
if [[ "${1:-}" == "--negative" ]]; then NEG=1; shift; fi
RTL="${1:-$ENTRY/dut_bugs/fixed_rtl}"

if [[ $NEG -eq 1 ]]; then
  M="$OUT/m9_rtl"; rm -rf "${M:?}"; mkdir -p "$M"; cp "$RTL"/*.sv "$M"/
  # same edit as M9 in scripts/mutate.sh
  sed -i "s/^            done        <= 1'b0;/            ;/" "$M/serial_dp.sv"
  grep -q "^            done        <= 1'b0;" "$M/serial_dp.sv" && { echo "M9 edit not applied"; exit 2; }
  RTL="$M"
fi

# sva/serial_x_sva.sv and the TS-10 checker are compiled in as well (SER_NO_BIND: the bench
# instantiates both).
iverilog -g2012 -DSER_NO_BIND -I "$ENTRY/sva" -o "$OUT/sim" "$ENTRY/tests/x4state/serial_x4_tb.sv" \
  "$ENTRY/tests/x4state/serial_x4_checker.sv" \
  "$ENTRY/sva/serial_x_sva.sv" "$RTL/parity.sv" "$RTL/serial_dp.sv" \
  > "$OUT/build.log" 2>&1 || { cat "$OUT/build.log"; exit 2; }
# Verdict per seed: the bench's own checks (TS10 PASSED), no output X assertion from
# serial_x_sva, each input rule fired in the deliberate X windows (so it is live, not
# vacuous), and every TS-10 coverage bin (COV-X4-*, "TS10 coverage: N/N bins hit") hit.
# The run passes only if every seed passes.
res=pass
SEEDS="${X4_SEEDS:-1 2 3 4 5}"
for s in $SEEDS; do
  LOG="$OUT/run_s$s.log"
  vvp -n "$OUT/sim" +X4_SEED=$s > "$LOG" 2>&1
  # First 16 detail lines (phase results and any check failures), then the verdict lines, which
  # are always printed so a long failure list cannot push them out.
  V='TS10 (coverage|model|summary|verdict split|PASSED|FAILED)'
  grep -E "X4_|TS10|SVA-COVER" "$LOG" | grep -v -E "$V" | head -16 | sed "s/^/[seed $s] /"
  grep -E "$V" "$LOG" | grep -v "TS10 coverage" | sed "s/^/[seed $s] /"
  grep -E "^X4-COV |^X4-COV-ILLEGAL |^FCOV |TS10 coverage" "$LOG" | sed "s/^/[seed $s] /"
  cov_ok=0; grep -q -E "TS10 coverage: ([0-9]+)/\1 bins hit" "$LOG" && grep -q "line_x_no_reset hits=0 " "$LOG" && cov_ok=1
  n_out=$(grep -c -E "%Error: .* A_KNOWN_(DONE|DATA|HOLD|PRE):" "$LOG")
  n_in=$(grep -c -E "%Error: .* A_KNOWN_IN:" "$LOG")
  n_rst=$(grep -c -E "%Error: .* A_KNOWN_RST:" "$LOG")
  echo "X4-SVA seed $s: serial_x_sva on Icarus: A_KNOWN_DONE/DATA/HOLD/PRE failures=$n_out (must be 0), A_KNOWN_IN fired=$n_in, A_KNOWN_RST fired=$n_rst (each must be >= 1, X windows)"
  [[ $cov_ok -eq 1 ]] || echo "X4-COV seed $s: coverage goal missed (every COV-X4 bin must be hit and the illegal line_x_no_reset counter must be 0)"
  if grep -q "TS10 PASSED" "$LOG" && [[ $n_out -eq 0 && $n_in -ge 1 && $n_rst -ge 1 && $cov_ok -eq 1 ]]; then
    echo "X4-SEED $s: PASS"
  else
    echo "X4-SEED $s: FAIL"; res=fail
  fi
done
cp "$OUT/run_s${SEEDS%% *}.log" "$OUT/run.log" 2>/dev/null || true
# Each phase on its own (power-up reset + that phase only), first seed: its own verdict line and
# no output X assertion. Not for --negative, whose verdict is the all-phase run above.
if [[ $NEG -eq 0 ]]; then
  s1="${SEEDS%% *}"
  for ph in 1 2 3; do
    LOG="$OUT/run_p$ph.log"
    vvp -n "$OUT/sim" +X4_SEED=$s1 +X4_PHASES=$((1 << (ph - 1))) > "$LOG" 2>&1
    grep -E "TS10 phase$ph (PASSED|FAILED)|TS10 summary|TS10 coverage" "$LOG" | sed "s/^/[phase $ph alone] /"
    n_out=$(grep -c -E "%Error: .* A_KNOWN_(DONE|DATA|HOLD|PRE):" "$LOG")
    if grep -q "TS10 phase$ph PASSED" "$LOG" && grep -q "TS10 PASSED" "$LOG" && [[ $n_out -eq 0 ]]; then
      echo "X4-PHASE $ph: PASS"
    else
      echo "X4-PHASE $ph: FAIL"; res=fail
    fi
  done
fi
if [[ $NEG -eq 1 ]]; then
  [[ $res == fail ]] && { echo "NEGATIVE CONTROL: M9 caught by TS-10 (expected)"; exit 0; }
  echo "NEGATIVE CONTROL: M9 NOT caught"; exit 1
fi
[[ $res == pass ]]
