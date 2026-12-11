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
"""
import glob
import os
import re
import sys
from collections import OrderedDict, defaultdict

REC = re.compile(r"^C '(.*)' (\d+)\s*$")
EXCL_FILE = os.path.join("cov", "fcov_exclusions.txt")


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


ARR_DECL = re.compile(r"bins\s+(\w+)\s*\[\]\s*=\s*\{([^{}]*)\}")


def decl_count(values):
    """Number of bins an array declaration creates, or None when it is not all literals:
    {[lo:hi]} gives hi - lo + 1, a list {a, b, c} gives one bin per value."""
    vals = [v.strip() for v in values.split(",") if v.strip()]
    n = 0
    for v in vals:
        m = re.fullmatch(r"\[\s*(\d+)\s*:\s*(\d+)\s*\]", v)
        if m:
            n += int(m.group(2)) - int(m.group(1)) + 1
        elif v.isdigit():
            n += 1
        else:
            return None
    return n


def array_decls():
    """(covergroup, coverpoint, bin, count) for every `bins x[] = {...}` in cov/*.sv and in the
    covergroups of tb/*.sv (the reset group lives in tb/nic_scoreboard.sv)."""
    out = []
    for src in sorted(glob.glob(os.path.join("cov", "*.sv")) + glob.glob(os.path.join("tb", "*.sv"))):
        text = open(src, encoding="utf-8").read()
        for cg in re.finditer(r"covergroup\s+(\w+).*?endgroup", text, re.S):
            body = cg.group(0)
            for cp in re.finditer(r"(\w+)\s*:\s*coverpoint\b", body):
                i = body.find("{", cp.end())
                depth, j = 0, i
                while 0 <= j < len(body):
                    depth += {"{": 1, "}": -1}.get(body[j], 0)
                    if depth == 0:
                        break
                    j += 1
                block = body[i:j + 1] if i >= 0 else ""
                for m in ARR_DECL.finditer(block):
                    out.append((cg.group(1), cp.group(1), m.group(1), decl_count(m.group(2))))
    return out


def check_arrays(tag, hits, decls):
    """FCOV-ARRAY: every array bin must be recorded as one bin per value (Verilator 5.049
    records an array bin of a coverpoint used in a cross as a single bin). Returns failures."""
    bad = 0
    for cg, cp, b, count in decls:
        prefix = f"{cg}.{cp}.{b}"
        idx = sorted(int(n[len(prefix) + 1:-1]) for n in hits
                     if n.startswith(prefix + "[") and n.endswith("]") and n[len(prefix) + 1:-1].isdigit())
        if not idx:
            if prefix in hits:
                print(f"FCOV-ARRAY {tag} {prefix}[] COLLAPSED: recorded as one bin, not one bin per value")
                bad += 1
            continue
        msg = ""
        if idx != list(range(idx[0], idx[-1] + 1)):
            msg = "indices not contiguous"
        elif count is not None and len(idx) != count:
            msg = f"{len(idx)} bins recorded, {count} declared"
        if msg:
            print(f"FCOV-ARRAY {tag} {prefix}[] MISMATCH: {msg}")
            bad += 1
    print(f"FCOV-ARRAY {tag} {len(decls)} array bin declarations checked, {bad} collapsed or mismatched")
    return bad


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


def report(build_dir, excl, decls):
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
    return check_arrays(tag, hits, decls)


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    excl = load_exclusions()
    if excl:
        print(f"# {len(excl)} exclusion patterns from {EXCL_FILE}")
    decls = array_decls()
    bad = 0
    for d in argv[1:]:
        if os.path.isdir(d):
            bad += report(d, excl, decls)
    unmatched = 0
    for e in excl:
        if e[3] == 0:
            print(f"   EXCLUSION MATCHED NO BIN: {e[0]} {e[1].pattern}")
            unmatched += 1
    # A collapsed array bin overstates closure, and an exclusion that matches nothing is stale:
    # either fails the union.
    return 1 if bad or unmatched else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
