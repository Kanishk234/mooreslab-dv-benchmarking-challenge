#!/usr/bin/env bash
# Formal check of WB_SYNC_RST_F (REQ-RST-02) with SymbiYosys (oss-cad-suite: sby, yosys,
# bitwuzla). See formal/wrr_sync_rst_f.sv.
#
#   scripts/formal.sh [RTL_DIR] [TAG]
#     RTL_DIR  default dut_bugs/fixed_rtl          TAG  default fixed
#
# Runs the sby tasks "prove" and "cover" in build/formal_<TAG>/ and prints one line each:
#   FORMAL <TAG> prove: PASS|FAIL ...     FORMAL <TAG> cover: PASS|FAIL ...
# On the fixed RTL both must PASS; on the shipped RTL (BUG-001) "prove" must FAIL with a
# counterexample trace (build/formal_<TAG>/wrr_sync_rst_f_prove/engine_0/trace.vcd).
# Exit status: 0 when prove passes, 1 when it fails or the tools are missing.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="${1:-$ENTRY/dut_bugs/fixed_rtl}"
TAG="${2:-fixed}"
command -v sby > /dev/null || { echo "FORMAL $TAG: sby not on PATH (oss-cad-suite)"; exit 1; }
W="${BUILD_ROOT:-$ENTRY/build}/formal_${TAG}"
rm -rf "${W:?}"; mkdir -p "$W/rtl"
# The formal copy of the RTL differs from the source in four places, none of which changes
# the logic:
#  - $test$plusargs("bug") (the AMB-08 alternative, off unless +bug is given) has no synthesis
#    meaning and is taken as 0, as in every simulation run;
#  - the $display calls are removed: inside always_comb they read gnt_id/gnt_w/pointer_n
#    before the block assigns them, which synthesis sees as a combinational loop;
#  - "credit_n = credit_r;" is added before "prio_current = prio_reg;": credit_n is written
#    through a run-time index (credit_n[index]), which synthesis reads as a read-modify-write
#    of an unassigned array (a loop). Both branches overwrite every element (index walks
#    pointer_r + 0..N-1), so the default never survives;
#  - the `<= #2` delays are ignored (read_slang --ignore-timing).
perl -0pe 's/\$test\$plusargs\("bug"\)/1'"'"'b0/g; s/\$display\s*\([^;]*?\);//gs; s/(\n(\s*)prio_current = prio_reg;)/\n$2credit_n = credit_r;$1/' \
  "$RTL_DIR/weighted_round_robin.sv" > "$W/rtl/weighted_round_robin.sv"
grep -q '\$display' "$W/rtl/weighted_round_robin.sv" && { echo "FORMAL $TAG: \$display removal failed"; exit 1; }
grep -q 'credit_n = credit_r;' "$W/rtl/weighted_round_robin.sv" || { echo "FORMAL $TAG: credit_n default not inserted"; exit 1; }
grep -q 'test\$plusargs' "$W/rtl/weighted_round_robin.sv" && { echo "FORMAL $TAG: plusargs substitution failed"; exit 1; }
cp "$ENTRY/formal/wrr_sync_rst_f.sv" "$ENTRY/formal/wrr_sync_rst_chk.sv" "$ENTRY/formal/wrr_sync_rst_f.sby" "$W/"
rc=0
for task in prove cover; do
  ( cd "$W" && sby -f wrr_sync_rst_f.sby "$task" > "sby_$task.log" 2>&1 )
  st=$(grep -a -oE 'DONE \((PASS|FAIL|ERROR|UNKNOWN)' "$W/sby_$task.log" | tail -1 | sed 's/DONE (//')
  extra=""
  [[ "$task" == prove && "$st" == FAIL ]] && extra=" counterexample: $(grep -a -m1 -oE 'Assert failed in [^ ]+.*' "$W/sby_$task.log")"
  echo "FORMAL $TAG $task: ${st:-ERROR} (log build/formal_${TAG}/sby_$task.log)$extra"
  [[ "$task" == prove && "$st" != PASS ]] && rc=1
done
exit $rc
