#!/usr/bin/env bash
# collect_evidence.sh - (WRR; configurations are build/<tag>*/) extract the run evidence behind results/regression_summary.md from
# the simulator logs under build/ into small text files in results/evidence/ (shipped).
# Run after:  scripts/regress.sh (fixed + baseline), scripts/mutate.sh,
#             scripts/param_neg.sh > build/param_neg.out,
#             { scripts/formal.sh; scripts/formal.sh ../sample/rtl shipped; } > build/formal.out
# Every line is copied from a log; nothing is computed or edited beyond trimming and
# replacing the home directory with "~". The one exception is fcov_union.txt: the bin-level
# union of every run's covergroup bins per configuration (scripts/fcov_union.py sums the
# per-run Verilator coverage files and reports hit / legal bins and every unhit bin).
set -u
cd "$(dirname "$0")/.."
E=results/evidence
mkdir -p "$E"
# absolute paths (local checkout or CI runner) become paths relative to entry/
trim() { sed -e "s#[^ =]*/weighted-round-robin-arbiter/entry/#./#g" -e "s#${HOME}#~#g" | cut -c1-300; }

for tag in fixed baseline; do
  out="$E/regress_${tag}.txt"
  {
    echo "# scripts/regress.sh, tag '$tag': per-run verdicts (copied from build/reg_${tag/baseline/base}.out)"
    grep -a -E '^(PASS|FAIL) |^REGRESSION' "build/reg_${tag/baseline/base}.out" 2>/dev/null
    echo
    echo "# Final TEST line of every UVM log (build/${tag}*/logs/*.log)"
    for f in build/${tag}*/logs/*.log; do
      [[ -f $f ]] || continue
      v=$(grep -a -h -E 'TEST (PASSED|FAILED)|TS10 (PASSED|FAILED)|TS11' "$f" | tail -1 | sed 's/.*\[TEST\] //')
      echo "${f#build/}: ${v:-no TEST line (the run stopped on a failing check; see below)}"
    done
    if [[ $tag == baseline ]]; then
      echo
      echo "# First two failing checks per log on the shipped RTL"
      for f in build/${tag}*/logs/*.log; do
        [[ -f $f ]] || continue
        echo "## ${f#build/}"
        grep -a -h -E 'UVM_ERROR @|%Error|FAILED:' "$f" | head -2
      done
    fi
  } | trim > "$out"
done

{
  echo "# SVA cover hits: union over build/fixed*/logs/*.log (max hits per label; LABEL[i] = per-requestor hits of a generate-loop cover)"
  grep -a -h -o -E 'SVA-COVER [A-Za-z0-9_]+(\[[0-9]+\])? hits=[0-9]+' build/fixed*/logs/*.log 2>/dev/null |
    awk '{split($3,h,"="); if (h[2] > m[$2]) m[$2] = h[2]; seen[$2] = 1}
         END {for (k in seen) printf "%-28s max_hits=%d\n", k, m[k]}' | sort
  echo
  echo "# Labels declared in sva/*.sv"
  grep -h -o -E 'sva_hit\("[A-Z0-9_]+"\)' sva/*.sv | sed -E 's/.*"(.*)".*/\1/' | sort -u | paste -sd' ' - | fold -s -w 280
} | trim > "$E/sva_covers.txt"

{
  echo "# FCOV lines (sample counts and local percentages) per fixed-RTL log"
  for f in build/fixed*/logs/*.log; do
    [[ -f $f ]] || continue
    echo "## ${f#build/}"
    grep -a -h -E 'FCOV' "$f" | sed 's/.*\(FCOV\)/\1/' | sort -u
  done
} | trim > "$E/fcov.txt"

{
  echo "# Functional coverage, union over all runs of each fixed-RTL configuration (bin level)"
  echo "# scripts/fcov_union.py build/fixed*/ ; legal bins = all bins except illegal_bins / ignore_bins"
  python3 scripts/fcov_union.py build/fixed*/
} | trim > "$E/fcov_union.txt"

[[ -f build/mutate.out ]] && { echo "# scripts/mutate.sh output (build/mutate.out)"; cat build/mutate.out; } | trim > "$E/mutation.txt"
[[ -f build/param_neg.out ]] && { echo "# scripts/param_neg.sh output (TS-11, build/param_neg.out)"; cat build/param_neg.out; } | trim > "$E/param_neg.txt"
{ echo "# scripts/amb_switch.sh output, run by scripts/regress.sh on each RTL (testplan §1.5 W-01..W-03)"
  for tag in fixed baseline; do [[ -f build/$tag/amb_switch.out ]] && { echo "## RTL tag: $tag"; cat build/$tag/amb_switch.out; }; done; } | trim > "$E/amb_switch.txt"
[[ -f build/formal.out ]] && { echo "# scripts/formal.sh output (WB_SYNC_RST_F, fixed then shipped RTL; build/formal.out)"; cat build/formal.out; } | trim > "$E/formal.txt"

ls -l "$E"
