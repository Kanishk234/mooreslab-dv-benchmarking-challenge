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
#                     comma is reported with its line number. The cells are then checked
#                     for content, so a shifted cell is caught even when the count is right:
#                     TS = TS-nn, Owner = a DV-<area> role, Seeds = a seed or seed range or "n/a (...)",
#                     Status = one of Signed off / Signed off with known gap / Open / Waived, and Related_Feature names only FEAT-* and
#                     REQ-* IDs that testplan.md defines (§1.4 and the §1 requirement table).
#                     Content drift: the first ten columns must equal the testplan.md §4 test
#                     table row with the same TS, cell for cell, and both must list the same tests.
#                     A byte figure quoted in a Status or Shipped_RTL cell must appear verbatim in testplan.md.
# Prose counts      : counts written in sentences (FCOV-BINCOUNT quotes, "all N tests", "N UVM
#                     components", "N subscriber components", "N checker modules") must equal
#                     the evidence or the source they count (CHECK-PROSE-COUNTS).
# Scope locations   : every `scope::member` in README.md / testplan.md names a class or
#                     package that declares that member, and on a check-table row that scope
#                     must also raise the row's check ID (a check credited to the wrong class
#                     fails, CHECK-SCOPE).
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
# COV-* tags: every tag that labels a group or coverpoint in cov/ must be defined in testplan.md
# (§6 tag index). The look-behind skips FCOV-* log prefixes and CHK-COV-* check IDs.
cov_missing=0
for tag in $(grep -h -o -P '(?<![A-Z-])COV-[A-Z0-9]+(-[A-Z0-9]+)*' cov/*.sv | sort -u); do
  if ! grep -q -F -- "| $tag |" testplan.md; then
    echo "COV-TAG: '$tag' is used in cov/ but has no row in the testplan.md §6 tag index"
    cov_missing=$((cov_missing+1))
  fi
done
echo "CHECK-COV-TAGS: COV-* tags in cov/ without a testplan.md §6 entry: $cov_missing"
# Feature model: feature_model/feature_model.json (+ .md) must match
# testplan.md and testplan_tests.csv (scripts/gen_feature_model.py --check).
feat_bad=0
python3 scripts/gen_feature_model.py --check || feat_bad=1
# Independent spec extraction (feature_model/mas_statements.md, read from the MAS PDF) against §1.
python3 scripts/check_spec_extract.py || feat_bad=1
csv_bad=0
if [[ -f testplan_tests.csv ]]; then
  csv_bad=$(python3 - testplan_tests.csv <<'PY'
import csv, re, sys
rows = list(csv.reader(open(sys.argv[1], encoding="utf-8", newline="")))
plan = open("testplan.md", encoding="utf-8").read()
feats = set(re.findall(r"^\| (FEAT-[A-Z]+) \|", plan, re.M))
reqs = set(re.findall(r"^\| (REQ-[A-Z]+-\d+) \|", plan, re.M))
head = rows[0]
want, bad = len(head), 0
col = {name: head.index(name) for name in ("TS", "Seeds", "Owner", "Related_Feature", "Status", "Shipped_RTL") if name in head}
rules = {"TS": r"TS-\d\d[a-z]?", "Owner": r"DV-(datapath|errors|reset|random|xprop)", "Seeds": r"\d+(-\d+)?|n/a \(.+\)", "Status": r"Signed off|Signed off with known gap|Open|Waived", "Shipped_RTL": r"\S.*"}
def report(line, row, msg):
    global bad
    print(f"CSV-CELL: testplan_tests.csv line {line} ({row[0]}): {msg}", file=sys.stderr)
    bad += 1
for line, row in enumerate(rows[1:], 2):
    if not row:
        continue
    if len(row) != want:
        print(f"CSV-COLUMNS: testplan_tests.csv line {line} ({row[0]}) has {len(row)} columns, header has {want}", file=sys.stderr)
        bad += 1
        continue
    for name, rx in rules.items():
        if name in col and not re.fullmatch(rx, row[col[name]]):
            report(line, row, f"{name} = '{row[col[name]][:60]}' does not match {rx}")
    if "Related_Feature" in col:
        cell = row[col["Related_Feature"]]
        ids = re.findall(r"\b(?:FEAT-[A-Z]+|REQ-[A-Z]+-\d+)\b", cell)
        if not ids:
            report(line, row, "Related_Feature is empty")
        for i in ids:
            if i not in feats and i not in reqs:
                report(line, row, f"Related_Feature names {i}, which testplan.md does not define")
# Content drift: the first ten CSV columns are the testplan.md §4 test table (TS .. Pass
# criteria), cell for cell, so a row edited in one file and not the other fails here.
md = {}
for l in plan.split("\n"):
    if re.match(r"^\| TS-\d\d[a-z]? \| `", l):
        c = [x.strip() for x in l.strip().strip("|").split(" | ")]
        md[c[0]] = c
for line, row in enumerate(rows[1:], 2):
    if not row or len(row) != want:
        continue
    m = md.get(row[0])
    if m is None:
        report(line, row, "no row with this TS in the testplan.md §4 table")
        continue
    if len(m) != 10:
        report(line, row, f"testplan.md §4 row has {len(m)} cells, expected 10")
        continue
    for i in range(10):
        if m[i] != row[i].strip():
            report(line, row, f"column '{head[i]}' differs from testplan.md §4 (CSV '{row[i][:50]}' vs plan '{m[i][:50]}')")
# The columns after the §4 table (Seeds .. Shipped_RTL): every number it quotes (a fraction
# such as "5/6", a range such as "486–604", any figure of two or more digits) must appear
# verbatim in testplan.md, so a result the plan has since replaced cannot survive in the CSV.
for cname in head[10:]:
    for line, row in enumerate(rows[1:], 2):
        if not row or len(row) != want:
            continue
        cell = re.sub(r"(REQ|FEAT|TS|BUG|ISSUE|AMB|SPEC|CHK|COV|[A-Z]+)-[A-Z0-9]+(?:-\d+)?|§\d+(?:\.\d+)*|0x[0-9A-Fa-f]+", " ", row[col[cname]])
        for fig in re.findall(r"\d+(?:[–-]\d+)?(?:/| of )\d+(?:[–-]\d+)?|\d+[–-]\d+|\d{2,}", cell):
            if fig not in plan and fig.replace("-", "–") not in plan:
                report(line, row, f"column '{cname}' quotes '{fig}', which testplan.md does not contain")
for ts in md:
    if ts not in [r[0] for r in rows[1:] if r]:
        print(f"CSV-CELL: {ts} is in testplan.md §4 but not in testplan_tests.csv", file=sys.stderr)
        bad += 1
print(bad)
PY
  )
  echo "CHECK-CSV: testplan_tests.csv column-count, cell-content and testplan.md §4 drift errors: $csv_bad"
fi
# Traceability: testplan.md §5 (REQ -> tests), the §4 test table and testplan_tests.csv
# (test -> REQs) must name the same pairs in both directions (scripts/check_trace.py).
trace_bad=0
python3 scripts/check_trace.py || trace_bad=1
# Coverage closure table (testplan §6.1) and every quoted bin total against results/evidence/fcov_union.txt
covtab_bad=0
python3 scripts/check_cov_table.py . || covtab_bad=1
# Locations written as `scope::member` in the documents: the scope must be a class or package in
# tb/ tests/ sva/ cov/, and the member a function, task or variable declared inside that scope's
# body, so a check credited to the wrong class (e.g. after a test split) fails here.
scope_bad=0
python3 - <<'PY' || scope_bad=1
import glob, re, sys
src = {f: open(f, encoding="utf-8").read() for d in ("tb", "tests", "sva", "cov") for f in glob.glob(d + "/**/*.sv*", recursive=True)}
docs = "".join(open(f, encoding="utf-8").read() for f in ("README.md", "testplan.md"))
refs = sorted(set(re.findall(r"`(\w+)::(\w+)`", docs)))
bad = 0
for scope, member in refs:
    body = None
    for text in src.values():
        m = re.search(r"^\s*(?:virtual\s+)?(class|package)\s+%s\b(.*?)^\s*end\1\b" % scope, text, re.M | re.S)
        if m:
            body = m.group(2); break
    if body is None:
        print(f"SCOPE: `{scope}::{member}`: no class or package {scope} in tb/ tests/ sva/ cov/", file=sys.stderr); bad += 1
    elif not re.search(r"\b(?:function|task)\b[^;(]*\b%s\s*\(|^\s*[\w\s\[\]:$]*\b%s\b\s*(?:\[[^\]]*\]\s*)*[;=]" % (member, member), body, re.M):
        print(f"SCOPE: `{scope}::{member}`: {scope} declares no {member}", file=sys.stderr); bad += 1
# A check-table row "| CHK-... | ... | ... `scope::member` ... |" must name the scope that raises
# that check ID: the ID has to appear in the scope's body.
rows_chk = 0
for line in open("testplan.md", encoding="utf-8"):
    m = re.match(r"^\| ((?:CHK|X4)[-_][A-Z0-9_-]+) \|", line)
    if not m:
        continue
    for scope, member in re.findall(r"`(\w+)::(\w+)`", line):
        rows_chk += 1
        for text in src.values():
            mm = re.search(r"^\s*(?:virtual\s+)?(class|package)\s+%s\b(.*?)^\s*end\1\b" % scope, text, re.M | re.S)
            if mm:
                if m.group(1) not in mm.group(2):
                    print(f"SCOPE: {m.group(1)} is located at `{scope}::{member}`, but {scope} never raises it", file=sys.stderr); bad += 1
                break
print(f"CHECK-SCOPE: {len(refs)} scope::member locations in README.md / testplan.md ({rows_chk} on check rows), {bad} not found or wrong scope")
sys.exit(1 if bad else 0)
PY
# README mutation table against results/evidence/mutation.txt (generated, never hand-edited)
mut_bad=0
python3 scripts/gen_mutation_table.py --check || mut_bad=1
# The shipped coverage evidence must have passed its own bin-count check (cov/fcov_expected.txt).
if grep -a -q -E 'FCOV-BINCOUNT .* 0 mismatches' results/evidence/fcov_union.txt; then
  echo "CHECK-BINCOUNT: results/evidence/fcov_union.txt reports 0 bin-count mismatches"
else
  echo "CHECK-BINCOUNT: results/evidence/fcov_union.txt has a bin-count mismatch or no FCOV-BINCOUNT line"; mut_bad=1
fi
# Prose counts (CHECK-PROSE-COUNTS): numbers written in sentences must match what they count.
#   "FCOV-BINCOUNT ... N points/crosses checked, sum of declared goal bins M" = results/evidence/fcov_union.txt
#   "all N [UVM] tests"                       = tests in tests/fixed.list + tests/directed.list + tests/random.list
#   "N UVM components subscribe" / "N subscriber components" = coverage subscriber classes in cov/
#   "N [assertion] checker modules"           = SER_SVA_BOUND registrations in sva/
prose_bad=0
python3 - <<'PY' || prose_bad=1
import re, glob, sys
W = {w: i for i, w in enumerate("zero one two three four five six seven eight nine ten eleven twelve".split())}
def num(t): return int(t) if t.isdigit() else W.get(t.lower(), -1)
docs = {f: open(f, encoding="utf-8").read() for f in ["README.md", "testplan.md", "results/regression_summary.md"]}
ev = open("results/evidence/fcov_union.txt", encoding="utf-8", errors="replace").read()
m = re.search(r"FCOV-BINCOUNT \S+ (\d+) points/crosses checked, sum of declared goal bins (\d+)", ev)
tests = set()
for f in ["tests/fixed.list", "tests/directed.list", "tests/random.list"]:
    for line in open(f, encoding="utf-8"):
        line = line.split("#")[0].strip()
        if line: tests.add(line.split(":")[-1].split()[0])
subs = sum(len(re.findall(r"^class serial_\w+_cov extends uvm_(?:subscriber|component)\b", open(f, encoding="utf-8").read(), re.M))
           for f in glob.glob("cov/serial_*_cov.sv"))
chk = sum(len(re.findall(r"^\s*`SER_SVA_BOUND\(", open(f, encoding="utf-8").read(), re.M)) for f in glob.glob("sva/*.sv"))
rules = [
    (r"(\d+) points/crosses checked, sum of declared goal bins (\d+)", lambda g: (int(g[0]), int(g[1])) == (int(m.group(1)), int(m.group(2))) if m else False, "FCOV-BINCOUNT quote"),
    (r"\ball (\w+) (?:UVM )?tests\b", lambda g: num(g[0]) == len(tests), f"test count ({len(tests)})"),
    (r"\b(\w+) UVM components subscribe", lambda g: num(g[0]) == subs, f"coverage subscribers ({subs})"),
    (r"\b(\w+) subscriber components\b", lambda g: num(g[0]) == subs, f"coverage subscribers ({subs})"),
    (r"\b(\w+) (?:assertion )?checker modules\b", lambda g: num(g[0]) == chk, f"bound checker modules ({chk})"),
]
n = bad = 0
for f, t in docs.items():
    for pat, ok, what in rules:
        for mm in re.finditer(pat, t, re.I):
            g = mm.groups()
            if num(g[0]) < 0 and not g[0].isdigit(): continue
            n += 1
            if not ok(g):
                bad += 1
                print(f"PROSE-COUNT: {f}: '{mm.group(0)}' does not match the {what}", file=sys.stderr)
print(f"CHECK-PROSE-COUNTS: {n} counts in prose checked, {bad} mismatches")
sys.exit(1 if bad else 0)
PY
[[ $missing -eq 0 && $csv_bad -eq 0 && $cov_missing -eq 0 && $feat_bad -eq 0 && $trace_bad -eq 0 && $covtab_bad -eq 0 && $mut_bad -eq 0 && $scope_bad -eq 0 && $prose_bad -eq 0 ]]
