#!/usr/bin/env python3
"""Diff feature_model/mas_statements.md (statements read from the MAS PDF) against testplan.md §1.

  * every REQ-* a statement names must be defined in testplan.md,
  * every REQ-* defined in testplan.md must be reached by at least one statement,
  * every statement must name a REQ-* or carry a "Scope:" reason.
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
print(f"CHECK-SPEC-EXTRACT: {len(rows)} MAS statements, {len(reached)}/{len(reqs)} requirements reached, {bad} mismatches")
sys.exit(1 if bad else 0)
