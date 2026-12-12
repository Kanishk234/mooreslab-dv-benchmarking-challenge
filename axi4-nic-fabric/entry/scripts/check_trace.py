#!/usr/bin/env python3
"""scripts/check_trace.py [ENTRY_DIR] [--fix]: requirement traceability cross-check of testplan.md.

The traceability section maps REQ -> tests; the test-scenario table maps test -> REQs.
Every pair claimed on one side must appear on the other. --fix appends the missing side
(each pair is already claimed in the plan, so the union is the consistent statement).
"""
import re, sys

root = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith("--") else "."
plan = open(root + '/testplan.md', encoding='utf-8', newline='').read()
NL = chr(10)


def section(title_rx):
    m = re.search(r'^## [^\n]*(' + title_rx + r')[^\n]*$', plan, re.M | re.I)
    start = m.start()
    n = re.search(r'^## ', plan[start + 3:], re.M)
    end = start + 3 + n.start() if n else len(plan)
    return plan[:start].count(NL), plan[:end].count(NL)


def cells(l):
    return [c.strip() for c in l.strip().strip('|').split('|')]


def exp_ts(t):
    o = set()
    for a, sfx, b in re.findall(r'TS-(\d+)([a-z]?)(?:\s*(?:\.\.|–)\s*(?:TS-)?(\d+))?', t):
        if sfx:                                   # lettered sub-test (TS-05b, TS-07d): never a range end
            o.add('TS-%02d%s' % (int(a), sfx)); continue
        lo = int(a); hi = int(b) if b else lo
        if hi < lo or hi - lo > 40:
            hi = lo
        o.update('TS-%02d' % i for i in range(lo, hi + 1))
    return o


SKIP = {'TS', 'AMB', 'BUG', 'CHK', 'COV', 'W', 'Q', 'FEAT', 'TP', 'ISSUE', 'OBS', 'H'}


def exp_req(t):
    t = re.sub(r'([A-Z][A-Z0-9]{1,5})-(\d+)((?:/\d+)+)',
               lambda m: ', '.join(m.group(1) + '-' + n for n in [m.group(2)] + m.group(3).strip('/').split('/')), t)
    o = set()
    for fam, a, b in re.findall(r'(?:REQ-)?([A-Z][A-Z0-9]{1,5})-(\d{2})(?!\d|-[A-Z])(?:\s*(?:\.\.|–)\s*(?:(?:REQ-)?[A-Z][A-Z0-9]{1,5}-)?(\d+))?', t):
        if fam in SKIP:
            continue
        lo = int(a); hi = int(b) if b else lo
        if hi < lo or hi - lo > 40:
            hi = lo
        o.update('REQ-%s-%02d' % (fam, i) for i in range(lo, hi + 1))
    return o


lines = plan.split(NL)


def table_rows(lo, hi, header_pred, key_rx):
    """yield (line_index, cells, column_index) for rows whose key matches, in tables whose header passes."""
    i = lo
    while i <= hi and i < len(lines):
        if lines[i].startswith('|'):
            hdr = cells(lines[i]); col = header_pred(hdr)
            j = i + 2
            while j < len(lines) and lines[j].startswith('|'):
                c = cells(lines[j])
                if col is not None and c and re.fullmatch(key_rx, c[0]) and len(c) > col:
                    yield j, c, col
                j += 1
            i = j
        else:
            i += 1


tr_lo, tr_hi = section('Traceability')
ts_lo, ts_hi = section(r'Test (scenarios|suite|plan|cases)|Tests')
trace, trace_at = {}, {}
for j, c, col in table_rows(tr_lo, tr_hi, lambda h: next((k for k, x in enumerate(h) if 'test' in x.lower()), None), r'REQ-[A-Z0-9]+-\d+'):
    trace.setdefault(c[0], set()).update(exp_ts(c[col])); trace_at[c[0]] = (j, col)
tests, tests_at = {}, {}
for j, c, col in table_rows(ts_lo, ts_hi, lambda h: next((k for k, x in enumerate(h) if re.search(r'\bREQ', x)), None), r'TS-\d+[a-z]?'):
    if c[0] not in tests_at:
        tests.setdefault(c[0], set()).update(exp_req(c[col])); tests_at[c[0]] = (j, col)

# "all" / "all (power-on)" / "all with APB traffic" / "every test" in a trace cell = every test
# Such a claim covers any test that lists the requirement, but does not oblige every test row
# to repeat it, so it is used only in the test -> trace direction.
trace_named = {r: set(v) for r, v in trace.items()}
for r, (j, col) in trace_at.items():
    cell = cells(lines[j])[col].lower()
    if re.match(r'all\b', cell) or 'every test' in cell:
        trace[r].update(tests)

bad = 0
add_t, add_r = {}, {}
for r, ts in sorted(trace_named.items()):
    for t in sorted(ts):
        if t in tests and r not in tests[t]:
            print('TRACE: %s names %s, but %s does not list %s' % (r, t, t, r)); bad += 1
            add_r.setdefault(t, set()).add(r)
for t, rs in sorted(tests.items()):
    for r in sorted(rs):
        if r in trace and t not in trace[r]:
            print('TRACE: %s lists %s, but %s does not name %s' % (t, r, r, t)); bad += 1
            add_t.setdefault(r, set()).add(t)
print('CHECK-TRACE %s: %d reqs, %d tests, %d mismatches' % (root, len(trace), len(tests), bad))

if '--fix' in sys.argv and bad:
    def set_cell(j, col, newval):
        parts = lines[j].split('|')
        # parts[0] is '' before the leading pipe; cell k is parts[k + 1]
        parts[col + 1] = ' ' + newval + ' '
        lines[j] = '|'.join(parts)
    for r, ts in add_t.items():
        j, col = trace_at[r]
        cur = cells(lines[j])[col]
        set_cell(j, col, cur + '; also ' + ', '.join(sorted(ts)))
    for t, rs in add_r.items():
        j, col = tests_at[t]
        cur = cells(lines[j])[col]
        long_form = 'REQ-' in cur
        set_cell(j, col, cur + ', ' + ', '.join(sorted(r if long_form else r[4:] for r in rs)))
    open(root + '/testplan.md', 'w', encoding='utf-8', newline='').write(NL.join(lines))
    print('FIXED %s: %d tests added to trace rows, %d requirements added to test rows'
          % (root, sum(len(v) for v in add_t.values()), sum(len(v) for v in add_r.values())))
sys.exit(1 if bad else 0)
