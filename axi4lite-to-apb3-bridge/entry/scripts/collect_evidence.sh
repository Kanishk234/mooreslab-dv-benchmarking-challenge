#!/usr/bin/env bash
# collect_evidence.sh - extract the run evidence behind results/regression_summary.md from
# the simulator logs under build/ into small text files in results/evidence/ (shipped).
# Run after:  scripts/regress.sh (fixed + baseline), SB_ONLY=1 scripts/mutate.sh > build/mutate_sb.out,
#             scripts/mutate.sh > build/mutate.out
# Every line is copied from a log; nothing is computed or edited beyond trimming and
# replacing the home directory with "~". The one exception is fcov_union.txt: the bin-level
# union of every run's covergroup bins per configuration (scripts/fcov_union.py sums the
# per-run Verilator coverage files and reports hit / legal bins and every unhit bin).
set -u
cd "$(dirname "$0")/.."
E=results/evidence
mkdir -p "$E"
# absolute paths (local checkout or CI runner) become paths relative to entry/
trim() { sed -e "s#[^ =]*/axi4lite-to-apb3-bridge/entry/#./#g" -e "s#${HOME}#~#g" | cut -c1-300; }

for tag in fixed dw64 baseline baseline_dw64; do
  out="$E/regress_${tag}.txt"
  {
    echo "# scripts/regress.sh, tag '$tag': per-run verdicts (copied from build/reg_${tag/baseline/base}.out)"
    grep -a -E '^(PASS|FAIL) |^REGRESSION' "build/reg_${tag/baseline/base}.out" 2>/dev/null
    echo
    echo "# Final TEST line of every UVM log (build/$tag/logs/*.log)"
    for f in build/$tag/logs/*.log; do
      [[ -f $f ]] || continue
      v=$(grep -a -h -E 'TEST (PASSED|FAILED)|TS10 (PASSED|FAILED)' "$f" | tail -1 | sed 's/.*\[TEST\] //')
      echo "$(basename "$f" .log): ${v:-no TEST line (the run stopped on a failing check; see below)}"
    done
    if [[ $tag == baseline* ]]; then
      echo
      echo "# First two failing checks per log on the shipped RTL"
      for f in build/$tag/logs/*.log; do
        [[ -f $f ]] || continue
        echo "## $(basename "$f" .log)"
        grep -a -h -E 'UVM_ERROR @|%Error|FAILED:' "$f" | head -2
      done
    fi
  } | trim > "$out"
done

{
  echo "# SVA cover hits: union over build/fixed/logs/*.log (max hits per label)"
  grep -a -h -o -E 'SVA-COVER [A-Za-z0-9_]+ hits=[0-9]+' build/fixed/logs/*.log 2>/dev/null |
    awk '{split($3,h,"="); if (h[2] > m[$2]) m[$2] = h[2]; seen[$2] = 1}
         END {for (k in seen) printf "%-28s max_hits=%d\n", k, m[k]}' | sort
  echo
  echo "# Cover properties declared in sva/*.sv"
  grep -h -o -E '^ *C_[A-Z0-9_]+: *cover property' sva/*.sv | sed -E 's/^ *([A-Z0-9_]+):.*/\1/' | sort -u | paste -sd' ' - | fold -s -w 280
} | trim > "$E/sva_covers.txt"

{
  echo "# FCOV lines per fixed-RTL log: sample counts per covergroup, and FCOV-GOAL goal-only bin percentages of that run"
  for f in build/fixed/logs/*.log; do
    [[ -f $f ]] || continue
    echo "## $(basename "$f" .log)"
    grep -a -h -E 'FCOV' "$f" | sed 's/.*\(FCOV\)/\1/' | sort -u
  done
} | trim > "$E/fcov.txt"

{
  echo "# Functional coverage, union over all runs of each fixed-RTL configuration (bin level)"
  echo "# scripts/fcov_union.py build/fixed build/dw64 ; goal bins = all bins except illegal_bins / ignore_bins (incl. cov/fcov_exclusions.txt)"
  python3 scripts/fcov_union.py build/fixed build/dw64
} | trim > "$E/fcov_union.txt"

{
  echo "# Scoreboard comparisons per check, summed over every fixed-RTL run (SB-CHECKS lines)"
  for d in build/fixed build/dw64; do
    echo "## configuration $d"
    grep -a -h -o 'SB-CHECKS comparisons per check:.*' $d/logs/*.log 2>/dev/null |
      sed 's/.*check://' | tr ' ' '\n' | awk -F= 'NF == 2 {n[$1] += $2} END {for (k in n) printf "%-22s %d\n", k, n[k]}' | sort
  done
} | trim > "$E/sb_checks.txt"

# machine-readable per-test status of every regression (scripts/regress.sh writes build/TAG/status.jsonl)
for tag in fixed dw64 baseline baseline_dw64; do
  [[ -f build/$tag/status.jsonl ]] && trim < "build/$tag/status.jsonl" > "$E/status_${tag}.jsonl"
done

[[ -f build/mutate.out ]] && { echo "# scripts/mutate.sh output (build/mutate.out)"; cat build/mutate.out; } | trim > "$E/mutation.txt"
[[ -f build/quiet.out ]] && { echo "# quiet-PSLVERR build: scripts/run_quiet.sh dut_bugs/fixed_rtl (M_PSLVERR_QUIET enabled) (build/quiet.out)"; cat build/quiet.out; } | trim > "$E/quiet.txt"
[[ -f build/x4.out ]] && { echo "# TS-11 4-state X run: scripts/run_x4.sh dut_bugs/fixed_rtl (gating), then ../sample/rtl (informational: BUG-001) (build/x4.out)"; cat build/x4.out; } | trim > "$E/x4.txt"
[[ -f build/mutate_sb.out ]] && { echo "# SB_ONLY=1 scripts/mutate.sh output (build/mutate_sb.out): assertions compiled silent (+define+BR_SVA_MUTE), kills counted from scoreboard [CHK-*] errors only"; cat build/mutate_sb.out; } | trim > "$E/mutation_sb_only.txt"

ls -l "$E"
