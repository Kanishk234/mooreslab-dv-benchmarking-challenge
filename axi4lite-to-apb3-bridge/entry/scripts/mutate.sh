#!/usr/bin/env bash
# Mutation testing: shows the checks catch faults. Each mutant is one edit applied to a
# copy of dut_bugs/fixed_rtl (the shipped RTL and fixed_rtl are never modified). A
# mutant is "killed" if at least one of the tests in TESTS fails on it.
#
#   scripts/mutate.sh            # all mutants
#   MUTANTS="M06 M08" scripts/mutate.sh
#   SB_ONLY=1 scripts/mutate.sh  # scoreboard-only: every mutant rebuilt with +define+BR_SVA_MUTE
#                                # (assertions compiled silent); a mutant counts as killed only
#                                # by a scoreboard [CHK-*] error (CHK-COV excluded)
#
# M01-M05 undo one bug fix each, so they also show that every reported RTL bug is caught
# on its own, with the other four fixed.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
SB_ONLY="${SB_ONLY:-0}"
WORK="${BUILD_ROOT:-$ENTRY/build}/mutants$([[ $SB_ONLY == 1 ]] && echo _sb)"
MDEF="${DEFINES:-}"; [[ $SB_ONLY == 1 ]] && MDEF="$MDEF +define+BR_SVA_MUTE"
TESTS="${TESTS:-br_smoke_test br_csr_test br_strobe_test br_error_test br_timeout_limits_test br_timeout_rmw_legs_test br_timeout_off_test br_timeout_wide_test br_ordering_order_test br_ordering_race_test br_ordering_bp_test br_ordering_busy_test br_ordering_pipe_test br_reset_test br_unaligned_test}"
B=axi2apb_bridge.sv; C=bridge_ctrl_blk.sv

# id | file | perl substitution (applied with -0pi) | description
read -r -d '' TABLE <<'EOF'
M01|axi2apb_bridge.sv|s/if \(rstn_int && !aw_seen\)  /if (!aw_seen)  /; s/if \(rstn_int && !w_seen\)  /if (!w_seen)  /; s/if \(rstn_int && !aw_seen && !w_seen/if (!aw_seen \&\& !w_seen/|BUG-001 back: READY high during reset
M02|axi2apb_bridge.sv|s/posedge axi4_lite.ACLK or negedge rstn_int/posedge axi4_lite.ACLK/|BUG-002 back: synchronous reset of the FSM
M03|axi2apb_bridge.sv|s/ &&\n\s*!axi4_lite.AWVALID && !axi4_lite.WVALID\)/)/|BUG-003 back: ARREADY ignores pending AW/W
M04|axi2apb_bridge.sv|s/PADDR   = aw_addr_al;/PADDR   = aw_addr;/g; s/PADDR   = ar_addr_al;/PADDR   = ar_addr;/g|BUG-004 back: PADDR keeps low bits
M05|axi2apb_bridge.sv|s/csr_addr  = aw_addr_al\[11:0\]/csr_addr  = aw_addr[11:0]/; s/csr_addr  = ar_addr_al\[11:0\]/csr_addr  = ar_addr[11:0]/|BUG-005 back: unaligned register decode
M06|axi2apb_bridge.sv|s/if \(!w_strb\[i\]\) w_data/if (w_strb[i]) w_data/|RMW merge keeps the wrong byte lanes
M07|axi2apb_bridge.sv|s/end else if \(&w_strb\) begin/end else if (1'b1) begin/|partial write sent as a full write (no RMW)
M08|axi2apb_bridge.sv|s/to_cnt >= ctrl_to_cycles/to_cnt > ctrl_to_cycles/|timeout one cycle late
M09|axi2apb_bridge.sv|s/rdata_lat <= apb3.PRDATA;/rdata_lat <= apb3.PRDATA ^ 1;/|read data bit 0 corrupted
M10|bridge_ctrl_blk.sv|s/if \(timeout\)      encode_err_code = 2'b11;/if (timeout)      encode_err_code = 2'b10;/|STATUS code for timeout wrong
M11|bridge_ctrl_blk.sv|s/ctrl_enable_r     <= 1'b1;/ctrl_enable_r     <= 1'b0;/|CTRL.ENABLE resets to 0
M12|axi2apb_bridge.sv|s/if \(axi4_lite.BVALID && axi4_lite.BREADY\) begin/if (axi4_lite.BVALID) begin/|B response dropped without BREADY
M13|axi2apb_bridge.sv|s/(ST_APB_ENABLE_R: begin\n\s*)if \(apb3.PREADY\) begin/${1}if (1'b1) begin/|read ignores APB wait states
M14|axi2apb_bridge.sv|s/err_addr_q      <= ar_addr;/err_addr_q      <= aw_addr;/|ERR_ADDR wrong on read errors
M15|axi2apb_bridge.sv|s/assign to_expired = ctrl_to_en && /assign to_expired = /|timeout active with TO_EN = 0
M16|axi2apb_bridge.sv|s/!aw_seen && !ar_seen\)/!aw_seen)/; s/!w_seen  && !ar_seen\)/!w_seen) /|BUG-003 write side back: AW/W accepted while a read is captured
M17|axi2apb_bridge.sv|s/(if \(rstn_int && !aw_seen && !ar_seen\))/if (rstn_int \&\& !aw_seen \&\& !ar_seen \&\& axi4_lite.AWVALID)/|AWREADY waits for AWVALID (no READY pre-assertion in IDLE)
M18|axi2apb_bridge.sv|s/if \(rstn_int && !w_seen  && !ar_seen\)/if (rstn_int \&\& !w_seen \&\& !ar_seen \&\& !aw_seen)/|WREADY dropped once AW is captured alone (partial acceptance)
M19|axi2apb_bridge.sv|s/(err_addr_q      <= aw_addr;\n\s*)state           <= ST_AXI_BRESP;(\n\s*end else begin\n\s*\/\/ Merge)/${1}state           <= ST_APB_SETUP_W;${2}/|RMW write-back issued after a failed read leg
M20|axi2apb_bridge.sv|s/assign to_expired = ctrl_to_en && /assign to_expired = 1'b0 \&\& ctrl_to_en \&\& /|timeout never fires (missing abort)
M21|axi2apb_bridge.sv|s/apb3.PADDR   = '0;/apb3.PADDR   = 32'h0000_1000;/|PADDR not 0 while idle or in reset
EOF

mkdir -p "$WORK"
killed=0; total=0; rows=()
while IFS='|' read -r id file sub desc; do
  [[ -z "$id" ]] && continue
  [[ -n "${MUTANTS:-}" && " $MUTANTS " != *" $id "* ]] && continue
  total=$((total+1))
  D="$WORK/$id/rtl"; rm -rf "$WORK/$id"; mkdir -p "$D"
  cp "$ENTRY"/dut_bugs/fixed_rtl/* "$D/"
  perl -0pi -e "$sub" "$D/$file"
  if cmp -s "$ENTRY/dut_bugs/fixed_rtl/$file" "$D/$file"; then
    rows+=("| $id | $desc | NOT APPLIED (substitution matched nothing) | |"); continue
  fi
  if ! DEFINES="$MDEF" BUILD_ROOT="$WORK/$id" bash "$ENTRY/scripts/build.sh" "$D" sim > "$WORK/$id/build.out" 2>&1; then
    rows+=("| $id | $desc | build failed | |"); echo "${rows[-1]}"; rm -rf "$WORK/$id/sim/obj"; continue
  fi
  first=""
  for t in $TESTS; do
    if ! BUILD_ROOT="$WORK/$id" bash "$ENTRY/scripts/run.sh" "$t" 1 sim > "$WORK/$id/$t.out" 2>&1; then
      # first failing check: an assertion (reported as <scope>.<A_|M_name> through fail()) or a
      # scoreboard [CHK-*] error, whichever appears first in the log
      chk=$(grep -a -m1 -oE '\.[AM]_[A-Z0-9_]+[ :]|\[CHK-[A-Z-]+\]' "$WORK/$id/sim/logs/${t}_s1.log" | tr -d ': .')
      if [[ $SB_ONLY == 1 ]]; then
        chk=$(grep -a -oE '\[CHK-[A-Z-]+\]' "$WORK/$id/sim/logs/${t}_s1.log" | grep -v 'CHK-COV' | head -1)
        [[ -z "$chk" ]] && continue          # failed only on coverage targets: not a scoreboard kill
      fi
      first="$t ($chk)"; break
    fi
  done
  if [[ -n "$first" ]]; then killed=$((killed+1)); rows+=("| $id | $desc | **killed** | $first |")
  else rows+=("| $id | $desc | survived | |"); fi
  echo "${rows[-1]}"
  rm -rf "$WORK/$id/sim/obj"     # keep disk use down (CI runners); logs stay
done <<< "$TABLE"

echo
echo "| Mutant | Fault | Result | First failing test (check) |"
echo "|---|---|---|---|"
printf '%s\n' "${rows[@]}"
echo
echo "MUTATION SCORE$([[ $SB_ONLY == 1 ]] && echo ' (scoreboard only, SVA compiled silent)'): $killed / $total killed"
[[ $SB_ONLY == 1 || $killed -eq $total ]]   # SB_ONLY is a report (assertion-only faults survive by design)
