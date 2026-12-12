#!/usr/bin/env python3
"""scripts/check_cov_table.py [ENTRY_DIR]: the testplan §6.1 cross-cell table against the evidence.

For every row of the "Cross cells" table in testplan.md:
  - Total - Excluded must equal Reachable;
  - Reachable must equal the goal-bin count that scripts/fcov_union.py reports for that
    coverpoint or cross (FCOV-POINT ... <group>.<name> goal=N in results/evidence/fcov_union.txt).
Also every "N/N" or "N / N" bin total quoted in README.md, testplan.md and
results/regression_summary.md next to the word "bins" or "goal" must equal the union ALL total,
every per-group figure quoted as "<group> H/G" (cg_fsm, serial_frame_cg, ...) must equal that
group's FCOV-UNION line, and every exclusion count quoted as "illegal_bins / ignore_bins (N)"
must equal the union's ALL exclusion count.
Prints CHECK-COV-TABLE: ... mismatches; exit 1 on any mismatch.
"""
import os
import re
import sys

root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
plan = open(os.path.join(root, 'testplan.md'), encoding='utf-8').read()
union_path = os.path.join(root, 'results', 'evidence', 'fcov_union.txt')
if not os.path.exists(union_path):
    print('CHECK-COV-TABLE: results/evidence/fcov_union.txt missing (run scripts/collect_evidence.sh)')
    sys.exit(1)
union = open(union_path, encoding='utf-8', errors='replace').read()

goal = {}
for name, g in re.findall(r'^FCOV-POINT fixed \S+?\.(\w+)\s+goal=(\d+)', union, re.M):
    goal[name] = int(g)
m = re.search(r'^FCOV-UNION fixed ALL\s+bins_hit=(\d+)/(\d+)', union, re.M)
all_total = int(m.group(2)) if m else None
group = {g: (int(h), int(t)) for g, h, t in re.findall(r'^FCOV-UNION fixed (\w+)\s+bins_hit=(\d+)/(\d+)', union, re.M)}
m = re.search(r'^FCOV-UNION fixed ALL\s+.*excluded illegal/ignore: (\d+)', union, re.M)
all_excl = int(m.group(1)) if m else None

bad = 0
rows = 0
sec = re.search(r'^Cross cells\..*?\n((?:\|.*\n)+)', plan, re.M | re.S)
if not sec:
    print('CHECK-COV-TABLE: no "Cross cells." table in testplan.md'); sys.exit(1)
for line in sec.group(1).splitlines()[2:]:
    c = [x.strip() for x in line.strip().strip('|').split('|')]
    nm = re.search(r'`(\w+)`', c[0])
    if not nm or len(c) < 4:
        continue
    rows += 1
    name = nm.group(1)
    total, excl, reach = (int(c[1]), int(c[2]), int(c[3]))
    if total - excl != reach:
        print('COV-TABLE: %s: Total %d - Excluded %d != Reachable %d' % (name, total, excl, reach)); bad += 1
    if name not in goal:
        print('COV-TABLE: %s: not in fcov_union.txt' % name); bad += 1
    elif goal[name] != reach:
        print('COV-TABLE: %s: Reachable %d but the union goal is %d' % (name, reach, goal[name])); bad += 1

quoted = 0
if all_total is not None:
    for doc in ('README.md', 'testplan.md', os.path.join('results', 'regression_summary.md')):
        p = os.path.join(root, doc)
        if not os.path.exists(p):
            continue
        for n, line in enumerate(open(p, encoding='utf-8'), 1):
            for a, b in re.findall(r'\b(\d{3,4})\s*/\s*(\d{3,4})\b(?=[^|]{0,40}?\b(?:bins|goal))', line):
                quoted += 1
                if int(a) != all_total or int(b) != all_total:
                    print('COV-TABLE: %s:%d quotes %s/%s, the union ALL total is %d' % (doc, n, a, b, all_total)); bad += 1
grp_quoted = 0
for doc in ('README.md', 'testplan.md', os.path.join('results', 'regression_summary.md')):
    p = os.path.join(root, doc)
    if not os.path.exists(p):
        continue
    for n, line in enumerate(open(p, encoding='utf-8'), 1):
        for g, a, b in re.findall(r'\b((?:cg_fsm|serial_\w+_cg))\s+(\d+)\s*/\s*(\d+)\b', line):
            grp_quoted += 1
            if g not in group:
                print('COV-TABLE: %s:%d quotes %s %s/%s, no such group in fcov_union.txt' % (doc, n, g, a, b)); bad += 1
            elif (int(a), int(b)) != group[g]:
                print('COV-TABLE: %s:%d quotes %s %s/%s, the union says %d/%d' % ((doc, n, g, a, b) + group[g])); bad += 1
        for x in re.findall(r'illegal_bins\s*/\s*ignore_bins\s*\((\d+)\)', line):
            grp_quoted += 1
            if all_excl is not None and int(x) != all_excl:
                print('COV-TABLE: %s:%d quotes %s excluded bins, the union says %d' % (doc, n, x, all_excl)); bad += 1
print('CHECK-COV-TABLE: %d cross rows, %d quoted bin totals, %d per-group/exclusion quotes, %d mismatches' % (rows, quoted, grp_quoted, bad))
sys.exit(1 if bad else 0)
