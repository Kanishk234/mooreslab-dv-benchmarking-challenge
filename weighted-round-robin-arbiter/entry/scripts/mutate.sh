#!/usr/bin/env bash
# Mutation testing: shows the checks catch faults. Each mutant is one edit applied to a
# copy of dut_bugs/fixed_rtl (the shipped RTL and fixed_rtl are never modified). A
# mutant is "killed" if at least one of the tests in TESTS fails on it.
#
#   scripts/mutate.sh            # all mutants
#   MUTANTS="M02 M05" scripts/mutate.sh
#   MATRIX=1 scripts/mutate.sh   # run every test on every mutant (per-test kill matrix)
#
# M01 undoes the BUG-001 fix, so it also shows the reported RTL bug is caught on its own.
# Each killed row also lists the scoreboard (CHK-*) errors and illegal coverage bins that
# fired in the killing test. run.sh keeps simulating after an assertion failure
# (+verilator+error+limit+1000), so this column shows whether the transaction-level checker
# catches the fault on its own, independently of the SVA that may have failed first.
# The table is split on "|", so a literal | inside a pattern is written \x7c.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${BUILD_ROOT:-$ENTRY/build}/mutants"
TESTS="${TESTS:-wrr_smoke_test wrr_weight_sweep_test wrr_saturate_test wrr_backpressure_test wrr_prio_update_test wrr_reset_test wrr_corner_test wrr_worst_wait_test wrr_random_test}"

# id | file | perl substitution (applied with -0pi) | description
read -r -d '' TABLE <<'TBL'
M01|weighted_round_robin.sv|s/always_ff \@\(posedge clk\) begin   \/\/ \[FIX BUG-001\][^\n]*/always_ff \@(posedge clk or posedge rst) begin/|BUG-001 back: asynchronous reset
M02|weighted_round_robin.sv|s/if \(\(req\[idx\] == 1'b1\) && \(credit_r\[idx\] != 0\)\)/if (req[idx] == 1'b1)/|grant ignores remaining credit
M03|weighted_round_robin.sv|s/pointer_n = \(idx \+ 1\) % N;/pointer_n = idx;/|round-robin pointer stays on the winner
M04|weighted_round_robin.sv|s/credit_n\[index\] = prio_current\[index\] \+ 1;/credit_n[index] = prio_current[index];/|replenished credit one short of weight + 1
M05|weighted_round_robin.sv|s/credit_n\[index\] = credit_r\[index\] - 1'b1;/credit_n[index] = credit_r[index];/|credit not consumed by a grant
M06|weighted_round_robin.sv|s/if \(ack \x7c\x7c \(gnt_w == 0\)\) begin/if (1'b1) begin/|state advances without ack (grant not held)
M07|weighted_round_robin.sv|s/prio_reg\[prio_id\] <= prio;/prio_reg[prio_id] <= prio_reg[prio_id];/|priority update ignored
M08|weighted_round_robin.sv|s/credit_r\[i\] <= 1;/credit_r[i] <= 2;/|wrong credit value after reset
M09|weighted_round_robin.sv|s/gnt_id     = idx\[ID_BITS-1:0\];/gnt_id     = idx[ID_BITS-1:0] ^ ID_BITS'(1);/|gnt_id does not match gnt_w
M10|weighted_round_robin.sv|s/idx   = \(pointer_r \+ k\) % N;/idx   = (pointer_r + k + 1) % N;/|search starts one past the pointer
M11|weighted_round_robin.sv|s/for \(k = 0; k < N; k\+\+\) begin : ack_set_loop/for (k = 0; k < N - 1; k++) begin : ack_set_loop/|scan misses the requestor just before the pointer (not work-conserving)
M12|weighted_round_robin.sv|s/if \(\$test\$plusargs\("bug"\)\)/if (1'b1)/|refill ignores a same-cycle priority update (the RTL's +bug path forced on)
TBL

mkdir -p "$WORK"
killed=0; total=0; sbk=0; sba=0; sb=""; rows=(); mrows=()
while IFS='|' read -r id file sub desc; do
  [[ -z "$id" ]] && continue
  [[ -n "${MUTANTS:-}" && " $MUTANTS " != *" $id "* ]] && continue
  total=$((total+1))
  MD="${WORK:?}/${id:?}"
  D="$MD/rtl"; rm -rf "$MD"; mkdir -p "$D"
  cp "$ENTRY"/dut_bugs/fixed_rtl/* "$D/"
  perl -0pi -e "$sub" "$D/$file"
  if diff -rq "$ENTRY/dut_bugs/fixed_rtl" "$D" > /dev/null; then
    rows+=("| $id | $desc | NOT APPLIED (substitution matched nothing) | | | |"); echo "${rows[-1]}"; continue
  fi
  if ! BUILD_ROOT="$MD" bash "$ENTRY/scripts/build.sh" "$D" sim > "$MD/build.out" 2>&1; then
    rows+=("| $id | $desc | build failed | | | |"); echo "${rows[-1]}"; continue
  fi
  first=""; killers=(); passers=()
  for t in $TESTS; do
    if ! BUILD_ROOT="$MD" bash "$ENTRY/scripts/run.sh" "$t" 1 sim > "$MD/$t.out" 2>&1; then
      chk=$(grep -a -m1 -oE 'Assertion failed in [^:]*|\[(CHK|SEQ)-[A-Z-]+\]|[A-Z][A-Z0-9_]+: ' "$MD/sim/logs/${t}_s1.log" | grep -v '^UVM' | head -1 | sed 's/.*\.//; s/: $//')
      [[ "$chk" == sample ]] && chk=$(grep -a -m1 -oE "Illegal bin '[^']*' hit in coverpoint '[^']*'" "$MD/sim/logs/${t}_s1.log" | sed -E "s/Illegal bin '(.*)' hit in coverpoint '(.*)'/illegal_bins \2.\1/")
      if [[ -z "$first" ]]; then   # the first killing test is the one reported
      first="$t ($chk)"
      sb=$( { grep -a -oE 'UVM_ERROR[^[]*\[CHK-[A-Z-]+\]' "$MD/sim/logs/${t}_s1.log" | grep -oE 'CHK-[A-Z-]+';
              grep -a -oE "Illegal bin '[^']*' hit in coverpoint '[^']*'" "$MD/sim/logs/${t}_s1.log" | sed -E "s/Illegal bin '(.*)' hit in coverpoint '(.*)'/illegal:\2.\1/"; } |
            sort | uniq -c | awk '{printf "%s(%d) ", $2, $1}')
      fi
      [[ "${MATRIX:-0}" == 1 ]] || break
      killers+=("$t")
    elif [[ "${MATRIX:-0}" == 1 ]]; then
      passers+=("$t")
    fi
  done
  # Scoreboard alone, across every test: the killing test above may have been caught first by
  # a white-box SVA, and a white-box illegal_bins hit calls $stop, which ends the run in that
  # cycle before the scoreboard compares it. So every killed mutant is rerun on all tests with
  # +SB_ONLY (coverage sampling off; SVA failures do not stop a run, +verilator+error+limit),
  # into a separate log folder, and the column counts the tests in which the transaction-level
  # scoreboard raised a CHK-* error by itself (CHK-COVER, a coverage gate, is not counted).
  sbt=0; sball=""
  if [[ -n "$first" ]]; then
    mv "$MD/sim/logs" "$MD/sim/logs_full"
    for t in $TESTS; do
      BUILD_ROOT="$MD" bash "$ENTRY/scripts/run.sh" "$t" 1 sim +SB_ONLY > "$MD/$t.sb.out" 2>&1
      n=$(grep -a -oE 'UVM_ERROR[^[]*\[CHK-[A-Z-]+\]' "$MD/sim/logs/${t}_s1.log" 2>/dev/null | grep -vc 'CHK-COVER')
      [[ $n -gt 0 ]] && sbt=$((sbt+1))
    done
    sball=$(cat "$MD"/sim/logs/*_s1.log 2>/dev/null | grep -a -oE 'UVM_ERROR[^[]*\[CHK-[A-Z-]+\]' | grep -oE 'CHK-[A-Z-]+' | grep -v '^CHK-COVER$' | sort | uniq -c | awk '{printf "%s(%d) ", $2, $1}')
    mv "$MD/sim/logs" "$MD/sim/logs_sb_only"; mv "$MD/sim/logs_full" "$MD/sim/logs"
    [[ $sbt -gt 0 ]] && sba=$((sba+1))
  fi
  if [[ "${MATRIX:-0}" == 1 ]]; then
    mrows+=("| $id | ${#killers[@]} / $(wc -w <<< "$TESTS") | ${killers[*]:-none} | ${passers[*]:-none} |")
    killers=(); passers=()
  fi
  if [[ -n "$first" ]]; then killed=$((killed+1)); [[ -n "${sb// /}" ]] && sbk=$((sbk+1)); rows+=("| $id | $desc | **killed** | $first | ${sb:-none} | $sbt / $(wc -w <<< "$TESTS"): ${sball:-none} |")
  else rows+=("| $id | $desc | survived | | | |"); fi
  sb=""
  echo "${rows[-1]}"
  rm -rf "$MD/sim/obj"     # keep disk use down; logs stay
done <<< "$TABLE"

echo
echo "| Mutant | Fault | Result | First failing test (check) | Scoreboard / coverage errors in that test | Scoreboard alone, every test, \`+SB_ONLY\` (tests failed by CHK-*: checks) |"
echo "|---|---|---|---|---|---|"
printf '%s\n' "${rows[@]}"
echo
if [[ "${MATRIX:-0}" == 1 ]]; then
  echo "Mutant x test matrix (MATRIX=1: every test is run on every mutant)"
  echo "| Mutant | Tests that kill it | Killing tests | Tests that pass on it |"
  echo "|---|---|---|---|"
  printf '%s\n' "${mrows[@]}"
  echo
fi
echo "MUTATION SCORE: $killed / $total killed"
echo "SCOREBOARD-ONLY: $sbk / $total killed mutants also raised a CHK-* error or an illegal coverage bin in the killing test"
echo "SCOREBOARD-ALONE: $sba / $total mutants make the transaction-level scoreboard fail at least one test by itself (CHK-* error, any of the $(wc -w <<< "$TESTS") tests)"
[[ $killed -eq $total ]]
