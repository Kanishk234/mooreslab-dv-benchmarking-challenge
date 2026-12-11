#!/usr/bin/env python3
"""Keep the two traceability tables of testplan.md consistent.

Section 6 (requirement -> tests) is the source. The "REQ (REQ-)" column of the section 5
test table is generated from it as the exact inverse: a test lists every requirement whose
section 6 row names that test (or "all").

    python3 scripts/gen_trace.py           rewrite the section 5 REQ column in place
    python3 scripts/gen_trace.py --check   exit 1 if the column differs from the inverse
"""
import re
import sys
from collections import OrderedDict

PLAN = "testplan.md"


def split_row(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def expand_req(cell):
    """'REQ-APB-01/02/04' -> ['APB-01', 'APB-02', 'APB-04']"""
    m = re.match(r"REQ-([A-Z]+)-([0-9/]+)$", cell)
    if not m:
        return []
    return [f"{m.group(1)}-{n}" for n in m.group(2).split("/")]


def compress(reqs):
    """['RST-01', 'RST-02', 'AXI-01'] -> 'RST-01/02, AXI-01' (areas in first-seen order, numbers sorted)"""
    groups = OrderedDict()
    for r in reqs:
        area, num = r.split("-")
        groups.setdefault(area, []).append(num)
    return ", ".join(f"{a}-{'/'.join(sorted(set(n)))}" for a, n in groups.items())


def main(argv):
    check = "--check" in argv
    with open(PLAN, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    sec = None
    tests = OrderedDict()          # TS-xx -> line index in section 5
    req_col = None
    trace = []                     # (req, [tests] or "all")
    for i, line in enumerate(lines):
        if line.startswith("## "):
            sec = line.split()[1].rstrip(".")
            continue
        if not line.startswith("|"):
            continue
        cells = split_row(line)
        if sec == "5":
            if "REQ (REQ-)" in cells:
                req_col = cells.index("REQ (REQ-)")
            elif re.match(r"TS-\d\d[a-z]?$", cells[0]) and req_col is not None:
                tests[cells[0]] = i
        elif sec == "6" and cells[0].startswith("REQ-"):
            ts = re.findall(r"TS-\d\d[a-z]?", cells[1])   # TS-06a: scenario-family tests
            every = re.match(r"all\b", cells[1]) is not None
            for r in expand_req(cells[0]):
                trace.append((r, ts, every))
    if req_col is None or not tests or not trace:
        print("GEN-TRACE: could not find the section 5 test table or the section 6 table")
        return 1
    inverse = OrderedDict((t, []) for t in tests)
    for r, ts, every in trace:
        for t in tests:
            if every or t in ts:
                inverse[t].append(r)
    unknown = sorted({t for _, ts, _ in trace for t in ts if t not in tests})
    if unknown:
        print(f"GEN-TRACE: section 6 names tests that section 5 does not define: {' '.join(unknown)}")
        return 1
    diffs = 0
    for t, i in tests.items():
        cells = split_row(lines[i])
        want = compress(inverse[t])
        if cells[req_col] != want:
            diffs += 1
            if check:
                print(f"GEN-TRACE: {t} REQ column '{cells[req_col]}' is not the inverse of section 6: '{want}'")
            cells[req_col] = want
            lines[i] = "| " + " | ".join(cells) + " |"
    untested = [r for r, ts, every in trace if not ts and not every]
    for r in untested:
        print(f"GEN-TRACE: {r} has no test in section 6")
    if check:
        print(f"GEN-TRACE: {len(trace)} requirements, {len(tests)} tests, {diffs} test rows out of date, "
              f"{len(untested)} untested requirements")
        return 1 if diffs or untested else 0
    with open(PLAN, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines))
    print(f"GEN-TRACE: rewrote {diffs} section 5 REQ cells from section 6")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
