#!/usr/bin/env python3
"""gen_feature_model.py - write the machine-readable feature model of this entry's test plan.

Reads testplan.md: the requirements table (section REQ_SEC), the test table (TEST_SEC) and
the traceability table (TRACE_SEC: requirement -> tests / checks / coverage). A feature is one
requirement family (REQ-<FAM>-*). Writes reports/extract-verification-features-report/
moore-report.json and its Markdown twin moore-report.md (the same model as tables).

    python3 scripts/gen_feature_model.py           (run from entry/) write both files
    python3 scripts/gen_feature_model.py --check   exit 1 if either file is out of date,
                                                   or a requirement has no test
"""
import json
import os
import re
import sys

DUT = "wrr_arbiter (weighted round-robin arbiter)"
REQ_SEC, TEST_SEC, TRACE_SEC = "1", "4", "5"
PLAN = "testplan.md"
OUT = "feature_model/feature_model.json"   # primary, at the top of the entry
# byte-identical mirror at the conventional report path (kept for tools that look there)
MIRRORS = [("reports/extract-verification-features-report/moore-report.json",
            "reports/extract-verification-features-report/moore-report.md")]
OUT_MD = OUT[:-5] + ".md"
TS = r"TS-\d+[a-z]?"


def sections(text):
    out, cur = {}, None
    for line in text.split("\n"):
        m = re.match(r"## (\d+)\.", line)
        if m:
            cur = m.group(1)
            out[cur] = []
        elif cur:
            out[cur].append(line)
    return out


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def expand_reqs(cell):
    """'REQ-GNT-01/02' -> ['REQ-GNT-01', 'REQ-GNT-02']; 'REQ-RST-01..03' -> 01, 02, 03"""
    m = re.match(r"REQ-([A-Z]+)-(\d+)((?:/\d+)*)(?:\.\.(\d+))?$", cell)
    if not m:
        return []
    fam, first, more, last = m.groups()
    nums = [first] + [n for n in more.split("/") if n]
    if last:
        nums = [f"{n:0{len(first)}d}" for n in range(int(first), int(last) + 1)]
    return [f"REQ-{fam}-{n}" for n in nums]


def expand_tests(cell, order):
    """Test IDs named in a cell, with ranges 'TS-01..TS-09' / 'TS-01..09' expanded over the test table order."""
    if re.match(r"(all|every)\b", cell, re.I):
        return list(order)
    found = []
    for a, b in re.findall(r"(" + TS + r")(?:\s*\.\.\s*(?:TS-)?(\d+[a-z]?))?", cell):
        if b:
            b = "TS-" + b
            if a in order and b in order:
                found += order[order.index(a):order.index(b) + 1]
                continue
        found.append(a)
    return found


def build():
    sec = sections(open(PLAN, encoding="utf-8").read())
    reqs = {}
    for line in sec.get(REQ_SEC, []):
        if line.startswith("| REQ-"):
            c = cells(line)
            for i in expand_reqs(c[0]):
                reqs[i] = {"id": i, "statement": c[1], "mas_sections": c[2] if len(c) > 2 else "",
                           "tests": [], "checks": "", "coverage": ""}
    tests, header, done = [], None, False
    for line in sec.get(TEST_SEC, []):
        if not line.startswith("|"):
            done = done or bool(tests)   # the main test table has ended; later tables are sub-scenarios
            continue
        if done:
            continue
        c = cells(line)
        if c[0] in ("ID", "TS") and "Test" in c:
            header = c
        elif header and re.match(TS + r"$", c[0]) and c[0] not in [t["id"] for t in tests]:
            row = dict(zip(header, c))
            req_col = next((v for k, v in row.items() if k.upper().startswith("REQ")), "")
            tests.append({"id": c[0], "name": row.get("Test", c[1]).strip("`").split()[0].strip("`"),
                          "type": row.get("Type", ""), "priority": row.get("Priority", row.get("Pri", "")),
                          "requirements_text": req_col})
    order = [t["id"] for t in tests]
    errors = []
    for line in sec.get(TRACE_SEC, []):
        if not line.startswith("| REQ-"):
            continue
        c = cells(line)
        ts = expand_tests(c[1], order)
        for i in expand_reqs(c[0]):
            if i not in reqs:
                errors.append(f"traceability names {i}, which the requirement table does not define")
                continue
            reqs[i].update({"tests": sorted(set(ts), key=lambda s: (int(re.sub(r"\D", "", s)), s)),
                            "checks": c[2] if len(c) > 2 else "", "coverage": c[3] if len(c) > 3 else ""})
    untraced = [i for i, r in reqs.items() if not r["tests"]]
    errors += [f"{i} has no test in the traceability table" for i in untraced]
    fam = {}
    for r in reqs.values():
        fam.setdefault(r["id"].split("-")[1], []).append(r)
    features = [{"id": "FEAT-" + f, "requirements": rs,
                 "tests": sorted({t for r in rs for t in r["tests"]}, key=lambda s: (int(re.sub(r"\D", "", s)), s))}
                for f, rs in fam.items()]
    model = {"schema": "moore-feature-model/1", "dut": DUT,
             "generated_by": f"scripts/gen_feature_model.py from testplan.md sections {REQ_SEC}, {TEST_SEC} and {TRACE_SEC}",
             "features": features, "tests": tests, "untraced_requirements": untraced}
    return model, errors


def render_md(model):
    n_req = sum(len(f["requirements"]) for f in model["features"])
    out = ["# Feature model", "",
           f"Generated by `scripts/gen_feature_model.py` from `testplan.md`; `feature_model/feature_model.json` (mirrored as `reports/extract-verification-features-report/moore-report.json`) holds "
           f"the same model. {len(model['features'])} features, {n_req} requirements, {len(model['tests'])} tests, "
           f"{len(model['untraced_requirements'])} untraced requirements.", "",
           "| Feature | Requirement | MAS | Tests |", "|---|---|---|---|"]
    for f in model["features"]:
        for k, r in enumerate(f["requirements"]):
            out.append(f"| {f['id'] if k == 0 else ''} | {r['id']} | {r['mas_sections']} | {', '.join(r['tests']) or '-'} |")
    out += ["", "| Test | Name | Type | Priority | Requirements |", "|---|---|---|---|---|"]
    for t in model["tests"]:
        out.append(f"| {t['id']} | `{t['name']}` | {t['type']} | {t['priority']} | {t['requirements_text']} |")
    return "\n".join(out) + "\n"


def main(argv):
    model, errors = build()
    for e in errors:
        print(f"FEATURE-MODEL: {e}", file=sys.stderr)
    text = json.dumps(model, indent=2, ensure_ascii=False) + "\n"
    md = render_md(model)
    n_req = sum(len(f["requirements"]) for f in model["features"])
    if "--check" in argv:
        paths = [(OUT, OUT_MD)] + MIRRORS
        stale = any((open(p, encoding="utf-8").read() if os.path.exists(p) else "") != t
                    for pj, pm in paths for p, t in ((pj, text), (pm, md)))
        print(f"CHECK-FEATURE-MODEL: {OUT} {'is OUT OF DATE (run scripts/gen_feature_model.py)' if stale else 'matches the plan'}; "
              f"{len(model['features'])} features, {n_req} requirements, {len(model['tests'])} tests, {len(errors)} errors")
        return 1 if (stale or errors) else 0
    for pj, pm in [(OUT, OUT_MD)] + MIRRORS:
        os.makedirs(os.path.dirname(pj), exist_ok=True)
        with open(pj, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
        with open(pm, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(md)
    print(f"wrote {OUT} and {OUT_MD}: {len(model['features'])} features, {n_req} requirements, "
          f"{len(model['tests'])} tests, {len(errors)} errors")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
