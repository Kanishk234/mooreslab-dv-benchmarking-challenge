#!/usr/bin/env python3
"""Cross-check requirement traceability between testplan.md §5 and testplan_tests.csv.

testplan.md §5 lists, per requirement, the tests that exercise it ("Tests" column); the CSV
lists, per test, the requirements it covers ("REQ" column). Both directions must agree:
  * every test named for REQ-X in §5 lists X in its CSV REQ cell, and
  * every requirement in a test's CSV REQ cell names that test in §5.
Ranges are expanded: "TS-01..09", "TS-01..TS-09", "FRM-01..04", "ERR-02..04".
The §4 test table and the CSV must also carry the same REQ set per test.
Prints one line per mismatch and "CHECK-TRACE: <n> mismatches"; exit status 1 if n > 0.
"""
import csv, re, sys

def expand_ts(text):
    out = set()
    for a, sfx, b in re.findall(r"TS-(\d+)([a-z]?)(?:\.\.(?:TS-)?(\d+))?", text):
        if sfx:                                  # lettered sub-test, e.g. TS-07b: never part of a range
            out.add(f"TS-{int(a):02d}{sfx}"); continue
        lo = int(a); hi = int(b) if b else lo
        out.update(f"TS-{i:02d}" for i in range(lo, hi + 1))
    return out

def expand_req(text):
    out = set()
    for fam, a, b in re.findall(r"(?:REQ-)?([A-Z]{3})-(\d+)(?:\.\.(\d+))?", text):
        lo = int(a); hi = int(b) if b else lo
        out.update(f"REQ-{fam}-{i:02d}" for i in range(lo, hi + 1))
    return out

plan = open("testplan.md", encoding="utf-8").read()
sec = plan[plan.index("## 5. Requirement"):]
sec = sec[:sec.index("\n## ", 3)]
plan_map = {}
for line in sec.splitlines():
    m = re.match(r"\| (REQ-[A-Z]{3}-\d+) \| ([^|]*) \|", line)
    if m:
        plan_map[m.group(1)] = expand_ts(m.group(2))

csv_map = {}
for row in csv.DictReader(open("testplan_tests.csv", encoding="utf-8", newline="")):
    csv_map[row["TS"]] = expand_req(row["REQ"])

# §4 test table REQ column (6th cell) must equal the CSV REQ cell for the same test
sec4 = plan[plan.index("## 4. "):]
sec4 = sec4[:sec4.index("\n## ", 3)]
tab_map = {}
for line in sec4.splitlines():
    cells = [c.strip() for c in line.split("|")]
    if len(cells) > 7 and re.fullmatch(r"TS-\d+[a-z]?", cells[1]) and cells[1] not in tab_map:
        tab_map[cells[1]] = expand_req(cells[6])

bad = 0
for ts in sorted(set(tab_map) | set(csv_map)):
    if tab_map.get(ts) != csv_map.get(ts):
        print(f"TRACE: {ts} REQ set differs between testplan.md §4 {sorted(tab_map.get(ts, []))} and the CSV {sorted(csv_map.get(ts, []))}"); bad += 1
for req, tests in sorted(plan_map.items()):
    for ts in sorted(tests):
        if ts not in csv_map:
            print(f"TRACE: §5 {req} names {ts}, which has no CSV row"); bad += 1
        elif req not in csv_map[ts]:
            print(f"TRACE: §5 {req} names {ts}, but the CSV REQ cell of {ts} does not list {req}"); bad += 1
for ts, reqs in sorted(csv_map.items()):
    for req in sorted(reqs):
        if req not in plan_map:
            print(f"TRACE: CSV {ts} lists {req}, which has no §5 row"); bad += 1
        elif ts not in plan_map[req]:
            print(f"TRACE: CSV {ts} lists {req}, but §5 {req} does not name {ts}"); bad += 1
print(f"CHECK-TRACE: {len(plan_map)} requirements x {len(csv_map)} tests, {bad} mismatches")
sys.exit(1 if bad else 0)
