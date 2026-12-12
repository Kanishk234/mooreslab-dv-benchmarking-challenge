#!/usr/bin/env python3
"""gen_feature_model.py - build the machine-readable feature model from the test plan.

    python3 scripts/gen_feature_model.py           (run from entry/) write the JSON
    python3 scripts/gen_feature_model.py --check   exit 1 if the JSON is out of date

Output: feature_model/feature_model.json and feature_model/feature_model.md (primary), mirrored
        byte-for-byte to reports/extract-verification-features-report/moore-report.json / .md

Sources, all in this entry, so the model cannot drift from the plan:
  testplan.md section 1    requirement table      REQ-* id, statement, MAS sections
  testplan.md section 1.4  feature table          FEAT-* id, description, MAS sections, REQ ranges
  testplan.md section 5    traceability table     per REQ: tests, checks, coverage
  testplan_tests.csv       test table             per test: name, Related_Feature (FEAT: REQ list)
  feature_model/mas_index.txt  the MAS table of contents (21 sections), transcribed from the MAS;
                           every section must be cited by a feature or carry a reason

Every requirement must belong to exactly one feature, and every REQ named by a test's
Related_Feature must exist; otherwise the script exits 1. Tooling can join tests to
features or to single requirements through the ids in the JSON.
"""
import csv
import json
import re
import sys

OUT = "feature_model/feature_model.json"
OUT_MD = OUT[:-5] + ".md"   # human-readable twin of the same model
# Mirror at the conventional report path, same bytes (kept for tools that look there)
MIRRORS = [("reports/extract-verification-features-report/moore-report.json",
            "reports/extract-verification-features-report/moore-report.md")]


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
    for a, sfx, b in re.findall(r"TS-(\d+)([a-z]?)(?:\.\.(?:TS-)?(\d+))?", cell):
        if sfx:                                  # lettered sub-test, e.g. TS-07b
            ids.add(f"TS-{int(a):02d}{sfx}"); continue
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
                      "priority": r[4] if len(r) > 4 else "",
                      "requirements": [reqs[i] for i in ids if i in reqs]})
        if len(r) < 5 or r[4] not in ("P1", "P2", "P3"):
            errors.append(f"{r[0]} has no priority (P1/P2/P3) in testplan.md section 1.4")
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
        # The REQ column (e.g. "FRM-01, OUT-01..02") and Related_Feature must name the same set.
        claimed = set()
        for tok in [t.strip() for t in row.get("REQ", "").split(",") if t.strip()]:
            m = re.match(r"([A-Z]+)-(\d+)(?:\.\.(\d+))?$", tok)
            if not m:
                errors.append(f"{row['TS']} REQ column token '{tok}' is not FAM-NN or FAM-NN..MM")
                continue
            lo, hi = int(m.group(2)), int(m.group(3) or m.group(2))
            claimed |= {f"REQ-{m.group(1)}-{n:02d}" for n in range(lo, hi + 1)}
        linked = {i for l in links for i in l["requirements"]}
        for i in sorted(claimed - linked):
            errors.append(f"{row['TS']} REQ column claims {i}, but Related_Feature does not list it")
        for i in sorted(linked - claimed):
            errors.append(f"{row['TS']} Related_Feature lists {i}, but the REQ column does not claim it")
        tests.append({"id": row["TS"], "name": row.get("Test", ""), "type": row.get("Type", ""),
                      "seeds": row.get("Seeds", ""), "status": row.get("Status", ""), "features": links})
    for f in feats:
        f["tests"] = sorted({t["id"] for t in tests for l in t["features"] if l["feature"] == f["id"]})
    # MAS anchor: every section of the MAS table of contents is cited by a feature or scoped out
    cited = {}
    for f in feats:
        for n in re.findall(r"\u00a7(\d+)", f["mas_sections"]):
            cited.setdefault(int(n), []).append(f["id"])
    mas = []
    for line in open("feature_model/mas_index.txt", encoding="utf-8"):
        if not line.strip() or line.startswith("#"):
            continue
        num, title, reason = [c.strip() for c in (line.rstrip("\n") + "|").split("|")[:3]]
        n = int(num)
        fs = sorted(set(cited.get(n, [])))
        if not fs and not reason:
            errors.append(f"MAS section {n} ({title}) is cited by no feature and has no reason in feature_model/mas_index.txt")
        if fs and reason:
            errors.append(f"MAS section {n} ({title}) is cited by {fs} but mas_index.txt also scopes it out")
        mas.append({"section": n, "title": title, "features": fs, "scope_out_reason": reason})
    for n in cited:
        if n not in [m["section"] for m in mas]:
            errors.append(f"a feature cites MAS section {n}, which is not in the MAS table of contents")
    model = {"schema": "moore-feature-model/1", "dut": "serial_dp (MAS-SERIAL-RX-001)",
             "generated_by": "scripts/gen_feature_model.py from testplan.md, testplan_tests.csv and feature_model/mas_index.txt",
             "mas_sections": mas, "features": feats, "tests": tests}
    return model, errors


def render_md(model):
    """The same model as Markdown: one table of features -> requirements -> tests, then tests -> features."""
    out = ["# Feature model", "",
           f"Generated by `scripts/gen_feature_model.py` from `testplan.md` and `testplan_tests.csv`; the JSON twin "
           f"`feature_model/feature_model.json` (entry root; mirrored as `reports/extract-verification-features-report/moore-report.json`) holds the same data (schema `{model['schema']}`). DUT: {model['dut']}. "
           f"{len(model['features'])} features, {sum(len(f['requirements']) for f in model['features'])} requirements, "
           f"{len(model['tests'])} tests.", "",
           "| Feature | Priority | MAS | Requirement | Tests (traceability) | Tests that list the feature |", "|---|---|---|---|---|---|"]
    for f in model["features"]:
        for k, r in enumerate(f["requirements"]):
            first = k == 0
            out.append(f"| {f['id'] if first else ''} | {f['priority'] if first else ''} | {f['mas_sections'] if first else ''} | {r['id']} | "
                       f"{', '.join(r.get('tests', [])) or '-'} | {', '.join(f['tests']) if first else ''} |")
    out += ["", "MAS table of contents (`feature_model/mas_index.txt`): every section is cited by a feature or scoped out with a reason.", "",
            "| MAS section | Title | Features | Out of scope because |", "|---|---|---|---|"]
    for m in model["mas_sections"]:
        out.append(f"| \u00a7{m['section']} | {m['title']} | {', '.join(m['features']) or '-'} | {m['scope_out_reason'] or '-'} |")
    out += ["", "| Test | Name | Type | Seeds | Features (requirements) |", "|---|---|---|---|---|"]
    for t in model["tests"]:
        feats = "; ".join(f"{l['feature']} ({', '.join(l['requirements'])})" for l in t["features"])
        out.append(f"| {t['id']} | `{t['name']}` | {t['type']} | {t['seeds']} | {feats} |")
    return "\n".join(out) + "\n"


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
        try:
            cur_md = open(OUT_MD, encoding="utf-8").read()
        except OSError:
            cur_md = ""
        stale = cur != text or cur_md != render_md(model)
        for mj, mm in MIRRORS:
            for path, want in ((mj, text), (mm, render_md(model))):
                try:
                    stale = stale or open(path, encoding="utf-8").read() != want
                except OSError:
                    stale = True
        print(f"CHECK-FEATURE-MODEL: {OUT} {'is OUT OF DATE (run scripts/gen_feature_model.py)' if stale else 'matches the plan'}; "
              f"{len(model['features'])} features, {sum(len(f['requirements']) for f in model['features'])} requirements, "
              f"{len(model['tests'])} tests, {len(errors)} errors")
        return 1 if (stale or errors) else 0
    import os
    for pj, pm in [(OUT, OUT_MD)] + MIRRORS:
        os.makedirs(os.path.dirname(pj), exist_ok=True)
        with open(pj, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
        with open(pm, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(render_md(model))
    print(f"wrote {OUT}: {len(model['features'])} features, {len(model['tests'])} tests, {len(errors)} errors")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
