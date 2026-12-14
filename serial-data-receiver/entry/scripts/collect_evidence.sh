#!/usr/bin/env bash
# collect_evidence.sh - extract the run evidence behind results/regression_summary.md from
# the simulator logs under build/ into small text files in results/evidence/ (shipped).
# Run after:  scripts/regress.sh (fixed + baseline), scripts/mutate.sh,
#             scripts/amb_check.sh | tee build/amb/summary.txt
# Every line is copied from a log; nothing is computed or edited beyond trimming and
# replacing the home directory with "~".
set -u
cd "$(dirname "$0")/.."
E=results/evidence
mkdir -p "$E"
# absolute paths (local checkout or CI runner) become paths relative to entry/
trim() { sed -e "s#[^ =]*/serial-data-receiver/entry/#./#g" -e "s#${HOME}#~#g" | cut -c1-1000; }

for tag in fixed baseline; do
  out="$E/regress_${tag}.txt"
  {
    echo "# scripts/regress.sh, tag '$tag': per-run verdicts (copied from build/reg_${tag/baseline/base}.out)"
    grep -a -E '^(PASS|FAIL) |^REGRESSION|^VERDICT-SPLIT TOTAL' "build/reg_${tag/baseline/base}.out" 2>/dev/null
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

# Per-test record (the simulator logs themselves are build outputs and are not shipped): for
# every fixed-RTL UVM run, its verdict line, scoreboard totals, stimulus totals, covergroup
# sample counts and the UVM severity counts, each copied from that run's log.
{
  echo "# Per-test record of every fixed-RTL UVM run (build/fixed/logs/*.log): verdict, [SB] totals, [DRV] totals,"
  echo "# [TIMCHK] timing-checker totals (tim:), [OUTCHK] output-checker totals (oc:),"
  echo "# FCOV sample counts and UVM severity counts, copied line by line from each log"
  for f in build/fixed/logs/*.log; do
    [[ -f $f ]] || continue
    echo "## $(basename "$f" .log)"
    grep -a -h -E 'TEST (PASSED|FAILED)' "$f" | tail -1 | sed -e 's/.*\[TEST\] /  verdict: /' -e 's/  */ /g'
    grep -a -h '\[SB\] predicted=' "$f" | tail -1 | sed 's/.*\[SB\] /  sb: /'
    grep -a -h -o 'VERDICT-SPLIT spec_unambiguous=.*' "$f" | tail -1 | sed 's/^/  /'
    grep -a -h '\[DRV\] items driven=' "$f" | tail -1 | sed 's/.*\[DRV\] /  drv: /'
    grep -a -h '\[TIMCHK\] dones=' "$f" | tail -1 | sed 's/.*\[TIMCHK\] /  tim: /'
    grep -a -h '\[OUTCHK\] samples=' "$f" | tail -1 | sed 's/.*\[OUTCHK\] /  oc: /'
    grep -a -h -o 'FCOV [^ ]* samples=[0-9]* pct=[0-9.]*' "$f" | sed -e 's/^/  /' -e 's/uvm_test_top\.env\.cov\.//' -e 's/tb_top\.dut\.u_fsm_cov\.//'
    echo "  $(grep -a -h -E '^UVM_(ERROR|WARNING|FATAL) :' "$f" | tr -s ' ' | paste -sd ' ' -)"
  done
} | trim > "$E/per_test.txt"

{
  echo "# SVA cover hits: union over build/fixed/logs/*.log (max hits per label)"
  grep -a -h -o -E 'SVA-COVER [A-Za-z0-9_]+ hits=[0-9]+' build/fixed/logs/*.log 2>/dev/null |
    awk '{split($3,h,"="); if (h[2] > m[$2]) m[$2] = h[2]; seen[$2] = 1}
         END {for (k in seen) printf "%-28s max_hits=%d\n", k, m[k]}' | sort
  echo
  echo "# Labels declared in sva/*.sv"
  grep -h -o -E 'SER_SVA_HIT\("[A-Z0-9_]+"\)' sva/*.sv | sed -E 's/.*"(.*)".*/\1/' | sort -u | paste -sd' ' - | fold -s -w 280
} | trim > "$E/sva_covers.txt"

{
  echo "# FCOV lines (sample counts and local percentages) per fixed-RTL log"
  for f in build/fixed/logs/*.log; do
    [[ -f $f ]] || continue
    echo "## $(basename "$f" .log)"
    # only the coverage lines themselves (FCOV / FCOV-HIST ...), not the "[FCOV] <count>"
    # rows of the UVM report-ID summary at the end of the log
    grep -a -h -o -E 'FCOV(-[A-Z]+)? [A-Za-z_].*' "$f" | sort -u || true
  done
} | trim > "$E/fcov.txt"

# Bin-level functional coverage union over every fixed-RTL run (each run writes its covergroup
# bins to build/fixed/logs/*.fcov; scripts/fcov_union.py sums them bin by bin, crosses included).
{
  echo "# Functional coverage, union over all fixed-RTL runs (bin level, every coverpoint and cross)"
  echo "# scripts/fcov_union.py build/fixed ; goal bins = all bins except illegal_bins / ignore_bins"
  python3 scripts/fcov_union.py build/fixed || echo "FCOV-UNION-STATUS: scripts/fcov_union.py exited non-zero (bin-count mismatch, see above)"
} | trim > "$E/fcov_union.txt"

# TS-10 (Icarus 4-state): every seed's summary, model match counts, per-phase verdicts, phase-3 item mix and verdict, each phase run alone, for the fixed RTL
# (regression log), the shipped RTL and the stand-alone x4 job (positive and M9 negative control).
{
  echo "# TS-10 per-seed results (scripts/run_x4.sh output in the regression logs and build/x4.out)"
  for f in build/fixed/logs/ts10_x4state.log build/baseline/logs/ts10_x4state.log build/x4.out; do
    [[ -f $f ]] || continue
    echo "## $f"
    grep -a -h -E 'TS10 (summary|model|coverage|verdict split|phase[1-3]|PASSED|FAILED)|X4-COV|X4-SEED|X4-PHASE|X4-SVA|X4_[A-Z_]+ FAILED|NEGATIVE CONTROL' "$f"
  done
} | trim > "$E/x4.txt"
[[ -f build/mutate.out ]] && { echo "# scripts/mutate.sh output (build/mutate.out)"; cat build/mutate.out; } | trim > "$E/mutation.txt"
[[ -f build/amb/summary.txt ]] && { echo "# scripts/amb_check.sh output (build/amb/summary.txt)"; cat build/amb/summary.txt; } | trim > "$E/amb_check.txt"
# Random-test seed sweep (scripts/seed_sweep.sh): verdicts for seeds 6..20 plus the predictor's
# valid-byte count of every random-test log, seeds 1-5 from the regression and 6-20 from the sweep,
# so the TS-08 / TS-09 min_matches floors (55 / 500) can be checked against every seed.
[[ -f build/sweep.out ]] && {
  echo "# scripts/seed_sweep.sh output (build/sweep.out)"
  grep -a -E '^(PASS|FAIL) |^SWEEP' build/sweep.out
  echo
  echo "# Predictor counts per log (last [PRED] line): fixed regression seeds 1-5, sweep seeds 6-20"
  for t in $(sed -e 's/#.*//' -e '/^\s*$/d' tests/random.list); do
    for f in build/fixed/logs/${t}_s*.log build/sweep/logs/${t}_s*.log; do
      [[ -f $f ]] || continue
      echo "$(basename "$f" .log): $(grep -a -o 'valid_bytes=.*' "$f" | tail -1)"
    done | sort -V
  done
} | trim > "$E/seed_sweep.txt"

ls -l "$E"
