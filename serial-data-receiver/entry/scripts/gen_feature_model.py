#!/usr/bin/env python3
"""gen_feature_model.py - build the machine-readable feature model from the test plan.

    python3 scripts/gen_feature_model.py           (run from entry/) write the JSON
    python3 scripts/gen_feature_model.py --check   exit 1 if the JSON is out of date

Output: reports/extract-verification-features-report/moore-report.json

Sources, all in this entry, so the model cannot drift from the plan:
  testplan.md section 1    requirement table      REQ-* id, statement, MAS sections
  testplan.md section 1.4  feature table          FEAT-* id, description, MAS sections, REQ ranges
  testplan.md section 5    traceability table     per REQ: tests, checks, coverage
  testplan_tests.csv       test table             per test: name, Related_Feature (FEAT: REQ list)

Every requirement must belong to exactly one feature, and every REQ named by a test's
Related_Feature must exist; otherwise the script exits 1. Tooling can join tests to
features or to single requirements through the ids in the JSON.
"""
import csv
import json
import re
import sys

OUT = "reports/extract-verification-features-report/moore-report.json"


def table_rows(text, first_cell_rx):
    rows = []
    for line in text.split("\n"):
        if not line.startswith("| "):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split(" | ")]
        if re.fullmatch(first_cell_rx, cells[0]):
            rows.append(cells)
    return rows


def expand(ranges):
    """'REQ-FRM-01..04, REQ-PAR-01' or 'FRM-01..04, OUT-01' -> list of REQ ids."""
    out = []
    for g, a, b in re.findall(r"(?:REQ-)?([A-Z]{3})-(\d+)(?:\.\.(\d+))?", ranges):
        for n in range(int(a), int(b or a) + 1):
            out.append(f"REQ-{g}-{n:02d}")
    return out


def tests_of(cell):
    """'TS-01..09 (...); also TS-09, TS-10' -> sorted unique TS ids."""
    ids = set()
    for a, b in re.findall(r"TS-(\d+)(?:\.\.(?:TS-)?(\d+))?", cell):
        for n in range(int(a), int(b or a) + 1):
            ids.add(f"TS-{n:02d}")
    return sorted(ids)


def build():
    plan = open("testplan.md", encoding="utf-8").read()
    sec1 = plan.split("### 1.1")[0]
    sec14 = plan.split("### 1.4")[1].split("\n## ")[0]
    sec5 = plan.split("## 5.")[1].split("\n## ")[0]
    reqs = {r[0]: {"id": r[0], "statement": r[1], "mas_sections": r[2]}
            for r in table_rows(sec1, r"REQ-[A-Z]+-\d+") if len(r) >= 3}
    for r in table_rows(sec5, r"REQ-[A-Z]+-\d+"):
        if r[0] in reqs and len(r) >= 4:
            reqs[r[0]].update({"tests": tests_of(r[1]), "tests_text": r[1], "checks": r[2], "coverage": r[3]})
    feats, errors, owner = [], [], {}
    for r in table_rows(sec14, r"FEAT-[A-Z]+"):
        ids = expand(r[3])
        for i in ids:
            if i not in reqs:
                errors.append(f"{r[0]} names {i}, which the requirement table does not define")
            if i in owner:
                errors.append(f"{i} belongs to both {owner[i]} and {r[0]}")
            owner[i] = r[0]
        feats.append({"id": r[0], "description": r[1], "mas_sections": r[2],
                      "requirements": [reqs[i] for i in ids if i in reqs]})
    for i in reqs:
        if i not in owner:
            errors.append(f"{i} belongs to no feature in testplan.md section 1.4")
    tests = []
    rows = list(csv.DictReader(open("testplan_tests.csv", encoding="utf-8", newline="")))
    for row in rows:
        rf = row.get("Related_Feature", "")
        links = []
        for part in [p.strip() for p in rf.split(";") if p.strip()]:
            fid, _, rest = part.partition(":")
            ids = re.findall(r"REQ-[A-Z]+-\d+", rest)
            for i in ids:
                if i not in reqs:
                    errors.append(f"{row['TS']} Related_Feature names {i}, which is not defined")
                elif owner.get(i) != fid.strip():
                    errors.append(f"{row['TS']} lists {i} under {fid.strip()}, but it belongs to {owner.get(i)}")
            links.append({"feature": fid.strip(), "requirements": ids})
        tests.append({"id": row["TS"], "name": row.get("Test", ""), "type": row.get("Type", ""),
                      "seeds": row.get("Seeds", ""), "status": row.get("Status", ""), "features": links})
    for f in feats:
        f["tests"] = sorted({t["id"] for t in tests for l in t["features"] if l["feature"] == f["id"]})
    model = {"schema": "moore-feature-model/1", "dut": "serial_dp (MAS-SERIAL-RX-001)",
             "generated_by": "scripts/gen_feature_model.py from testplan.md and testplan_tests.csv",
             "features": feats, "tests": tests}
    return model, errors


def main(argv):
    model, errors = build()
    for e in errors:
        print(f"FEATURE-MODEL: {e}", file=sys.stderr)
    text = json.dumps(model, indent=2, ensure_ascii=False) + "\n"
    if "--check" in argv:
        try:
            cur = open(OUT, encoding="utf-8").read()
        except OSError:
            cur = ""
        stale = cur != text
        print(f"CHECK-FEATURE-MODEL: {OUT} {'is OUT OF DATE (run scripts/gen_feature_model.py)' if stale else 'matches the plan'}; "
              f"{len(model['features'])} features, {sum(len(f['requirements']) for f in model['features'])} requirements, "
              f"{len(model['tests'])} tests, {len(errors)} errors")
        return 1 if (stale or errors) else 0
    import os
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    print(f"wrote {OUT}: {len(model['features'])} features, {len(model['tests'])} tests, {len(errors)} errors")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
