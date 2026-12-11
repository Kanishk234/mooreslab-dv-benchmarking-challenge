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
#              BUILD_ROOT (default: <entry>/build), BUILD_JOBS (verilator -j; default 0 = all cores),
#              (br_sva is built with +define+BR_SVA_UVM: its failures are also UVM_ERRORs)
#              DEFINES   (e.g. "+define+BR_DW=64" for the 64-bit data-width option)
set -euo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="$(cd "${1:-${RTL_DIR:-$ENTRY/../sample/rtl}}" && pwd)"
TAG="${2:-${TAG:-baseline}}"
VERILATOR="${VERILATOR:-verilator}"
: "${UVM_HOME:?set UVM_HOME to an Accellera uvm-core checkout (see README)}"
OUT="${BUILD_ROOT:-$ENTRY/build}/$TAG"
DEFINES="${DEFINES:-}"
mkdir -p "$OUT"
# Record the data width this build was made for: scripts/fcov_union.py keys the width-dependent
# lines of cov/fcov_exclusions.txt (@dw32 / @dw64) on it, not on the build directory's name.
case " $DEFINES " in *BR_DW=64*) echo "DW=64" ;; *) echo "DW=32" ;; esac > "$OUT/config.txt"

# DUT files from the bundle's own filelist, relative to RTL_DIR (+incdir+. -> RTL_DIR)
mapfile -t RTL_FILES < <(sed -e 's,//.*,,' -e 's/[[:space:]]*$//' -e '/^$/d' "$RTL_DIR/rtl.vf" \
                          | sed -e "s,^+incdir+\.$,+incdir+$RTL_DIR," -e "s,^\([^+-]\),$RTL_DIR/\1,")

echo "[build] RTL_DIR=$RTL_DIR TAG=$TAG DEFINES=$DEFINES -> $OUT"
cd "$ENTRY"
"$VERILATOR" --version
"$VERILATOR" --binary --timing --assert --coverage-user -j "${BUILD_JOBS:-0}" --timescale 1ns/1ps \
  --top-module tb_top -Mdir "$OUT/obj" -o "$OUT/simv" \
  -Wno-fatal -Wno-lint -Wno-style -Wno-SYMRSVDWORD -Wno-CONSTRAINTIGN -Wno-ZERODLY \
  +define+UVM_NO_DPI +define+BR_SVA_UVM $DEFINES +incdir+"$UVM_HOME/src" "$UVM_HOME/src/uvm_pkg.sv" \
  "${RTL_FILES[@]}" \
  -f tb/files.f \
  > "$OUT/build.log" 2>&1 || { grep -E '%Error' "$OUT/build.log" | head -40; echo "[build] FAILED (see $OUT/build.log)"; exit 1; }
echo "[build] OK: $OUT/simv"
