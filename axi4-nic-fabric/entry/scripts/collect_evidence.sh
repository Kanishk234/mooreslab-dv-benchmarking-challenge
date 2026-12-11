#!/usr/bin/env bash
# collect_evidence.sh - extract the run evidence behind the README results from the simulator
# logs under build/ into small text files in results/evidence/ (shipped with the entry).
# Run after:  scripts/regress.sh dut_bugs/fixed_rtl fixed > build/reg_fixed.out
#             scripts/regress.sh ../sample/rtl baseline  > build/reg_base.out
#             scripts/mutate.sh                          > build/mutate.out
# Every line is copied from a log; nothing is computed or edited beyond trimming and
# replacing the home/runner directory with "~".
# The one exception is fcov_union.txt: the bin-level union of every run's covergroup bins per
# configuration (scripts/fcov_union.py sums the per-run Verilator coverage files and reports
# hit / legal bins and every unhit bin).
set -u
cd "$(dirname "$0")/.."
E=results/evidence
mkdir -p "$E"
trim() { sed -e "s#${HOME}#~#g" -e "s#/home/runner/work/[^ ]*/axi4-nic-fabric/entry/#./#g" | cut -c1-300; }

for tag in fixed baseline; do
  out="$E/regress_${tag}.txt"
  {
    echo "# scripts/regress.sh, tag '$tag': per-run verdicts (copied from build/reg_${tag/baseline/base}.out)"
    grep -a -E '^(PASS|FAIL) |^REGRESSION' "build/reg_${tag/baseline/base}.out" 2>/dev/null
    echo
    echo "# Final TEST line of every UVM log (build/$tag/logs/*.log)"
    for f in build/$tag/logs/*.log; do
      [[ -f $f ]] || continue
      v=$(grep -a -h -E 'TEST (PASSED|FAILED)' "$f" | tail -1 | sed 's/.*\] //')
      echo "$(basename "$f" .log): ${v:-no TEST line (the run stopped on a failing check; see below)}"
    done
    if [[ $tag == baseline ]]; then
      echo
      echo "# First two failing checks per failing log on the shipped RTL"
      for f in build/$tag/logs/*.log; do
        [[ -f $f ]] || continue
        grep -a -q -E 'UVM_ERROR @|UVM_ERROR [^:]*\[|%Error' "$f" || continue
        echo "## $(basename "$f" .log)"
        grep -a -h -E 'UVM_ERROR @|UVM_ERROR [^:]*\[|%Error' "$f" | grep -v 'UVM_ERROR :' | head -2
      done
    fi
  } | trim > "$out"
done

{
  echo "# FCOV lines (per-covergroup sample counts and local percentages) per fixed-RTL log"
  for f in build/fixed/logs/*.log; do
    [[ -f $f ]] || continue
    echo "## $(basename "$f" .log)"
    grep -a -h -E 'FCOV' "$f" | sed 's/.*\(FCOV\)/\1/' | sort -u
  done
} | trim > "$E/fcov.txt"

{
  echo "# SVA cover hits: union over build/fixed/logs/*.log (max hits per label, summed over bound instances)"
  grep -a -h -o -E 'SVA-COVER [A-Za-z0-9_]+ hits=[0-9]+' build/fixed/logs/*.log 2>/dev/null |
    awk '{split($3,h,"="); if (h[2] > m[$2]) m[$2] = h[2]; seen[$2] = 1}
         END {for (k in seen) printf "%-28s max_hits=%d\n", k, m[k]}' | sort
  echo
  echo "# Declared covers never hit in any fixed-RTL log"
  comm -23 <(grep -h -o -E '^ *A?C_[A-Za-z0-9_]+: *cover property' sva/*.sv | sed -E 's/^ *([A-Za-z0-9_]+):.*/\1/' | sort -u) \
           <(grep -a -h -o -E 'SVA-COVER [A-Za-z0-9_]+ hits=[1-9]' build/fixed/logs/*.log 2>/dev/null | awk '{print $2}' | sort -u)
  echo
  echo "# Per instance (SVA-COVER-AT: label, instance S<n>/M<n> or crossbar checker path; max hits over the logs)"
  grep -a -h -o -E 'SVA-COVER-AT [A-Za-z0-9_]+ [^ ]+ hits=[0-9]+' build/fixed/logs/*.log 2>/dev/null |
    awk '{split($4,h,"="); k=$2" "$3; if (h[2] > m[k]) m[k] = h[2]; seen[k] = 1}
         END {for (k in seen) {split(k,a," "); printf "%-28s %-40s max_hits=%d\n", a[1], a[2], m[k]}}' | sort
  echo
  echo "# Cover properties declared in sva/*.sv (antecedent and stall covers)"
  grep -h -o -E '^ *A?C_[A-Za-z0-9_]+: *cover property' sva/*.sv | sed -E 's/^ *([A-Za-z0-9_]+):.*/\1/' | sort -u | paste -sd' ' - | fold -s -w 280
} | trim > "$E/sva_covers.txt"

{
  echo "# Functional coverage, union over all runs of each fixed-RTL configuration (bin level)"
  echo "# scripts/fcov_union.py build/fixed ; legal bins = all bins except illegal_bins / ignore_bins"
  python3 scripts/fcov_union.py build/fixed
} | trim > "$E/fcov_union.txt"

[[ -f build/mutate.out ]] && { echo "# scripts/mutate.sh output (build/mutate.out)"; cat build/mutate.out; } | trim > "$E/mutation.txt"
[[ -f build/sweep.out ]] && { echo "# TS-09 seed sweep: scripts/sweep.sh dut_bugs/fixed_rtl (build/sweep.out)"; cat build/sweep.out; } | trim > "$E/sweep.txt"
[[ -f build/x4.out ]] && { echo "# TS-11 4-state X run: scripts/run_x4.sh dut_bugs/fixed_rtl (gating), then ../sample/rtl (informational) (build/x4.out)"; cat build/x4.out; } | trim > "$E/x4.txt"

ls -l "$E"
