#!/usr/bin/env bash
# Source me:  source common/setup_env.sh
# Puts Verilator 5.049 (oss-cad-suite) and z3 on PATH and points UVM_HOME at
# Accellera uvm-core 2020.3.1, downloading it into tools/ on first use.
_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export OSS_CAD="${OSS_CAD:-$HOME/oss-cad-suite}"
export PATH="$OSS_CAD/bin:$PATH"
export VERILATOR="${VERILATOR:-$OSS_CAD/bin/verilator}"
export UVM_HOME="${UVM_HOME:-$_REPO/tools/uvm-core}"
if [[ ! -f "$UVM_HOME/src/uvm_pkg.sv" ]]; then
  mkdir -p "$_REPO/tools"
  curl -sL https://github.com/accellera-official/uvm-core/archive/refs/tags/2020.3.1.tar.gz \
    | tar xz -C "$_REPO/tools" && mv "$_REPO/tools/uvm-core-2020.3.1" "$UVM_HOME"
fi
echo "VERILATOR=$VERILATOR ($("$VERILATOR" --version))"
echo "UVM_HOME=$UVM_HOME"
