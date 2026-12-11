#!/usr/bin/env bash
# Controlled fault injection: each mutant is a copy of dut_bugs/fixed_rtl (the all-pass reference)
# with one deliberate RTL fault. The mutant is built and the kill tests are run until one fails.
# A mutant is KILLED when a test fails, SURVIVED when every kill test passes.
#
#   scripts/mutate.sh [MUTANT_IDS...]      (default: all)
#
# Output: one line per mutant on stdout, and results/mutation_results.md. Builds go to
# $BUILD_ROOT/mut_<id> and are deleted after the run. The shipped RTL is never touched.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
REF="$ENTRY/dut_bugs/fixed_rtl"
WORK="${MUT_WORK:-$ENTRY/build/mut_src}"
TESTS="${MUT_TESTS:-nic_smoke_test nic_arb_test nic_route_test nic_err_test nic_width_test nic_burst_test nic_stress_test nic_ilv_test nic_reset_test nic_out_test}"
OUT="$ENTRY/results/mutation_results.md"

# id | file | perl search (literal) | replacement (literal) | intent | [occurrence, default 1]
# ('|' separates the fields, so a search or replacement text must not contain it)
# Every mutant targets code this configuration executes: ports 2/3/4 are narrower than the
# managers, so their adapters run the EXPAND (widening) branch with CONVERT_NARROW_BURST = 0.
# A first-occurrence edit in the same-width branch or the narrow-burst merge branch would be
# an equivalent mutant (dead code here), so M7 and M8 name the live statement explicitly.
# A kill must come from a functional check: CHK-COV-GOAL (a coverage target missed) is not
# counted as a kill (see the result line below).
MUTANTS=(
"M1|axi_nic_fabric_top.sv|xm_awqos[0*4 +: 4];|4'h0;|AWQOS not forwarded to M0"
"M2|axi_nic_fabric_top.sv|{{7{1'b0}}, xm_awid[0*7 +: 7]}|{{7{1'b0}}, xm_awid[0*7 +: 7] ^ 7'h10}|wrong port field in M0 AWID extension"
"M3|axi_crossbar_rd.v|{2'b11, int_m_axi_rresp}|{2'b10, int_m_axi_rresp}|decode-error reads answer SLVERR instead of DECERR"
"M4|axi_crossbar_wr.v|{2'b11, int_m_axi_bresp}|{2'b00, int_m_axi_bresp}|decode-error writes answer OKAY instead of DECERR"
"M5|arbiter.v|mask_next = {PORTS{1'b1}} << (masked_request_index + 1);|mask_next = {PORTS{1'b1}};|round robin degraded to fixed priority"
"M6|axi_register_rd.v|s_axi_rid_reg   <= temp_s_axi_rid_reg;|s_axi_rid_reg   <= m_axi_rid;|R skid buffer returns the wrong RID after a stall"
"M7|axi_adapter_wr.v|strb_next[addr_reg[M_ADDR_BIT_OFFSET-1:S_ADDR_BIT_OFFSET]*SEGMENT_STRB_WIDTH +: SEGMENT_STRB_WIDTH] = s_axi_wstrb;|strb_next[addr_reg[M_ADDR_BIT_OFFSET-1:S_ADDR_BIT_OFFSET]*SEGMENT_STRB_WIDTH +: SEGMENT_STRB_WIDTH] = {SEGMENT_STRB_WIDTH{1'b1}};|up-sizer merge path ignores WSTRB (writes every byte lane)"
"M8|axi_adapter_wr.v|m_axi_awprot_next = s_axi_awprot;|m_axi_awprot_next = ~s_axi_awprot;|up-sizer (EXPAND branch) inverts AWPROT|2"
# M9-M12 are bug-isolation mutants: each restores exactly one shipped-RTL defect class on top of
# fixed_rtl, so every bug report has its own reproduction (BUG-001 FIXED write, BUG-007 WRAP write,
# BUG-002 FIXED read, BUG-008 WRAP read, BUG-009 DECERR same-ID order).
"M9|axi_adapter_wr.v|if (m_axi_awburst_reg == 2'b00) addr_next = addr_reg;|if (m_axi_awburst_reg == 2'b00) addr_next = addr_reg + (1 << burst_size_reg);|BUG-001 isolated: FIXED write beats step the lane address"
"M10|axi_adapter_wr.v|((addr_reg + (1 << burst_size_reg)) & wrap_mask);|(addr_reg + (1 << burst_size_reg));|BUG-007 isolated: WRAP write beats do not wrap the lane address at the window boundary"
"M11|axi_adapter_rd.v|if (m_axi_arburst_reg == 2'b00) addr_next = addr_reg;|if (m_axi_arburst_reg == 2'b00) addr_next = addr_reg + (1 << burst_size_reg);|BUG-002 isolated: FIXED read beats step the lane address"
"M12|axi_adapter_rd.v|((addr_reg + (1 << burst_size_reg)) & wrap_mask);|(addr_reg + (1 << burst_size_reg));|BUG-008 isolated: WRAP read beats do not wrap the lane address at the window boundary"
"M13|axi_crossbar_addr.v|end else if (thread_match) begin|end else if (1'b0) begin|BUG-009 isolated: unmapped request not held behind an older same-ID transaction"
# M14-M17 target the checks added for the v3 scorecard: the one-outstanding limit of ports 2/3/4
# (MAS §8.3, A_ONE_WR_OUT / A_ONE_RD_OUT; occurrence 3 = the EXPAND branch's IDLE state) and the
# live reset assertions of the Tier-2 checkers (A_ARB_RST, A_XB_RST; occurrence 2 = the reset branch).
"M14|axi_adapter_wr.v|s_axi_awready_next = 1'b0;|s_axi_awready_next = !m_axi_awvalid;|up-sizer keeps AWREADY open after taking an AW: a second write accepted while one is outstanding|3"
"M15|axi_adapter_rd.v|s_axi_arready_next = 1'b0;|s_axi_arready_next = !m_axi_arvalid;|up-sizer keeps ARREADY open after taking an AR: a second read accepted while one is outstanding|3"
"M16|arbiter.v|grant_reg <= 0;|grant_reg <= grant_reg;|arbiter grant not cleared by reset"
"M17|axi_crossbar_addr.v|thread_count_reg[n] <= 0;|thread_count_reg[n] <= thread_count_reg[n];|ID-thread counters not cleared by reset|2"
# M18 isolates BUG-010: the subordinate-port R arbiter again holds a manager until RLAST.
"M18|axi_crossbar_rd.v|.ARB_BLOCK_ACK(0),   // [FIX BUG-010]|.ARB_BLOCK_ACK(1),   // [FIX BUG-010]|BUG-010 isolated: R arbiter holds a manager until it is acknowledged again (stale grant; cross-port interleaving deadlocks)"
# M19/M20 isolate BUG-011: the up-sizer again re-opens AWREADY while BVALID waits for BREADY
# (ARREADY while the last read beat waits in its R output buffer for RREADY).
"M19|axi_adapter_wr.v|if (s_axi_bvalid_next) begin|if (1'b0) begin|BUG-011 isolated (write): AWREADY re-opens while the previous BRESP is still pending at the port"
"M20|axi_adapter_rd.v|if (rlast_pend_next) begin|if (1'b0) begin|BUG-011 isolated (read): ARREADY re-opens while the previous read's RLAST is still buffered at the port"
# M21/M22 target the v7 live reset assertions: M21 isolates BUG-006 (A_XB_WDROP_RST, TS-08), M22
# leaves the write up-sizer's FSM state unreset (A_ADP_RST). M13 is also expected to fire the v7
# per-destination order checker A_XB_B_ORDER / A_XB_R_ORDER (DECERR overtakes a same-ID transaction).
"M21|axi_crossbar_wr.v|w_drop_reg <= 1'b0;                 // [FIX BUG-006]|w_drop_reg <= w_drop_reg;           // [FIX BUG-006]|BUG-006 isolated: the W-drop flag of a decode-error write survives reset"
"M22|axi_adapter_wr.v|        state_reg <= STATE_IDLE;|        state_reg <= state_reg;|write up-sizer FSM state not cleared by reset"
)

sel=("$@")
mkdir -p "$ENTRY/results"
{ echo "# Mutation results"; echo; echo "Reference: \`dut_bugs/fixed_rtl\` (passes the full regression). Kill tests: \`$TESTS\` (seed 1, stop at first failure)."; echo
  echo "| Mutant | Fault | Result | Killed by | First check |"; echo "|---|---|---|---|---|"; } > "$OUT"
killed=0; total=0
for m in "${MUTANTS[@]}"; do
  IFS='|' read -r id file from to intent nth <<< "$m"
  if [[ ${#sel[@]} -gt 0 && ! " ${sel[*]} " =~ " $id " ]]; then continue; fi
  total=$((total+1))
  rm -rf "$WORK"; cp -r "$REF" "$WORK"
  FROM="$from" TO="$to" NTH="${nth:-1}" perl -0pi -e 'my $n = 0; s/\Q$ENV{FROM}\E/(++$n == $ENV{NTH}) ? $ENV{TO} : $&/ge' "$WORK/$file"
  if cmp -s "$REF/$file" "$WORK/$file"; then echo "$id: pattern not found in $file"; echo "| $id | $intent | NOT APPLIED | - | pattern not found |" >> "$OUT"; continue; fi
  tag="mut_$id"
  if ! bash "$ENTRY/scripts/build.sh" "$WORK" "$tag" > /dev/null 2>&1; then
    echo "$id: build failed"; echo "| $id | $intent | BUILD FAILED | - | - |" >> "$OUT"; continue; fi
  res="SURVIVED"; by="-"; first="-"
  for t in $TESTS; do
    if ! out=$(bash "$ENTRY/scripts/run.sh" "$t" 1 "$tag"); then
      log="${BUILD_ROOT:-$ENTRY/build}/$tag/logs/${t}_s1.log"
      # functional checks that fired (coverage-goal misses excluded)
      # (SVA failures are UVM errors with the assertion name as ID, e.g. [A_ARB_RR_ORDER]; the
      # closing $fatal of a failed test, "Assertion failed in ...final_phase", is not a check)
      chk=$(grep -a -h -oE '\[(CHK|SEQ)[A-Z0-9_-]*\]|\[A_[A-Z0-9_]+\]|Assertion failed in [^ :]+' "$log" 2>/dev/null | grep -v -e 'CHK-COV-GOAL' -e 'final_phase' |
            sed -E 's/Assertion failed in .*\.//' | sort | uniq -c | sort -rn | head -3 | awk '{print $2"("$1")"}' | tr '
' ' ')
      if [[ -n "$chk" ]]; then res="KILLED"; by="$t"; first="$chk"
        mkdir -p "$ENTRY/build/mut_logs"; cp "$log" "$ENTRY/build/mut_logs/${id}_${t}_s1.log" 2>/dev/null; break; fi
      res="COVERAGE-ONLY"; by="$t"; first="only CHK-COV-GOAL failed"   # not a kill; keep trying the other tests
    fi
  done
  [[ $res == KILLED ]] && killed=$((killed+1))
  echo "$id ($intent): $res ${by} ${first}"
  echo "| $id | $intent | $res | $by | $first |" >> "$OUT"
  rm -rf "${BUILD_ROOT:-$ENTRY/build}/$tag"
done
echo >> "$OUT"; echo "**$killed / $total mutants killed.**" >> "$OUT"
echo "MUTATION: $killed / $total killed"
rm -rf "$WORK"
