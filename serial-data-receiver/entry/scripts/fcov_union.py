#!/usr/bin/env python3
"""fcov_union.py - merge Verilator covergroup bins across runs and report the union.

    python3 scripts/fcov_union.py build/fixed*/        (run from entry/)

Each argument is a build directory (one configuration). Every run writes its covergroup
bins to <dir>/logs/<test>_s<seed>.fcov (scripts/run.sh passes +verilator+coverage+file+...).
Records are Verilator coverage-format lines

    C '<key/value pairs separated by \\x01, key and value by \\x02>' <count>

with t=covergroup, h=<covergroup>.<coverpoint or cross>.<bin>, and bin_type=illegal|ignore
on coverpoint bins that are not coverage goals.

Verilator 5.049 does not carry illegal_bins / ignore_bins that a cross selects with binsof()
(or a coverpoint ignore_bins whose value is a parameter expression) into the coverage file:
those cells are recorded as ordinary bins. cov/fcov_exclusions.txt therefore lists them, one
regular expression per line, each mirroring an illegal_bins / ignore_bins declaration in the
coverage model and naming it:

    <illegal|ignore>[@<config>]  <regex on the bin name>  <the declaration it mirrors, and why>

(@<config> limits a line to one build directory name, for a rule that depends on a parameter.)

The script sums the counts of each bin over all runs of a configuration (the union) and
reports, per covergroup, goal bins hit / goal bins, the percentage, every goal bin no run hit,
and every illegal bin that a run hit (that run also failed). Patterns that match no bin are
reported, so the list cannot drift away from the model unnoticed. Nothing is estimated: a bin
counts as covered only if some run recorded a hit on it.

Per point: one FCOV-POINT line per coverpoint and cross (goal bins, bins hit, bins excluded),
so the group totals can be traced to the declared model point by point.

Bin-count check: cov/fcov_expected.txt lists, for every coverpoint and cross, how many goal
bins the declaration in cov/ creates (illegal_bins and ignore_bins are not goals). The script
compares each point's goal-bin count in the merged coverage against it and prints
FCOV-BINCOUNT with the number of mismatches; a mismatch, a point missing from the file, or a
listed point with no bins in the coverage makes the exit status non-zero. So the union total
is the sum of the declared counts, and a bin Verilator drops or adds cannot go unnoticed.
"""
import glob
import os
import re
import sys
from collections import OrderedDict, defaultdict

REC = re.compile(r"^C '(.*)' (\d+)\s*$")
EXCL_FILE = os.path.join("cov", "fcov_exclusions.txt")
EXPECT_FILE = os.path.join("cov", "fcov_expected.txt")


def load_expected():
    """<covergroup>.<coverpoint or cross>  <declared goal bins>  [# comment]"""
    exp = OrderedDict()
    if os.path.isfile(EXPECT_FILE):
        with open(EXPECT_FILE, encoding="utf-8") as fh:
            for line in fh:
                line = line.split("#", 1)[0].strip()
                if line:
                    point, n = line.split()
                    exp[point] = int(n)
    return exp


def parse(path):
    """Yield (fields dict, count) for every covergroup record of one coverage file."""
    with open(path, "r", encoding="latin-1") as fh:
        for line in fh:
            m = REC.match(line)
            if not m:
                continue
            fields = {}
            for kv in m.group(1).split("\x01"):
                if "\x02" in kv:
                    k, v = kv.split("\x02", 1)
                    fields[k] = v
            if fields.get("t") == "covergroup":
                yield fields, int(m.group(2))


def load_exclusions():
    excl = []
    if not os.path.isfile(EXCL_FILE):
        return excl
    with open(EXCL_FILE, encoding="utf-8") as fh:
        for ln, line in enumerate(fh, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split(None, 2)
            k, _, cfg = parts[0].partition("@")
            if len(parts) < 2 or k not in ("illegal", "ignore"):
                print(f"   EXCLUSION FILE LINE {ln} NOT UNDERSTOOD: {line}")
                continue
            excl.append([k, re.compile(parts[1]), cfg, 0])
    return excl


def union(build_dir):
    files = sorted(glob.glob(os.path.join(build_dir, "logs", "*.fcov")))
    hits = defaultdict(int)          # bin name -> summed count
    kind = {}                        # bin name -> "" | "illegal" | "ignore"
    for f in files:
        for fields, cnt in parse(f):
            name = fields.get("h", "")
            hits[name] += cnt
            kind[name] = fields.get("bin_type", "")
    return files, hits, kind


def report(build_dir, excl, expected):
    files, hits, kind = union(build_dir)
    tag = os.path.basename(os.path.normpath(build_dir))
    print(f"## configuration build/{tag}: {len(files)} runs merged")
    if not files:
        print("   (no .fcov files)")
        return 0
    # apply cov/fcov_exclusions.txt to bins Verilator recorded as goals
    for name in hits:
        if kind[name]:
            continue
        for e in excl:
            if (not e[2] or e[2] == tag) and e[1].search(name):
                kind[name] = e[0]
                e[3] += 1
                break
    groups = OrderedDict()
    for name in sorted(hits):
        groups.setdefault(name.split(".", 1)[0], []).append(name)
    tot_hit = tot_all = tot_ex = 0
    for cg, names in groups.items():
        goal = [n for n in names if kind[n] not in ("illegal", "ignore")]
        hit = [n for n in goal if hits[n] > 0]
        bad = [n for n in names if kind[n] == "illegal" and hits[n] > 0]
        n_ex = len(names) - len(goal)
        tot_hit += len(hit)
        tot_all += len(goal)
        tot_ex += n_ex
        pct = 100.0 * len(hit) / len(goal) if goal else 100.0
        print(f"FCOV-UNION {tag} {cg:<16} bins_hit={len(hit)}/{len(goal)} pct={pct:.1f} (excluded illegal/ignore: {n_ex})")
        for n in goal:
            if hits[n] == 0:
                print(f"   unhit: {n}")
        for n in bad:
            print(f"   ILLEGAL BIN HIT: {n} ({hits[n]})")
    pct = 100.0 * tot_hit / tot_all if tot_all else 100.0
    print(f"FCOV-UNION {tag} {'ALL':<16} bins_hit={tot_hit}/{tot_all} pct={pct:.1f} (excluded illegal/ignore: {tot_ex})")
    # per coverpoint / cross
    points = OrderedDict()
    for name in sorted(hits):
        points.setdefault(".".join(name.split(".")[:2]), []).append(name)
    goal_of = {}
    for point, names in points.items():
        goal = [n for n in names if kind[n] not in ("illegal", "ignore")]
        goal_of[point] = len(goal)
        print(f"FCOV-POINT {tag} {point:<44} goal={len(goal)} hit={sum(1 for n in goal if hits[n] > 0)} excluded={len(names) - len(goal)}")
    bad = 0
    if expected:
        for point, n in expected.items():
            got = goal_of.get(point)
            if got is None:
                print(f"   BIN-COUNT: {point} is in {EXPECT_FILE} but has no bins in the coverage")
                bad += 1
            elif got != n:
                print(f"   BIN-COUNT MISMATCH: {point} has {got} goal bins, the declaration gives {n}")
                bad += 1
        for point in goal_of:
            if point not in expected:
                print(f"   BIN-COUNT: {point} is not listed in {EXPECT_FILE}")
                bad += 1
        print(f"FCOV-BINCOUNT {tag} {len(expected)} points/crosses checked, sum of declared goal bins {sum(expected.values())}, {bad} mismatches")
    return bad


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    excl = load_exclusions()
    expected = load_expected()
    if excl:
        print(f"# {len(excl)} exclusion patterns from {EXCL_FILE}")
    bad = 0
    for d in argv[1:]:
        if os.path.isdir(d):
            bad += report(d, excl, expected)
    for e in excl:
        if e[3] == 0:
            print(f"   EXCLUSION MATCHED NO BIN: {e[0]} {e[1].pattern}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
