#!/usr/bin/env python3
"""Generate testplan_trace.json - a machine-readable feature model joined from testplan.md.

One record per requirement (REQ-*): feature id, statement, spec reference, the tests that
exercise it, the checks (CHK-* / A_*) that judge it and the coverage points that measure it,
plus one record per test (TS-*). Regenerate after editing testplan.md:
    python3 scripts/gen_trace.py            (writes testplan_trace.json next to testplan.md)
scripts/check_docs.sh fails if the JSON is out of date.
"""
import json, re, sys, os

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
plan = open(os.path.join(root, 'testplan.md'), encoding='utf-8').read()

def section(title):
    m = re.search(r'^## ' + re.escape(title) + r'.*?$(.*?)(?=^## )', plan, re.S | re.M)
    return m.group(1) if m else ''

def rows(text, key):
    out = []
    for line in text.splitlines():
        if line.startswith('| ' + key):
            cells = [c.strip() for c in line.strip().strip('|').split('|')]
            out.append(cells)
    return out

def ids(cell, pat):
    return sorted(set(re.findall(pat, cell)))

reqs = {}
for c in rows(section('1. Requirements'), 'REQ-'):
    reqs[c[0]] = {'feature_id': 'F-' + c[0][4:], 'req': c[0], 'statement': c[1],
                  'spec': c[2] if len(c) > 2 else ''}
for c in rows(section('5. Traceability'), 'REQ-'):
    r = reqs.setdefault(c[0], {'feature_id': 'F-' + c[0][4:], 'req': c[0], 'statement': '', 'spec': ''})
    r['tests'] = ids(c[1], r'TS-\d+[a-z]?')
    r['checks'] = ids(c[2], r'\b(?:CHK-[A-Z0-9-]+|A_[A-Z0-9_]+|SEQ-[A-Z]+)')
    r['coverage'] = c[3] if len(c) > 3 else ''
tests = []
for c in [c for c in rows(section("4. Tests"), "TS-") if len(c) >= 6]:
    tests.append({'ts': c[0], 'test': c[1].strip('`'), 'type': c[2], 'priority': c[3],
                  'reqs': ids(c[4], r'REQ-[A-Z]+-\d+(?:\.\.\d+)?'), 'spec': c[5]})
missing = [r for r, v in reqs.items() if not v.get('tests')]
out = {'source': 'testplan.md', 'generator': 'scripts/gen_trace.py',
       'requirements': list(reqs.values()), 'tests': tests,
       'untraced_requirements': missing}
path = os.path.join(root, 'testplan_trace.json')
text = json.dumps(out, indent=1, ensure_ascii=False) + '\n'
if '--check' in sys.argv:
    cur = open(path, encoding='utf-8').read() if os.path.exists(path) else ''
    if cur != text:
        print('testplan_trace.json is out of date: run python3 scripts/gen_trace.py'); sys.exit(1)
    print('testplan_trace.json up to date'); sys.exit(0)
open(path, 'w', encoding='utf-8', newline='\n').write(text)
print('wrote %s: %d requirements, %d tests, %d untraced' % (path, len(reqs), len(tests), len(missing)))
