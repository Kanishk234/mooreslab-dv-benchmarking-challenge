#!/usr/bin/env bash
# Traceability lint: every check, assertion, cover and coverage identifier that the
# documents name must exist in the verification source. It catches a document that
# still refers to a renamed or removed item, e.g. a coverpoint renamed in cov/ but not
# in testplan.md.
#
#   scripts/check_docs.sh          exit 0 if every referenced identifier is defined
#
# Documents scanned : testplan.md, testplan_tests.csv, README.md, dut_bugs/*.md, results/*.md
# Source searched   : tb/ sva/ cov/ tests/ scripts/, plus the RTL under dut_bugs/ (a bug
#                     report may quote an RTL identifier) (comments included; an identifier that
#                     only appears in a comment is still reported by name, so the source is
#                     the single place it is defined or explained)
# Identifier classes: cp_* x_* cg_* (coverage), A_* C_* WB_* WC_* X4_* (assertions and
#                     covers), CHK-* SEQ-* (scoreboard and sequence checks). Wildcards in
#                     the documents (A_*, CHK-SB-*) and file names are skipped.
# CSV structure     : every row of testplan_tests.csv must parse (RFC 4180 quoting) to the
#                     same number of columns as its header, so a cell with an unquoted
#                     comma is reported with its line number.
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
csv_bad=0
if [[ -f testplan_tests.csv ]]; then
  csv_bad=$(python3 - testplan_tests.csv <<'PY'
import csv, sys
rows = list(csv.reader(open(sys.argv[1], encoding="utf-8", newline="")))
want, bad = len(rows[0]), 0
for line, row in enumerate(rows[1:], 2):
    if row and len(row) != want:
        print(f"CSV-COLUMNS: testplan_tests.csv line {line} ({row[0]}) has {len(row)} columns, header has {want}", file=sys.stderr)
        bad += 1
print(bad)
PY
  )
  echo "CHECK-CSV: testplan_tests.csv rows with a column count different from the header: $csv_bad"
fi
[[ $missing -eq 0 && $csv_bad -eq 0 ]]
