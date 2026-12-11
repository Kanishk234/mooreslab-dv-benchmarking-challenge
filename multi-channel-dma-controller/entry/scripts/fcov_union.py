#!/usr/bin/env python3
"""fcov_union.py - merge Verilator covergroup bins across runs and report the union.

    python3 scripts/fcov_union.py build/fixed*/        (run from entry/)
    python3 scripts/fcov_union.py --run FILE.fcov TAG  (one run; scripts/run.sh appends this to
                                                        the run log and fails the run on any
                                                        "ILLEGAL BIN HIT" line)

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

(@<config> limits a line to the build directories whose name matches the regular expression
<config> in full, for a rule that depends on a parameter, e.g. @fixed_nch4.)

Bin-count check: cov/fcov_expected.txt lists, per configuration, how many bins a coverpoint
or cross must have ("<config regex> <bin-name regex> <count>"). Verilator 5.049 records an
array bin (bins x[] = {...}) as one bin, which would let a cross over channels reach 100 %
with one channel; the model therefore enumerates per-channel bins, and this check fails the
report (exit 1, "BIN-COUNT MISMATCH") if any listed point or cross has a different number of
bins, so a collapsed or missing bin cannot overstate closure.

The script sums the counts of each bin over all runs of a configuration (the union) and
reports, per covergroup, goal bins hit / goal bins, the percentage, every goal bin no run hit,
and every illegal bin that a run hit (that run also failed). Patterns that match no bin are
reported, so the list cannot drift away from the model unnoticed. Nothing is estimated: a bin
counts as covered only if some run recorded a hit on it.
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
    exp = []
    if not os.path.isfile(EXPECT_FILE):
        return exp
    with open(EXPECT_FILE, encoding="utf-8") as fh:
        for line in fh:
            line = line.split("#", 1)[0].strip()
            if line:
                cfg, rx, n = line.split()
                exp.append((cfg, re.compile(rx), int(n)))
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


BAD_EXCL_LINES = 0


def load_exclusions():
    global BAD_EXCL_LINES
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
                BAD_EXCL_LINES += 1
                continue
            excl.append([k, re.compile(parts[1]), cfg, 0])
    return excl


def union(build_dir, files=None):
    if files is None:
        files = sorted(glob.glob(os.path.join(build_dir, "logs", "*.fcov")))
    hits = defaultdict(int)          # bin name -> summed count
    kind = {}                        # bin name -> "" | "illegal" | "ignore"
    for f in files:
        for fields, cnt in parse(f):
            name = fields.get("h", "")
            hits[name] += cnt
            kind[name] = fields.get("bin_type", "")
    return files, hits, kind


def report(build_dir, excl, expected, files=None, tag=None):
    """Print the union report of one configuration; return the number of bin-count mismatches."""
    files, hits, kind = union(build_dir, files)
    tag = tag or os.path.basename(os.path.normpath(build_dir))
    print(f"## configuration build/{tag}: {len(files)} runs merged")
    if not files:
        print("   (no .fcov files)")
        return 0
    # apply cov/fcov_exclusions.txt to bins Verilator recorded as goals
    for name in hits:
        if kind[name]:
            continue
        for e in excl:
            if (not e[2] or re.fullmatch(e[2], tag)) and e[1].search(name):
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
    bad_cnt = 0
    checked = 0
    for cfg, rx, n in expected:
        if not re.fullmatch(cfg, tag):
            continue
        got = sum(1 for name in hits if rx.search(name))
        checked += 1
        if got != n:
            bad_cnt += 1
            print(f"   BIN-COUNT MISMATCH: {rx.pattern} has {got} bins, expected {n}")
    if checked:
        print(f"FCOV-BINCOUNT {tag} {checked} points/crosses checked, {bad_cnt} mismatches")
    return bad_cnt


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    excl = load_exclusions()
    expected = load_expected()
    bad = 0
    if argv[1] == "--run":
        # one run: the same exclusions and bin-count check, no "matched no bin" report
        return 1 if report(None, excl, expected, [argv[2]], argv[3]) else 0
    if excl:
        print(f"# {len(excl)} exclusion patterns from {EXCL_FILE}")
    for d in argv[1:]:
        if os.path.isdir(d):
            bad += report(d, excl, expected)
    # A stale exclusion (its cell was renamed or removed) would hide nothing today but could hide a
    # real goal later, so an unmatched pattern fails the union. Patterns for one configuration
    # (<kind>@<config>) only warn: that variant build may not be part of this union.
    for e in excl:
        if e[3] == 0:
            if e[2]:
                print(f"   EXCLUSION MATCHED NO BIN (variant {e[2]}, warning only): {e[0]} {e[1].pattern}")
            else:
                print(f"   EXCLUSION MATCHED NO BIN (error: stale pattern): {e[0]} {e[1].pattern}")
                bad += 1
    if BAD_EXCL_LINES:
        print(f"   {BAD_EXCL_LINES} exclusion file line(s) not understood (error)")
        bad += BAD_EXCL_LINES
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
