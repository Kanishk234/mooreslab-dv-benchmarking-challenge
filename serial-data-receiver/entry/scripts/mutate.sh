#!/usr/bin/env bash
# Checker-efficacy demo: inject one fault at a time into a COPY of the reference-fixed
# RTL (dut_bugs/fixed_rtl), rebuild, run a short test list, and expect a failure
# ("KILLED"). The shipped RTL and fixed_rtl/ are never modified.
#
#   scripts/mutate.sh [MUTANT_ID...]     (default: all)
#
# Each row: ID | what breaks | sed expression applied to serial_dp.sv | checks expected to fire
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
BASE="$ENTRY/dut_bugs/fixed_rtl"
ROOT="${BUILD_ROOT:-$ENTRY/build}/mutants"
TESTS="serial_smoke_test serial_parity_err_test serial_stop_err_test serial_err_recovery_test serial_reset_test serial_reset_wait_test serial_reset_glitch_test serial_random_test serial_all_data_test serial_b2b_test serial_line_noise_test serial_ext_reset_test"

declare -A DESC SED
DESC[M1]="parity sense inverted (even parity accepted)";  SED[M1]="s/if (in == 1'b1 \&\& odd_parity == 1'b1) begin/if (in == 1'b1 \&\& odd_parity == 1'b0) begin/"
DESC[M2]="MSB-first shift instead of LSB-first";          SED[M2]="s/shift <= {in, shift\[7:1\]};/shift <= {shift[6:0], in};/"
DESC[M3]="done not cleared while IDLE (multi-cycle done)"; SED[M3]="s/^            done         <= 1'b0;/            if (state != IDLE) done <= 1'b0;/"
DESC[M4]="stop bit ignored for done";                      SED[M4]="s/if (in == 1'b1 \&\& odd_parity == 1'b1) begin/if (odd_parity == 1'b1) begin/"
DESC[M5]="WAIT_STOP exits without waiting for a high line"; SED[M5]="s|// Stay here until the line goes high to re-sync|next_state = IDLE;|"
DESC[M6]="reset does not return the FSM to IDLE";          SED[M6]="s/state       <= IDLE;/state       <= state;/"
DESC[M7]="7 data bits instead of 8 (bit counter limit)";   SED[M7]="s/if (bit_count == 4'd7)/if (bit_count == 4'd6)/"
DESC[M8]="parity bit not fed to the parity checker";       SED[M8]="s/(state == START) || (state == DATA) || (state == PARITY) )/(state == START) || (state == DATA) )/"
DESC[M9]="reset does not clear done";                      SED[M9]="s/^            done        <= 1'b0;/            ;/"
# M10/M11/M12 restore reported bugs (M11 and M12 each alone; M10 is the shipped datapath). M10 starts from the shipped
# serial_dp.sv (both bugs) and applies only the BUG-002 fix, leaving BUG-001 alone.
declare -A SRC
DESC[M10]="BUG-001 back: first data bit dropped (shipped datapath, BUG-002 fixed; BUG-003 present too)"; SRC[M10]="${RTL_DIR:-$ENTRY/../sample/rtl}/serial_dp.sv"
SED[M10]="0,/if (in == 1'b1)\$/s//if (in == 1'b1 \&\& odd_parity == 1'b1)/"
DESC[M11]="BUG-002 back: parity error returns to IDLE instead of WAIT_STOP"; SED[M11]="s/if (in == 1'b1 \&\& odd_parity == 1'b1)\$/if (in == 1'b1)/"
# M12 restores BUG-003: out_byte follows the shift register again (partial frames visible).
DESC[M12]="BUG-003 back: out_byte shows the shift register (not latched on done)"; SED[M12]="s/shift <= {in, shift\[7:1\]};/shift <= {in, shift[7:1]}; out_byte <= {in, shift[7:1]};/"

IDS=("$@"); [[ ${#IDS[@]} -eq 0 ]] && IDS=(M1 M2 M3 M4 M5 M6 M7 M8 M9 M10 M11 M12)
killed=0; survived=0; sbkilled=0; rows=()
for id in "${IDS[@]}"; do
  dir="$ROOT/$id/rtl"; rm -rf "$ROOT/$id"; mkdir -p "$dir"
  cp "$BASE"/* "$dir/"
  [[ -n "${SRC[$id]:-}" ]] && cp "${SRC[$id]}" "$dir/serial_dp.sv"
  sed -i -e "${SED[$id]}" "$dir/serial_dp.sv"
  if cmp -s "$BASE/serial_dp.sv" "$dir/serial_dp.sv"; then
    rows+=("$id | ${DESC[$id]} | NOT APPLIED (sed pattern did not match)"); survived=$((survived+1)); continue
  fi
  DEFINES="+define+SER_STUDY ${DEFINES:-}" BUILD_ROOT="$ROOT/$id" bash "$ENTRY/scripts/build.sh" "$dir" sim > "$ROOT/$id/build.out" 2>&1 || { rows+=("$id | ${DESC[$id]} | BUILD FAILED"); continue; }
  fails=""
  for t in $TESTS; do
    BUILD_ROOT="$ROOT/$id" bash "$ENTRY/scripts/run.sh" "$t" 1 sim > /dev/null || fails+="$t "
  done
  if [[ -n "$fails" ]]; then
    first=$(grep -h -m1 -oE '(Assertion failed in [^:]+|CHK-SB-[A-Z]+)' "$ROOT/$id"/sim/logs/*.log | sort | uniq -c | sort -rn | head -4 | awk '{print $NF"("$1")"}' | tr '\n' ' ')
    # Scoreboard-only efficacy: rerun every test on the same binary with +SB_ONLY, which mutes
    # the SVA and the coverage illegal bins (their first hit can end a run before the
    # scoreboard has compared anything). The column lists the CHK-SB-* checks that fired and
    # how many tests the black-box scoreboard fails on its own.
    mv "$ROOT/$id/sim/logs" "$ROOT/$id/sim/logs_full"
    sbfails=0
    for t in $TESTS; do
      BUILD_ROOT="$ROOT/$id" bash "$ENTRY/scripts/run.sh" "$t" 1 sim +SB_ONLY > /dev/null || sbfails=$((sbfails+1))
    done
    mv "$ROOT/$id/sim/logs" "$ROOT/$id/sim/logs_sb_only"; mv "$ROOT/$id/sim/logs_full" "$ROOT/$id/sim/logs"
    sb=$(grep -h -oE 'UVM_ERROR [^ ]+ @ [0-9]+: [^ ]+ \[CHK-SB-[A-Z]+\]' "$ROOT/$id"/sim/logs_sb_only/*.log | grep -oE 'CHK-SB-[A-Z]+' | sort | uniq -c | awk '{print $2"("$1")"}' | tr '\n' ' ')
    [[ -n "$sb" ]] && sbkilled=$((sbkilled+1))
    rows+=("$id | ${DESC[$id]} | KILLED by: $fails| first checks: $first| scoreboard alone (+SB_ONLY): $sbfails/$(wc -w <<< "$TESTS") tests fail, ${sb:-no CHK-SB check fired}"); killed=$((killed+1))
  else
    rows+=("$id | ${DESC[$id]} | SURVIVED"); survived=$((survived+1))
  fi
  rm -rf "$ROOT/$id/sim/obj"     # keep disk use down (CI runners); logs stay
done
echo "=================================================="
printf '%s\n' "${rows[@]}"
echo "MUTATION: $killed killed, $survived survived"
echo "SCOREBOARD-ONLY: $sbkilled of $killed killed mutants are also caught with the SVA and coverage muted (+SB_ONLY)"
[[ $survived -eq 0 ]]
