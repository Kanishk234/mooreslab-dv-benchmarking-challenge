#!/usr/bin/env bash
# Build the UVM testbench + DUT into one Verilator executable.
#
#   scripts/build.sh [RTL_DIR] [TAG]
#
#   RTL_DIR  directory holding the DUT sources and rtl.vf (default: ../sample/rtl,
#            i.e. the bundle's rtl/ folder extracted next to this entry)
#   TAG      build name under $BUILD_ROOT (default: baseline)
#
# Environment: VERILATOR (default: verilator on PATH, >= 5.036 required for UVM),
#              UVM_HOME  (Accellera uvm-core 2020.3.1 checkout; its src/ is used),
#              BUILD_ROOT (default: <entry>/build), BUILD_JOBS (verilator -j; default 0 = all cores)
set -euo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="$(cd "${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}" && pwd)"
TAG="${2:-${TAG:-baseline}}"
VERILATOR="${VERILATOR:-verilator}"
: "${UVM_HOME:?set UVM_HOME to an Accellera uvm-core checkout (see README)}"
OUT="${BUILD_ROOT:-$ENTRY/build}/$TAG"
DEFINES="${DEFINES:-}"   # e.g. DEFINES="+define+WRR_N=4" for another configuration
mkdir -p "$OUT"

# Simulator workaround (README "Verilator NBA-delay workaround", scripts/verilator_nba_loop_repro.sv):
# Verilator 5.049 mis-executes `x[i] <= #2 y;` inside a for loop (only the last index is
# written). The shipped RTL updates credit_r that way, so by default the build compiles a
# copy of the RTL in $OUT/rtl_sim with the intra-assignment `#2` removed. The delay is
# shorter than the clock period and nothing samples state between edges, so the logic is
# unchanged. The source RTL_DIR is never modified. Set NBA_DELAY_WORKAROUND=0 to disable.
if [[ "${NBA_DELAY_WORKAROUND:-1}" == 1 ]]; then
  rm -rf "$OUT/rtl_sim"; mkdir -p "$OUT/rtl_sim"; cp "$RTL_DIR"/* "$OUT/rtl_sim/"
  sed -i -E 's/<=[[:space:]]*#[0-9]+[[:space:]]*/<= /g' "$OUT/rtl_sim"/*.sv "$OUT/rtl_sim"/*.v 2>/dev/null || true
  echo "[build] NBA-delay workaround: $(diff "$RTL_DIR" "$OUT/rtl_sim" | grep -c '^<') line(s) changed in the build copy"
  RTL_SRC="$OUT/rtl_sim"
else
  RTL_SRC="$RTL_DIR"
fi

# DUT files from the bundle's own filelist (relative to the RTL directory)
mapfile -t RTL_FILES < <(sed -e 's,//.*,,' -e 's/[[:space:]]*$//' -e '/^$/d' "$RTL_SRC/rtl.vf" \
                          | sed -e "s,^\([^+-]\),$RTL_SRC/\1,")

echo "[build] RTL_DIR=$RTL_DIR TAG=$TAG DEFINES=$DEFINES -> $OUT"
cd "$ENTRY"
"$VERILATOR" --version
"$VERILATOR" --binary --timing --assert --coverage-user -j "${BUILD_JOBS:-0}" --timescale 1ns/1ps \
  --top-module tb_top -Mdir "$OUT/obj" -o "$OUT/simv" \
  -Wno-fatal -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-CONSTRAINTIGN -Wno-ZERODLY \
  +define+UVM_NO_DPI $DEFINES +incdir+"$UVM_HOME/src" "$UVM_HOME/src/uvm_pkg.sv" \
  "${RTL_FILES[@]}" \
  -f tb/files.f \
  > "$OUT/build.log" 2>&1 || { grep -E '%Error' "$OUT/build.log" | head -40; echo "[build] FAILED (see $OUT/build.log)"; exit 1; }
echo "[build] OK: $OUT/simv"
