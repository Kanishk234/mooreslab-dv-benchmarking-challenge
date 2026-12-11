#!/usr/bin/env bash
# Build once and run the regression.
#
#   scripts/regress.sh [RTL_DIR] [TAG]
#
# Every test in tests/directed.list runs with seed 1; every test in tests/random.list
# also runs once per seed in SEEDS (default "2 3 4 5"). Then, for each channel count in
# NCH_CONFIGS (default "1 2 4 15"; empty skips), a variant is built with +define+DMA_N_CH=<n>
# (tag <TAG>_nch<n>) and the directed list runs on it with seed 1, plus the random tests
# with the first seed. Exit status is non-zero if any test fails.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}"
TAG="${2:-${TAG:-baseline}}"
SEEDS="${SEEDS:-2 3 4 5}"
NCH_CONFIGS="${NCH_CONFIGS-1 2 4 15}"
list() { sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$ENTRY/tests/$1"; }

bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$TAG" || exit 2

pass=0; fail=0; failed=(); skipped=()
# Minimum channel count per test (test:min). A variant below the minimum skips the test:
#   dqfull  - fills the 8-deep descriptor queue with one start per channel (N_CH >= DESC_DEPTH)
#   arb, multi, glitch - floors of >= 5 arbitration waits / required arb_wait coverage need
#             several channels requesting together; 2 channels rarely collide
#   latched - keeps one channel busy while a second one is started (two distinct channels)
NEEDS_MINCH="${NEEDS_MINCH-dma_dqfull_test:8 dma_arb_test:4 dma_multi_test:4 dma_glitch_test:4 dma_latched_test:2}"
minch() { local e; for e in $NEEDS_MINCH; do [[ "${e%%:*}" == "$1" ]] && { echo "${e##*:}"; return; }; done; echo 1; }
runone() { if bash "$ENTRY/scripts/run.sh" "$1" "$2" "$3"; then pass=$((pass+1)); else fail=$((fail+1)); failed+=("$1:$2"); fi; }
for t in $(list directed.list); do runone "$t" 1 "$TAG"; done
for t in $(list random.list);   do for s in $SEEDS; do runone "$t" "$s" "$TAG"; done; done
first_seed="${SEEDS%% *}"
for n in $NCH_CONFIGS; do
  vt="${TAG}_nch$n"
  if ! DEFINES="${DEFINES:-} +define+DMA_N_CH=$n" bash "$ENTRY/scripts/build.sh" "$RTL_DIR" "$vt"; then
    fail=$((fail+1)); failed+=("build:$vt"); continue
  fi
  for t in $(list directed.list); do
    m=$(minch "$t")
    if (( n < m )); then echo "SKIP  $t ($vt: needs N_CH >= $m)"; skipped+=("$t:$vt"); continue; fi
    runone "$t" 1 "$vt"
  done
  for t in $(list random.list); do
    m=$(minch "$t")
    if (( n < m )); then echo "SKIP  $t ($vt: needs N_CH >= $m)"; skipped+=("$t:$vt"); continue; fi
    runone "$t" "$first_seed" "$vt"
  done
done
echo "=================================================="
VAR_TXT=""; [[ -n "$NCH_CONFIGS" ]] && VAR_TXT=" + variants {$NCH_CONFIGS}"
echo "REGRESSION [$TAG] RTL=$RTL_DIR N_CH=8$VAR_TXT : $pass passed, $fail failed"
for f in "${failed[@]}"; do echo "  failed: $f"; done
for f in "${skipped[@]}"; do echo "  skipped (not applicable): $f"; done
[[ $fail -eq 0 ]]
