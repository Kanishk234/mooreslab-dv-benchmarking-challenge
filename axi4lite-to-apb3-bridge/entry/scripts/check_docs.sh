#!/usr/bin/env bash
# Traceability lint: every check, assertion, cover and coverage identifier that the
# documents name must exist in the verification source. It catches a document that
# still refers to a renamed or removed item, e.g. a coverpoint renamed in cov/ but not
# in testplan.md.
#
#   scripts/check_docs.sh          exit 0 if every referenced identifier is defined and the
#                                  testplan traceability tables agree (scripts/gen_trace.py --check)
#
# Documents scanned : testplan.md, testplan_tests.csv, README.md, dut_bugs/*.md, results/*.md
# Source searched   : tb/ sva/ cov/ tests/ scripts/, plus the RTL under dut_bugs/ (a bug
#                     report may quote an RTL identifier) (comments included; an identifier that
#                     only appears in a comment is still reported by name, so the source is
#                     the single place it is defined or explained)
# Identifier classes: cp_* x_* cg_* (coverage), A_* C_* WB_* WC_* X4_* (assertions and
#                     covers), CHK-* SEQ-* (scoreboard and sequence checks). Wildcards in
#                     the documents (A_*, CHK-SB-*) and file names are skipped.
set -uo pipefail
ENTRY="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ENTRY"
DOCS=$(ls testplan.md testplan_tests.csv README.md dut_bugs/*.md results/*.md 2>/dev/null)
SRC_DIRS=$(ls -d tb sva cov tests scripts 2>/dev/null)
ids=$(grep -h -o -E '\b(cp_[a-z0-9_]+|x_[a-z0-9_]+|cg_[a-z0-9_]+|(A|C|WB|WC|X4)_[A-Z0-9_]*[A-Z0-9]|(CHK|SEQ)-[A-Z0-9-]*[A-Z0-9])\b' $DOCS |
      sort -u)
missing=0; n=0
for id in $ids; do
  n=$((n+1))
  if ! grep -r -q -F -- "$id" $SRC_DIRS && ! grep -r -q -F --include='*.v' --include='*.sv' -- "$id" dut_bugs 2>/dev/null; then
    echo "MISSING: '$id' is named in: $(grep -l -F -- "$id" $DOCS | tr '\n' ' ')"
    missing=$((missing+1))
  fi
done
echo "CHECK-DOCS: $n identifiers referenced by the documents, $missing not found in ${SRC_DIRS//$'\n'/ }"
# testplan section 5 REQ column must be the exact inverse of the section 6 traceability table
python3 scripts/gen_trace.py --check || missing=$((missing+1))
python3 scripts/gen_feature_model.py --check || missing=$((missing+1))   # feature model in step with the plan
# Traceability: every (requirement, test) pair claimed in the traceability table is in that
# test's REQ cell of the test table, and vice versa (scripts/check_trace.py).
python3 "$(dirname "$0")/check_trace.py" "$(dirname "$0")/.." || missing=$((missing+1))
[[ $missing -eq 0 ]]
