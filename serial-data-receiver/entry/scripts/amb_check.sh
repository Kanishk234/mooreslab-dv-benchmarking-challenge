#!/usr/bin/env bash
# AMB-04 decision check: is BUG-002 exactly the one spec arc in question, and do the tests
# tell the two readings apart?
#
# AMB-04: after a parity error with a good stop bit, MAS §6's diagram goes STOP -> WAIT_STOP
# (default reading, checked by the regression). The alternative reading (STOP -> IDLE, what
# the shipped RTL does) is selected at run time with +AMB04_IDLE, which switches the
# predictor, the port-level tracker in serial_if_sva and WB_STOP_BAD together. Runs B and D
# also pass +AMB04_ACK: without it the predictor raises AMB04-ALT as a uvm_error, so a run on
# the alternative reading can never pass by accident ("+AMB04_IDLE" below means both).
#
# Four runs of every test (seed 1):
#   A  fixed RTL,              default reading      expected: all pass
#   B  fixed RTL,              +AMB04_IDLE          expected: the gap-0-after-parity-error
#                                                   tests fail (the readings are distinguishable)
#   C  fixed RTL + BUG-002,    default reading      expected: fail (= mutant M11)
#   D  fixed RTL + BUG-002,    +AMB04_IDLE          expected: zero checker failures (no data,
#                                                   timing, scoreboard or SVA error) in any test,
#                                                   i.e. BUG-002 differs from the spec model on
#                                                   this arc and nowhere else. A test may still
#                                                   fail its required-cover gate (CHK-COVER-REQ)
#                                                   when the cover it requires only exists under
#                                                   the diagram reading (e.g. WC_WAIT_EXIT after a
#                                                   parity error); those are reported separately.
#
# AMB-05 (out_byte between done pulses) is decided for the hold reading (MAS §7.1), checked
# by A_OUT_STABLE, CHK-SB-HOLD and CHK-SB-STABLE in every default run. The alternative (§17-only, out_byte
# don't-care outside done) is run here on the BUG-003 mutant (out_byte = shift register):
#   E  fixed RTL + BUG-003, default        Expected: every test fails, and A_OUT_STABLE /
#                                          CHK-SB-HOLD are the ONLY checks that fire.
#   F  fixed RTL + BUG-003, +AMB05_DONTCARE +AMB05_ACK  Expected: every test passes, i.e. BUG-003 is
#                                          exactly the AMB-05 hold property and nothing else.
#
# AMB-02 (MAS §12.1 "1 byte every 10 cycles" against §5.4's 11-bit frame) is decided for 11
# (W-02). The literal 10-cycle reading is run as a study on the fixed RTL, back-to-back test only:
#   G  fixed RTL, +TPUT10_ASWRITTEN       Expected: serial_b2b_test fails, and TPUT10-ASWRITTEN is
#                                          the ONLY check that fires, i.e. a receiver that meets
#                                          every other requirement cannot meet §12.1 as written
#                                          (the statement is unsatisfiable: ISSUE-002).
#
# AMB-01 (MAS §6 START state against the 1-clock start bit of §5.4/§9.2/§12.2/§17) is decided for
# the I/O timing (W-01): D0 is the sample right after the start bit. The alternative reading, a
# START clock that ignores the line, is selected with +AMB01_START (+AMB01_ACK): serial_driver
# drives 2-clock start bits, and the predictor, the input framer and the timing checker add the
# START clock. The SVA tier is written for the default reading only, so both runs use +SB_ONLY:
# the verdict comes from the black-box checkers (scoreboard, predictor, timing and output checkers).
#   H  fixed RTL,                 +AMB01_START +SB_ONLY     Expected: tests fail (the black-box
#                                                           checkers tell the readings apart)
#   I  shipped datapath, BUG-002 fixed (= mutant M10: BUG-001 and BUG-003),
#                                 +AMB01_START +AMB05_DONTCARE +SB_ONLY
#                                                           Expected: zero black-box checker failures
#                                                           in any test (required-cover gates are
#                                                           reported apart, as in D), i.e. BUG-001
#                                                           is exactly the alternative AMB-01 reading
#                                                           (BUG-003 is covered by the AMB-05 switch).
#
#   scripts/amb_check.sh            exit 0 when all nine outcomes are as expected
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${BUILD_ROOT:-$ENTRY/build}/amb"
FIX="$ENTRY/dut_bugs/fixed_rtl"
mkdir -p "$ROOT"
TESTS="$(grep -v '^\s*#' "$ENTRY/tests/fixed.list" "$ENTRY/tests/directed.list" "$ENTRY/tests/random.list" | sed 's/#.*//' | awk -F: '{print $NF}' | tr -s ' \n' ' ' | xargs -n1 | sort -u | tr '\n' ' ')"

M="$ROOT/m11_rtl"; rm -rf "${M:?}"; mkdir -p "$M"; cp "$FIX"/* "$M"/
sed -i "s/if (in == 1'b1 \&\& odd_parity == 1'b1)\$/if (in == 1'b1)/" "$M/serial_dp.sv"
cmp -s "$FIX/serial_dp.sv" "$M/serial_dp.sv" && { echo "BUG-002 re-insertion did not apply"; exit 2; }

M12="$ROOT/m12_rtl"; rm -rf "${M12:?}"; mkdir -p "$M12"; cp "$FIX"/* "$M12"/
sed -i "s/shift <= {in, shift\[7:1\]};/shift <= {in, shift[7:1]}; out_byte <= {in, shift[7:1]};/" "$M12/serial_dp.sv"
cmp -s "$FIX/serial_dp.sv" "$M12/serial_dp.sv" && { echo "BUG-003 re-insertion did not apply"; exit 2; }
M10="$ROOT/m10_rtl"; rm -rf "${M10:?}"; mkdir -p "$M10"; cp "$FIX"/* "$M10"/
cp "${RTL_DIR:-$ENTRY/../sample/rtl}/serial_dp.sv" "$M10/serial_dp.sv"
sed -i "0,/if (in == 1'b1)\$/s//if (in == 1'b1 \&\& odd_parity == 1'b1)/" "$M10/serial_dp.sv"   # BUG-002 fix only (mutate.sh M10)
grep -q "if (in == 1'b1 && odd_parity == 1'b1)" "$M10/serial_dp.sv" || { echo "M10 (BUG-002 fix on the shipped datapath) did not apply"; exit 2; }
DEFINES="+define+SER_STUDY ${DEFINES:-}" BUILD_ROOT="$ROOT" bash "$ENTRY/scripts/build.sh" "$M10" m10 > "$ROOT/build_m10.out" 2>&1 || { echo "build failed (m10)"; exit 2; }
DEFINES="+define+SER_STUDY ${DEFINES:-}" BUILD_ROOT="$ROOT" bash "$ENTRY/scripts/build.sh" "$M12" m12 > "$ROOT/build_m12.out" 2>&1 || { echo "build failed (m12)"; exit 2; }
DEFINES="+define+SER_STUDY ${DEFINES:-}" BUILD_ROOT="$ROOT" bash "$ENTRY/scripts/build.sh" "$FIX" fix > "$ROOT/build_fix.out" 2>&1 || { echo "build failed (fixed)"; exit 2; }
DEFINES="+define+SER_STUDY ${DEFINES:-}" BUILD_ROOT="$ROOT" bash "$ENTRY/scripts/build.sh" "$M"   m11 > "$ROOT/build_m11.out" 2>&1 || { echo "build failed (m11)"; exit 2; }

run_set() {   # $1 label, $2 tag, $3 extra plusarg (or empty) -> prints "pass fail failed-list"
  local p=0 f=0 lst=""
  for t in $TESTS; do
    if BUILD_ROOT="$ROOT/$1" bash -c "mkdir -p '$ROOT/$1/$2' && ln -sf '$ROOT/$2/simv' '$ROOT/$1/$2/simv'" && \
       BUILD_ROOT="$ROOT/$1" bash "$ENTRY/scripts/run.sh" "$t" 1 "$2" $3 > /dev/null; then p=$((p+1)); else f=$((f+1)); lst+="$t "; fi
  done
  echo "$p $f $lst"
}
read -r pa fa la <<< "$(run_set A fix "")"
read -r pb fb lb <<< "$(run_set B fix "+AMB04_IDLE +AMB04_ACK")"
read -r pc fc lc <<< "$(run_set C m11 "")"
read -r pd fd ld <<< "$(run_set D m11 "+AMB04_IDLE +AMB04_ACK")"
read -r pe fe le <<< "$(run_set E m12 "")"
read -r pf ff lf <<< "$(run_set F m12 "+AMB05_DONTCARE +AMB05_ACK")"
# G: one test only (back-to-back frames are what §12.1 constrains)
mkdir -p "$ROOT/G/fix" && ln -sf "$ROOT/fix/simv" "$ROOT/G/fix/simv"
if BUILD_ROOT="$ROOT/G" bash "$ENTRY/scripts/run.sh" serial_b2b_test 1 fix +TPUT10_ASWRITTEN > /dev/null; then fg=0; else fg=1; fi
LG="$ROOT/G/fix/logs/serial_b2b_test_s1.log"
g_hits=$(grep -a -c 'TPUT10-ASWRITTEN' "$LG")
g_other=$(grep -a -E 'UVM_ERROR @|UVM_ERROR [^ ]+ @ [0-9]+: [^ ]+ \[|%Error' "$LG" | grep -v -E 'TPUT10-ASWRITTEN|Verilog \$stop|UVM_ERROR :' | wc -l)
read -r ph fh lh <<< "$(run_set H fix "+AMB01_START +AMB01_ACK +SB_ONLY")"
read -r pi fi_ li <<< "$(run_set I m10 "+AMB01_START +AMB01_ACK +AMB05_DONTCARE +AMB05_ACK +SB_ONLY")"
# H: the failures must come from black-box checks (UVM_ERROR), not from the cover gate alone.
h_chk=0
for t in $lh; do
  n=$(grep -a -E 'UVM_ERROR [^ ]+ @ [0-9]+: [^ ]+ \[' "$ROOT/H/fix/logs/${t}_s1.log" | grep -v -E 'CHK-COVER-REQ' | wc -l)
  [[ $n -gt 0 ]] && h_chk=$((h_chk+1))
done
# I: split failures into black-box checker failures and required-cover-gate-only failures.
i_chk=""; i_cov=""
for t in $li; do
  L="$ROOT/I/m10/logs/${t}_s1.log"
  n_chk=$(grep -a -E 'UVM_ERROR @|UVM_ERROR [^ ]+ @ [0-9]+: [^ ]+ \[|%Error' "$L" | grep -v -E 'CHK-COVER-REQ|Verilog \$stop|UVM_ERROR :' | wc -l)
  if [[ $n_chk -gt 0 ]]; then i_chk+="$t "; else
    i_cov+="$t($(grep -a -o 'required cover [A-Z0-9_]*' "$L" | awk '{print $3}' | paste -sd, -)) "; fi
done
# Split D's failures into checker failures and required-cover-gate-only failures.
chk_fail=""; cov_only=""
for t in $ld; do
  L="$ROOT/D/m11/logs/${t}_s1.log"
  n_chk=$(grep -a -E 'UVM_ERROR @|UVM_ERROR [^ ]+ @ [0-9]+: [^ ]+ \[|%Error' "$L" | grep -v -E 'CHK-COVER-REQ|Verilog \$stop|UVM_ERROR :' | wc -l)
  if [[ $n_chk -gt 0 ]]; then chk_fail+="$t "; else
    cov_only+="$t($(grep -a -o 'required cover [A-Z0-9_]*' "$L" | awk '{print $3}' | paste -sd, -)) "; fi
done
# E: which checks fired? Anything other than the hold rule (A_OUT_STABLE / CHK-SB-HOLD / CHK-SB-STABLE) is unexpected.
e_other=""; e_hits=0
for t in $TESTS; do
  L="$ROOT/E/m12/logs/${t}_s1.log"
  e_hits=$((e_hits + $(grep -a -c -E 'A_OUT_STABLE|CHK-SB-HOLD|CHK-SB-STABLE' "$L")))
  n_oth=$(grep -a -E 'UVM_ERROR @|UVM_ERROR [^ ]+ @ [0-9]+: [^ ]+ \[|%Error' "$L" | grep -v -E 'A_OUT_STABLE|CHK-SB-HOLD|CHK-SB-STABLE|CHK-COVER-REQ|Verilog \$stop|UVM_ERROR :' | wc -l)
  [[ $n_oth -gt 0 ]] && e_other+="$t "
done
echo "A fixed RTL, MAS diagram reading      : $pa pass, $fa fail ${la}"
echo "B fixed RTL, +AMB04_IDLE              : $pb pass, $fb fail ${lb}"
echo "C fixed RTL + BUG-002, diagram reading: $pc pass, $fc fail ${lc}"
echo "D fixed RTL + BUG-002, +AMB04_IDLE    : $pd pass, $fd fail; checker failures: ${chk_fail:-none}; required-cover gate only: ${cov_only:-none}"
echo "E fixed RTL + BUG-003, hold reading    : $pe pass, $fe fail; A_OUT_STABLE/CHK-SB-HOLD/CHK-SB-STABLE lines: $e_hits; other checks firing: ${e_other:-none}"
echo "F fixed RTL + BUG-003, +AMB05_DONTCARE : $pf pass, $ff fail ${lf}"
echo "G fixed RTL, +TPUT10_ASWRITTEN (b2b)   : $([[ $fg -eq 1 ]] && echo fail || echo pass); TPUT10-ASWRITTEN lines: $g_hits; other checks firing: $g_other"
echo "H fixed RTL, +AMB01_START             : $ph pass, $fh fail; failing on a black-box check: $h_chk"
echo "I M10 (BUG-001+BUG-003), +AMB01_START +AMB05_DONTCARE: $pi pass, $fi_ fail; checker failures: ${i_chk:-none}; required-cover gate only: ${i_cov:-none}"
ok=1
[[ $fa -eq 0 ]] || ok=0
[[ $fe -gt 0 && $e_hits -gt 0 && -z "$e_other" ]] || ok=0
[[ $ff -eq 0 ]] || ok=0
[[ $fb -gt 0 ]] || ok=0
[[ $fc -gt 0 ]] || ok=0
[[ -z "$chk_fail" ]] || ok=0
[[ $fg -eq 1 && $g_hits -gt 0 && $g_other -eq 0 ]] || ok=0
[[ $fh -gt 0 && $h_chk -gt 0 ]] || ok=0
[[ -z "$i_chk" ]] || ok=0
if [[ $ok -eq 1 ]]; then echo "AMB-04 CHECK: as expected (BUG-002 is exactly the AMB-04 arc; the tests distinguish the readings)"
  echo "AMB-05 CHECK: as expected (BUG-003 is exactly the hold property: only A_OUT_STABLE / CHK-SB-HOLD / CHK-SB-STABLE fire, and it passes under +AMB05_DONTCARE)"
  echo "AMB-01 CHECK: as expected (BUG-001 is exactly the START-clock reading: with 2-clock start bits the shipped datapath passes every black-box check; the fixed RTL fails it)"
  echo "AMB-02 CHECK: as expected (MAS §12.1 as written fails only TPUT10-ASWRITTEN on the spec-correct RTL: unsatisfiable, ISSUE-002)"; exit 0; fi
echo "AMB CHECK: UNEXPECTED outcome"; exit 1
