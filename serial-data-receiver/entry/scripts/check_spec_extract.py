#!/usr/bin/env python3
"""Diff feature_model/mas_statements.md (statements read from the MAS PDF) against testplan.md §1.

  * every REQ-* a statement names must be defined in testplan.md,
  * every REQ-* defined in testplan.md must be reached by at least one statement,
  * every statement must name a REQ-* or carry a "Scope:" reason,
  * every FEAT-* of §1.4 must be reached through one of its requirements.
Prints CHECK-SPEC-EXTRACT with the counts; exit status 1 on any mismatch.
"""
import re, sys
plan = open("testplan.md", encoding="utf-8").read()
reqs = set(re.findall(r"^\| (REQ-[A-Z]+-\d+) \|", plan, re.M))
rows = [l.split(" | ") for l in open("feature_model/mas_statements.md", encoding="utf-8")
        if re.match(r"^\| SPEC-\d+ \|", l)]
bad, reached = 0, set()
for r in rows:
    sid, ver = r[0].lstrip("| ").strip(), r[-1].rstrip(" |\n")
    named = set(re.findall(r"REQ-[A-Z]+-\d+", ver))
    if not named and not ver.startswith("Scope:"):
        print(f"SPEC-EXTRACT: {sid} names no requirement and gives no Scope: reason"); bad += 1
    for q in sorted(named - reqs):
        print(f"SPEC-EXTRACT: {sid} names {q}, which testplan.md does not define"); bad += 1
    reached |= named & reqs
for q in sorted(reqs - reached):
    print(f"SPEC-EXTRACT: {q} is in testplan.md but no MAS statement leads to it"); bad += 1
# Feature level: each FEAT-* of testplan.md §1.4 must be reached through at least one of its
# requirements, so a feature the plan defines but the MAS never motivates is flagged too.
def expand(spec):
    out = set()
    for part in re.findall(r"REQ-[A-Z]+-\d+(?:\.\.\d+)?", spec):
        m = re.match(r"(REQ-[A-Z]+-)(\d+)(?:\.\.(\d+))?", part)
        lo = int(m.group(2)); hi = int(m.group(3) or lo)
        out |= {f"{m.group(1)}{i:02d}" for i in range(lo, hi + 1)}
    return out
feats = {}
for l in plan.splitlines():
    m = re.match(r"^\| (FEAT-[A-Z]+) \|", l)
    if m:
        feats[m.group(1)] = expand(l.split(" | ")[3])
for f, rs in sorted(feats.items()):
    if not rs & reached:
        print(f"SPEC-EXTRACT: {f} has no requirement reached by a MAS statement"); bad += 1
nf = sum(1 for rs in feats.values() if rs & reached)
print(f"CHECK-SPEC-EXTRACT: {len(rows)} MAS statements, {len(reached)}/{len(reqs)} requirements and {nf}/{len(feats)} features reached, {bad} mismatches")
sys.exit(1 if bad else 0)
