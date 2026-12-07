#!/usr/bin/env bash
# Build once and run the regression.
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Every test in tests/directed.list runs with seed 1; every test in tests/random.list
# also runs once per seed in SEEDS (default "2 3 4 5"). Then, for each channel count in
# NCH_CONFIGS (default "4"; empty skips), a variant is built with +define+DMA_N_CH=<n>
# (tag <TAG>_nch<n>) and the directed list runs on it with seed 1, plus the random tests
# with the first seed. Exit status is non-zero if any test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-2 3 4 5}"
NCH_CONFIGS="${NCH_CONFIGS-4}"
list() { sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$ENTRY/tests/$1"; }

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" || exit 2

pass=0; fail=0; failed=()
runone() { if bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$1:$2"); fi; }
for t in $(list directed.list); do runone "$t" 1 "$TAG"; done
for t in $(list random.list);   do for s in $SEEDS; do runone "$t" "$s" "$TAG"; done; done
first_seed="${SEEDS%% *}"
for n in $NCH_CONFIGS; do
  vt="${TAG}_nch$n"
  if ! DEFINES="${DEFINES:-} +define+DMA_N_CH=$n" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$vt"; then
    fail=$((fail+1)); failed+=("build:$vt"); continue
  fi
  for t in $(list directed.list); do runone "$t" 1 "$vt"; done
  for t in $(list random.list);   do runone "$t" "$first_seed" "$vt"; done
done
echo "=================================================="
VAR_TXT=""; [[ -n "$NCH_CONFIGS" ]] && VAR_TXT=" + variants {$NCH_CONFIGS}"
echo "REGRESSION [$TAG] RTL=$RTL_DIR N_CH=8$VAR_TXT : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
[[ $fail -eq 0 ]]
