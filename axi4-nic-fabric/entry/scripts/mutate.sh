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
TESTS="${MUT_TESTS:-nic_smoke_test nic_route_test nic_err_test nic_width_test nic_stress_test nic_ilv_test nic_reset_test}"
OUT="$ENTRY/results/mutation_results.md"

# id | file | perl search (literal) | replacement (literal) | intent
MUTANTS=(
"M1|axi_nic_fabric_top.sv|xm_awqos[0*4 +: 4];|4'h0;|AWQOS not forwarded to M0"
"M2|axi_nic_fabric_top.sv|{{7{1'b0}}, xm_awid[0*7 +: 7]}|{{7{1'b0}}, xm_awid[0*7 +: 7] ^ 7'h10}|wrong port field in M0 AWID extension"
"M3|axi_crossbar_rd.v|{2'b11, int_m_axi_rresp}|{2'b10, int_m_axi_rresp}|decode-error reads answer SLVERR instead of DECERR"
"M4|axi_crossbar_wr.v|{2'b11, int_m_axi_bresp}|{2'b00, int_m_axi_bresp}|decode-error writes answer OKAY instead of DECERR"
"M5|arbiter.v|mask_next = {PORTS{1'b1}} << (masked_request_index + 1);|mask_next = {PORTS{1'b1}};|round robin degraded to fixed priority"
"M6|axi_register_rd.v|s_axi_rid_reg   <= temp_s_axi_rid_reg;|s_axi_rid_reg   <= m_axi_rid;|R skid buffer returns the wrong RID after a stall"
"M7|axi_adapter_wr.v|if (s_axi_wstrb[i]) begin|if (1'b1) begin|up-sizer ignores WSTRB"
"M8|axi_adapter_wr.v|m_axi_awprot_next = s_axi_awprot;|m_axi_awprot_next = ~s_axi_awprot;|up-sizer inverts AWPROT"
)

sel=("$@")
mkdir -p "$ENTRY/results"
{ echo "# Mutation results"; echo; echo "Reference: \`dut_bugs/fixed_rtl\` (passes the full regression). Kill tests: \`$TESTS\` (seed 1, stop at first failure)."; echo
  echo "| Mutant | Fault | Result | Killed by | First check |"; echo "|---|---|---|---|---|"; } > "$OUT"
killed=0; total=0
for m in "${MUTANTS[@]}"; do
  IFS='|' read -r id file from to intent <<< "$m"
  if [[ ${#sel[@]} -gt 0 && ! " ${sel[*]} " =~ " $id " ]]; then continue; fi
  total=$((total+1))
  rm -rf "$WORK"; cp -r "$REF" "$WORK"
  FROM="$from" TO="$to" perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/' "$WORK/$file"
  if cmp -s "$REF/$file" "$WORK/$file"; then echo "$id: pattern not found in $file"; echo "| $id | $intent | NOT APPLIED | - | pattern not found |" >> "$OUT"; continue; fi
  tag="mut_$id"
  if ! bash "$ENTRY/scripts/build.sh" "$WORK" "$tag" > /dev/null 2>&1; then
    echo "$id: build failed"; echo "| $id | $intent | BUILD FAILED | - | - |" >> "$OUT"; continue; fi
  res="SURVIVED"; by="-"; first="-"
  for t in $TESTS; do
    if ! out=$(bash "$ENTRY/scripts/run.sh" "$t" 1 "$tag"); then
      res="KILLED"; by="$t"
      first=$(echo "$out" | sed -n 's/.*first: //p' | grep -oE '\[(CHK|SEQ|A|M)[A-Z0-9_-]*\]|%Error[^:]*: [^ ]*' | head -1)
      break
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
