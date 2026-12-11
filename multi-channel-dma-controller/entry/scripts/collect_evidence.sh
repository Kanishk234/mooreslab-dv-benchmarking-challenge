#!/usr/bin/env bash
# collect_evidence.sh - extract the run evidence behind results/regression_summary.md from
# the simulator logs under build/ into small text files in results/evidence/ (shipped).
# Run after:  scripts/regress.sh (fixed + baseline), scripts/mutate.sh,
#             (the DMA stage tees them to build/reg_fixed.out, build/reg_base.out, build/mutate.out;
#             the N_CH = 1/2/4/15 variant runs inside the fixed regression, tags fixed_nch<n>)
# Every line is copied from a log; nothing is computed or edited beyond trimming and
# replacing the home directory with "~".
# The one exception is fcov_union.txt: the bin-level union of every run's covergroup bins per
# configuration (scripts/fcov_union.py sums the per-run Verilator coverage files and reports
# hit / legal bins and every unhit bin).
set -u
cd "$(dirname "$0")/.."
E=results/evidence
mkdir -p "$E"
# absolute paths (local checkout or CI runner) become paths relative to entry/
trim() { sed -e "s#[^ =]*/multi-channel-dma-controller/entry/#./#g" -e "s#${HOME}#~#g" | cut -c1-300; }

VARIANTS=$(cd build 2>/dev/null && ls -d fixed_nch* 2>/dev/null | sort -V)
for tag in fixed $VARIANTS baseline; do
  out="$E/regress_${tag}.txt"
  {
    echo "# scripts/regress.sh, tag '$tag': per-run verdicts (copied from the regression output)"
    src="build/reg_${tag/baseline/base}.out"
    if [[ $tag == fixed_nch* ]]; then
      # run.sh prints no tag on PASS lines, so the variant's verdicts come from its own logs below;
      # the variant's SKIP lines and the combined summary come from the fixed regression output
      grep -a -E "^SKIP .*$tag:|^REGRESSION" build/reg_fixed.out 2>/dev/null
    else
      grep -a -E '^(PASS|FAIL) |^REGRESSION' "$src" 2>/dev/null
    fi
    echo
    echo "# Final TEST line of every UVM log (build/$tag/logs/*.log)"
    for f in build/$tag/logs/*.log; do
      [[ -f $f ]] || continue
      v=$(grep -a -h -E 'TEST (PASSED|FAILED)|TS10 (PASSED|FAILED)' "$f" | tail -1 | sed 's/.*\[TEST\] //')
      echo "$(basename "$f" .log): ${v:-no TEST line (the run stopped on a failing check; see below)}"
    done
    if [[ $tag == baseline ]]; then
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
  # A label may carry an instance suffix ("C_BUF_FULL data_fifo"); it stays part of the label.
  grep -a -h -o -E 'SVA-COVER C_[A-Za-z0-9_]+( [a-z_]+)? hits=[0-9]+' build/fixed/logs/*.log 2>/dev/null |
    sed -E 's/^SVA-COVER //; s/ hits=/|/' |
    awk -F'|' '{if ($2 + 0 > m[$1] + 0) m[$1] = $2 + 0; seen[$1] = 1}
         END {for (k in seen) printf "%-28s max_hits=%d\n", k, m[k]}' | sort
  echo
  echo "# Declared in sva/*.sv but hit in no run (declared, 0 hits; reason for each in testplan.md §4.1)"
  comm -23 <(grep -h -o -E '^ *C_[A-Z0-9_]+: *cover property' sva/*.sv | sed -E 's/^ *([A-Z0-9_]+):.*/\1/' | sort -u) \
           <(grep -a -h -o -E 'SVA-COVER C_[A-Za-z0-9_]+' build/fixed/logs/*.log 2>/dev/null | sed 's/^SVA-COVER //' | sort -u) |
    paste -sd' ' -
  echo
  echo "# Cover properties declared in sva/*.sv"
  grep -h -o -E '^ *C_[A-Z0-9_]+: *cover property' sva/*.sv | sed -E 's/^ *([A-Z0-9_]+):.*/\1/' | sort -u | paste -sd' ' - | fold -s -w 280
} | trim > "$E/sva_covers.txt"

{
  echo "# FCOV lines (sample counts and local percentages) per fixed-RTL log"
  for f in build/fixed/logs/*.log; do
    [[ -f $f ]] || continue
    echo "## $(basename "$f" .log)"
    grep -a -h -E 'FCOV' "$f" | sed 's/.*\(FCOV\)/\1/' | sort -u
  done
} | trim > "$E/fcov.txt"

{
  echo "# Functional coverage, union over all runs of each fixed-RTL configuration (bin level)"
  echo "# scripts/fcov_union.py build/fixed ; goal bins = all bins except illegal_bins / ignore_bins (incl. cov/fcov_exclusions.txt)"
  python3 scripts/fcov_union.py build/fixed
} | trim > "$E/fcov_union.txt"

[[ -f build/mutate.out ]] && { echo "# scripts/mutate.sh output (build/mutate.out)"; cat build/mutate.out; } | trim > "$E/mutation.txt"

ls -l "$E"
