#!/usr/bin/env bash
# Build and run the regression in every DUT configuration (MAS §3/§15: N power of two, 4..64;
# PRIORITY_W = 4, CREDIT_W = 8):
#   <TAG>      N=32 (MAS default)     directed (seed 1) + random x SEEDS
#   <TAG>_n4   N=4  (smallest)        directed (seed 1) + random x SEEDS   (full list)
#   <TAG>_n8   N=8                    directed (seed 1) + random x SEEDS
#   <TAG>_n16  N=16                   directed (seed 1) + random x SEEDS
#   <TAG>_n64  N=64 (largest)         directed (seed 1) + random x SEEDS
#   <TAG>_n8_pw2 / <TAG>_n8_pw5   N=8 with PRIORITY_W = 2 / 5 (CREDIT_W = 8)
#                                 directed (seed 1) + random x SEEDS: weight width corners
#   <TAG>_n8_pw4_cw5              N=8, PRIORITY_W=4, CREDIT_W=5: the tightest legal credit
#                                 width (largest refill 2^PW = 16 needs PW+1 bits, MAS §6.2)
#   <TAG>_n64_pw5_cw16            N=64, PRIORITY_W=5, CREDIT_W=16: widest weight at the largest
#                                 N with a credit counter wider than the default
#   <TAG>_n32_pw2_cw8             N=32, PRIORITY_W=2: a non-default weight width at a second N
#                                 (all three: directed (seed 1) + random x SEEDS)
#   Every configuration runs each random test over SEEDS (>= 3 seeds per configuration).
#   Hybrid tests (tests/hybrid.list: TS-03..TS-06, directed scaffolding with random weights,
#   loads and ack patterns) run over SEEDS on N=32 and N=4, like the random tests.
#   On N=32 and N=4, each bundled sub-scenario also runs on its own (TS-01a..e via +SCENARIO,
#   the seven TS-07 corners via +CORNER; seed 1, 12 runs per configuration). The test scopes
#   its floors and CHK-COVER events to the selected scenario, so each run passes or fails on
#   its own. Logs: logs/<test>_<scenario>.log.
#   then TS-10 (4-state X sign-off, scripts/run_x4.sh) when iverilog is on PATH
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Environment: SEEDS (default "1 2 3"), CONFIGS (default "32 4 8 16 64"),
# JOBS (default 1): number of UVM test runs executed in parallel once every configuration is
# built (builds stay sequential: each Verilator build already uses every core, and parallel
# builds can exhaust memory). Results and logs are the same as a JOBS=1 run.
# PW_CONFIGS (default "1 2 3 5", N=8), CW_CONFIGS (default "8:4:5 64:5:16 32:2:8" as N:PW:CW) to run a
# subset; PW_CONFIGS="" / CW_CONFIGS="" skip them.
# Exit status is non-zero if any build or test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-1 2 3}"
CONFIGS="${CONFIGS-32 4 8 16 64}"
PW_CONFIGS="${PW_CONFIGS-1 2 3 5}"
CW_CONFIGS="${CW_CONFIGS-8:4:5 64:5:16 32:2:8}"
cw_tag() { local n pw cw; IFS=: read -r n pw cw <<< "$1"; echo "${TAG}_n${n}_pw${pw}_cw${cw}"; }
list() { sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$ENTRY/tests/$1"; }
tag_of() { if [[ "$1" == 32 ]]; then echo "$TAG"; else echo "${TAG}_n$1"; fi; }

for n in $CONFIGS; do
  DEFINES="+define+WRR_N=$n" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$(tag_of "$n")" || exit 2
done
for pw in $PW_CONFIGS; do
  DEFINES="+define+WRR_N=8 +define+WRR_PRIORITY_W=$pw" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "${TAG}_n8_pw$pw" || exit 2
done
for c in $CW_CONFIGS; do
  IFS=: read -r cn cpw ccw <<< "$c"
  DEFINES="+define+WRR_N=$cn +define+WRR_PRIORITY_W=$cpw +define+WRR_CREDIT_W=$ccw"     bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$(cw_tag "$c")" || exit 2
done

pass=0; fail=0; failed=()
JOBS="${JOBS:-1}"
QUEUE="$(mktemp)"; trap 'rm -f "$QUEUE"' EXIT
# runone/runscn run a test now (JOBS=1) or queue it for the parallel pass (JOBS>1)
runone() {
  if [[ $JOBS -gt 1 ]]; then echo "bash '$ENTRY/scripts/run.sh' $1 $2 $3" >> "$QUEUE"; return; fi
  if bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$3:$1:$2"); fi; }
for n in $CONFIGS; do
  T="$(tag_of "$n")"
  case "$n" in 32|4) RS="$SEEDS";; *) RS="1";; esac   # hybrid (directed-scaffold) seeds
  for t in $(list directed.list); do
    if grep -qx "$t" <(list hybrid.list); then for s in $RS; do runone "$t" "$s" "$T"; done
    else runone "$t" 1 "$T"; fi
  done
  for t in $(list random.list);   do for s in $SEEDS; do runone "$t" "$s" "$T"; done; done
done
# Single-scenario runs (TS-01a..e, TS-07 corners, TS-09a..d) on N=32 and N=4
runscn() {
  if [[ $JOBS -gt 1 ]]; then echo "RUN_NAME=$1_$3 bash '$ENTRY/scripts/run.sh' $1 1 $2 $4" >> "$QUEUE"; return; fi
  if RUN_NAME="$1_$3" bash "$ENTRY/scripts/run.sh" "$1" 1 "$2" "$4"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$2:$1:$3"); fi; }
for n in $CONFIGS; do
  case "$n" in 32|4) ;; *) continue;; esac
  T="$(tag_of "$n")"
  for s in A B C D E; do runscn wrr_smoke_test "$T" "$s" "+SCENARIO=$s"; done
  for c in idle_ack single wrap all_req long_idle held load_classes; do runscn wrr_corner_test "$T" "$c" "+CORNER=$c"; done
  for w in a b c d; do runscn wrr_worst_wait_test "$T" "$w" "+WORST=$w"; done
done
for pw in $PW_CONFIGS; do
  T="${TAG}_n8_pw$pw"
  for t in $(list directed.list); do runone "$t" 1 "$T"; done
  for t in $(list random.list);   do for s in $SEEDS; do runone "$t" "$s" "$T"; done; done
done
for c in $CW_CONFIGS; do
  T="$(cw_tag "$c")"
  for t in $(list directed.list); do runone "$t" 1 "$T"; done
  for t in $(list random.list);   do for s in $SEEDS; do runone "$t" "$s" "$T"; done; done
done
if [[ $JOBS -gt 1 ]]; then   # parallel pass: every queued run, JOBS at a time; one PASS/FAIL line each
  RES="$(mktemp)"
  xargs -P "$JOBS" -I{} bash -c '{}' < "$QUEUE" > "$RES" 2>&1
  cat "$RES"
  pass=$((pass + $(grep -c '^PASS ' "$RES")))
  nf=$(grep -c '^FAIL ' "$RES"); fail=$((fail + nf))
  while read -r _ t sd tg _; do failed+=("${tg}:${t}:${sd}"); done < <(grep '^FAIL ' "$RES")
  [[ $(( $(grep -c '^PASS ' "$RES") + nf )) -eq $(wc -l < "$QUEUE") ]] || { fail=$((fail+1)); failed+=("parallel pass: result count != queued runs"); }
  rm -f "$RES"
fi
# X4=0 skips TS-10 (used by the CI shards other than N=32, so TS-10 runs once per regression)
if [[ "${X4:-1}" != 1 ]]; then
  :
elif command -v iverilog > /dev/null; then
  X4LOG="$ENTRY/build/$TAG/logs"; mkdir -p "$X4LOG"
  if bash "$ENTRY/scripts/run_x4.sh" "$RTL_DIR" > "$X4LOG/ts10_x4state.log" 2>&1; then
    pass=$((pass+1)); echo "PASS  ts10_x4state (Icarus 4-state) [$TAG]"
  else
    fail=$((fail+1)); failed+=("TS-10:x4state"); echo "FAIL  ts10_x4state (Icarus 4-state) [$TAG]  log=$X4LOG/ts10_x4state.log"
  fi
  # TS-10 negative control (always on the fixed RTL with the pointer reset removed): exit 0 = caught
  if bash "$ENTRY/scripts/run_x4.sh" --negative > "$X4LOG/ts10_x4state_negative.log" 2>&1; then
    pass=$((pass+1)); echo "PASS  ts10_x4state_negative (fault caught) [$TAG]"
  else
    fail=$((fail+1)); failed+=("TS-10:x4state-negative"); echo "FAIL  ts10_x4state_negative (fault NOT caught) [$TAG]  log=$X4LOG/ts10_x4state_negative.log"
  fi
else
  # TS-10 is the only 4-state closure of the X/reset rules, so a missing simulator is a NOT-RUN
  # that fails the regression rather than a silent skip.
  fail=$((fail+1)); failed+=("TS-10:NOT-RUN (iverilog not on PATH)"); echo "NOT-RUN  ts10_x4state: iverilog not on PATH (counted as a failure)"
fi
# TS-11 parameter negatives: illegal configurations must be rejected by CHK-PARAM (exit 0 = all rejected)
if [[ "${NEGATIVES:-1}" == 1 ]]; then
  if bash "$ENTRY/scripts/param_neg.sh" "$RTL_DIR"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("TS-11:param_neg"); fi
fi
# Spec-reading switches (testplan §1.5 W-01..W-03): each switch builds the other answer to an
# ambiguous MAS clause and must fail this RTL only on its documented checks. Run on both RTLs so
# the shipped RTL is reported under both readings (results/evidence/amb_switch.txt).
if [[ "${AMB_SWITCH:-1}" == 1 ]]; then
  mkdir -p "$ENTRY/build/$TAG"
  if bash "$ENTRY/scripts/amb_switch.sh" "$RTL_DIR" > "$ENTRY/build/$TAG/amb_switch.out" 2>&1; then
    pass=$((pass+1)); echo "PASS  amb_switch (3 spec-reading switches) [$TAG]"
  else
    fail=$((fail+1)); failed+=("AMB-SWITCH"); echo "FAIL  amb_switch [$TAG]  log=$ENTRY/build/$TAG/amb_switch.out"
  fi
fi
echo "=================================================="
extras=""; [[ "${X4:-1}" == 1 ]] && extras+=" +TS-10(+neg)"; [[ "${NEGATIVES:-1}" == 1 ]] && extras+=" +TS-11"; [[ "${AMB_SWITCH:-1}" == 1 ]] && extras+=" +AMB-SWITCH"
echo "REGRESSION [$TAG] RTL=$RTL_DIR configs=N{$CONFIGS} PW{$PW_CONFIGS}@N8 CW{$CW_CONFIGS}${extras} : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
