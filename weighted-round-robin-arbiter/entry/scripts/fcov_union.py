#!/usr/bin/env python3
"""fcov_union.py - merge Verilator covergroup bins across runs and report the union.

    python3 scripts/fcov_union.py build/fixed*/

Each argument is a build directory (one configuration). Every run writes its covergroup
bins to <dir>/logs/<test>_s<seed>.fcov (scripts/run.sh passes +verilator+coverage+file+...).
Records are Verilator coverage-format lines

    C '<key/value pairs separated by \\x01, key and value by \\x02>' <count>

with t=covergroup, h=<covergroup>.<coverpoint or cross>.<bin> and bin_type=illegal|ignore
for bins that are not coverage goals. The script sums the counts of each bin over all runs
of a configuration (the union) and reports, per covergroup, legal bins hit / legal bins, the
percentage, and the name of every legal bin that no run hit. Illegal bins hit by any run are
listed too (they also fail that run). Nothing is estimated: a bin counts as covered only if
some run recorded a hit on it.
"""
import glob
import os
import re
import sys
from collections import OrderedDict, defaultdict

REC = re.compile(r"^C '(.*)' (\d+)\s*$")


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


def report(build_dir):
    files, hits, kind = union(build_dir)
    tag = os.path.basename(os.path.normpath(build_dir))
    print(f"## configuration build/{tag}: {len(files)} runs merged")
    if not files:
        print("   (no .fcov files)")
        return
    groups = OrderedDict()
    for name in sorted(hits):
        groups.setdefault(name.split(".", 1)[0], []).append(name)
    tot_hit = tot_all = 0
    for cg, names in groups.items():
        legal = [n for n in names if kind[n] not in ("illegal", "ignore")]
        hit = [n for n in legal if hits[n] > 0]
        bad = [n for n in names if kind[n] == "illegal" and hits[n] > 0]
        tot_hit += len(hit)
        tot_all += len(legal)
        pct = 100.0 * len(hit) / len(legal) if legal else 100.0
        print(f"FCOV-UNION {tag} {cg:<16} bins_hit={len(hit)}/{len(legal)} pct={pct:.1f}")
        for n in legal:
            if hits[n] == 0:
                print(f"   unhit: {n}")
        for n in bad:
            print(f"   ILLEGAL BIN HIT: {n} ({hits[n]})")
    pct = 100.0 * tot_hit / tot_all if tot_all else 100.0
    print(f"FCOV-UNION {tag} {'ALL':<16} bins_hit={tot_hit}/{tot_all} pct={pct:.1f}")


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    for d in argv[1:]:
        if os.path.isdir(d):
            report(d)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
