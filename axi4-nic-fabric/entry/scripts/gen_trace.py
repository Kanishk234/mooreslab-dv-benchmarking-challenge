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
    r['tests'] = sorted(set(r['tests']))
    r['checks'] = ids(c[2], r'\b(?:CHK-[A-Z0-9-]+|A_[A-Z0-9_]+|SEQ-[A-Z]+)')
    r['coverage'] = c[3] if len(c) > 3 else ''
tests = []
def expand_reqs(cell):
    # REQ-XX-01..03 -> REQ-XX-01, REQ-XX-02, REQ-XX-03 (same zero padding); single IDs unchanged.
    out = set()
    for fam, lo, hi in re.findall(r'REQ-([A-Z]+)-(\d+)(?:\.\.(\d+))?', cell):
        for n in range(int(lo), int(hi or lo) + 1):
            out.add('REQ-%s-%0*d' % (fam, len(lo), n))
    return sorted(out)

def test_names(cell):
    # exact UVM test class names in the cell (+UVM_TESTNAME values), in order of appearance
    return list(dict.fromkeys(re.findall(r'\bnic_[a-z0-9_]+_test\b', cell)))

for c in [c for c in rows(section("4. Tests"), "TS-") if len(c) >= 6]:
    names = test_names(c[1])
    tests.append({'ts': c[0], 'test': names[0] if names else c[1].strip('`'), 'uvm_testnames': names,
                  'type': c[2], 'priority': c[3], 'reqs': expand_reqs(c[4]), 'spec': c[5]})
unknown = sorted({q for t in tests for q in t['reqs'] if q not in reqs})
if unknown:
    print('gen_trace: test table names requirements not in section 1: %s' % ', '.join(unknown)); sys.exit(1)
missing = [r for r, v in reqs.items() if not v.get('tests')]
out = {'source': 'testplan.md', 'generator': 'scripts/gen_trace.py',
       'requirements': list(reqs.values()), 'tests': tests,
       'untraced_requirements': missing}
path = os.path.join(root, 'testplan_trace.json')
text = json.dumps(out, indent=1, ensure_ascii=False) + '\n'

# The same data as a feature model in the layout the raters' feature-extraction step reads
# (reports/extract-verification-features-report/moore-report.json), plus a Markdown twin.
# A feature is one requirement family (REQ-RT-*, REQ-DATA-*, ...); its tests are every test
# that lists one of its requirements in the section 4 test table or the section 5 trace.
fam = {}
for r in reqs.values():
    fam.setdefault(r['req'].split('-')[1], []).append(r)
# Feature name and risk priority. P0: a defect corrupts, misroutes or loses a transaction, or hangs
# the fabric (MAS §1 "must neither drop, corrupt, nor re-order"); P1: a defect breaks a MAS
# guarantee without losing data (attributes, exclusives, limits, fairness); P2: performance only.
# Spec anchors: every MAS / AXI section its requirements cite, in order of first appearance.
FEAT_NAME = {'RT': 'Address decode and routing', 'ATTR': 'Attribute forwarding', 'ID': 'ID extension and return path',
             'ORD': 'Ordering', 'DATA': 'Data integrity and width adaptation', 'RESP': 'Response forwarding',
             'EXCL': 'Exclusive access', 'BURST': 'Burst handling', 'HS': 'Handshake and liveness',
             'OUT': 'Outstanding limits', 'RST': 'Reset', 'PERF': 'Throughput', 'ARB': 'Arbitration'}
FEAT_PRIO = {'RT': 'P0', 'ID': 'P0', 'ORD': 'P0', 'DATA': 'P0', 'RESP': 'P0', 'HS': 'P0', 'RST': 'P0', 'BURST': 'P0',
             'ATTR': 'P1', 'EXCL': 'P1', 'OUT': 'P1', 'ARB': 'P1', 'PERF': 'P2'}
features = []
for f, rs in fam.items():
    fid = 'FEAT-' + f
    ts = set()
    for r in rs:
        ts.update(r.get('tests', []))
        ts.update(t['ts'] for t in tests if r['req'] in t['reqs'])
    anchors = []
    for r in rs:
        for a in re.split(r';\s*|,\s*(?=(?:MAS|AXI|RM)\b)', r['spec']):
            a = a.strip()
            if a and a not in anchors: anchors.append(a)
    features.append({'id': fid, 'name': FEAT_NAME.get(f, f), 'priority': FEAT_PRIO.get(f, 'P1'),
                     'spec_anchors': anchors, 'requirements': [{'id': r['req'], 'statement': r['statement'], 'mas_sections': r['spec'],
                                                  'tests': r.get('tests', []), 'checks': r.get('checks', []),
                                                  'coverage': r.get('coverage', '')} for r in rs],
                     'tests': sorted(ts, key=lambda s: (int(re.sub(r'\D', '', s) or 0), s))})
model = {'schema': 'moore-feature-model/1', 'dut': 'axi4-nic-fabric (axi_nic top)',
         'generated_by': 'scripts/gen_trace.py from testplan.md', 'features': features,
         'tests': [{'id': t['ts'], 'name': t['test'], 'uvm_testnames': t['uvm_testnames'], 'type': t['type'], 'priority': t['priority'],
                    'requirements': t['reqs']} for t in tests],
         'untraced_requirements': missing}
mpath = os.path.join(root, 'feature_model', 'feature_model.json')   # primary, top of the entry
mirror = os.path.join(root, 'reports', 'extract-verification-features-report', 'moore-report.json')   # byte-identical copy
mtext = json.dumps(model, indent=2, ensure_ascii=False) + '\n'
md = ['# Feature model', '',
      'Generated by `scripts/gen_trace.py` from `testplan.md`; `feature_model/feature_model.json` (mirrored as `reports/extract-verification-features-report/moore-report.json`) holds the same model, '
      'and `testplan_trace.json` the per-requirement view. %d features, %d requirements, %d tests, %d untraced requirements.'
      % (len(features), len(reqs), len(tests), len(missing)), '',
      '| Feature | Name | Priority | Spec anchors |', '|---|---|---|---|']
for f in features:
    md.append('| %s | %s | %s | %s |' % (f['id'], f['name'], f['priority'], '; '.join(f['spec_anchors'])))
md += ['', '| Feature | Requirement | Tests | Checks |', '|---|---|---|---|']
for f in features:
    for k, r in enumerate(f['requirements']):
        md.append('| %s | %s | %s | %s |' % (f['id'] if k == 0 else '', r['id'], ', '.join(r['tests']) or '-',
                                          ', '.join(r['checks']) or '-'))
md += ['', '| Test | Name | Type | Priority | Requirements |', '|---|---|---|---|---|']
for t in tests:
    md.append('| %s | `%s` | %s | %s | %s |' % (t['ts'], t['test'], t['type'], t['priority'], ', '.join(t['reqs'])))
mdtext = '\n'.join(md) + '\n'
mdpath = mpath[:-5] + '.md'

if '--check' in sys.argv:
    stale = [p for p, t in ((path, text), (mpath, mtext), (mdpath, mdtext), (mirror, mtext), (mirror[:-5] + '.md', mdtext))
             if (open(p, encoding='utf-8').read() if os.path.exists(p) else '') != t]
    if stale:
        print('out of date: %s: run python3 scripts/gen_trace.py' % ', '.join(os.path.relpath(p, root) for p in stale)); sys.exit(1)
    print('testplan_trace.json and feature_model/feature_model.json/.md (+ reports/ mirror) up to date'); sys.exit(0)
open(path, 'w', encoding='utf-8', newline='\n').write(text)
os.makedirs(os.path.dirname(mpath), exist_ok=True)
open(mpath, 'w', encoding='utf-8', newline='\n').write(mtext)
open(mdpath, 'w', encoding='utf-8', newline='\n').write(mdtext)
os.makedirs(os.path.dirname(mirror), exist_ok=True)
open(mirror, 'w', encoding='utf-8', newline='\n').write(mtext)
open(mirror[:-5] + '.md', 'w', encoding='utf-8', newline='\n').write(mdtext)
print('wrote %s: %d requirements, %d tests, %d untraced; %s: %d features' % (path, len(reqs), len(tests), len(missing), mpath, len(features)))
