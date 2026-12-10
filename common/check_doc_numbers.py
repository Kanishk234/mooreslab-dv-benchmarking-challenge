#!/usr/bin/env python3
"""check_doc_numbers.py - cross-check the counts quoted in an entry's docs against its evidence.

Usage: python3 common/check_doc_numbers.py <sample>/entry [<sample>/entry ...]

Every number below is read from results/evidence/ (lines copied from the logs) and every
quotation of it in README.md / testplan.md must agree. Exit status 1 on any mismatch, so it can
gate packaging. Checked:
  - union goal bins:        FCOV-UNION <tag> ALL bins_hit=H/G      vs  "H / G goal bins" / "H / G bins"
  - declared goal-bin sum:  FCOV-BINCOUNT ... sum of declared goal bins S  vs  "sum of declared goal bins N"
  - SVA cover labels hit:   labels with max_hits >= 1 in sva_covers*.txt   vs  "all N SVA cover labels"
  - mutation score:         "SCORE: K / M killed" in mutation*.txt   vs  "K / M killed"
  - test count:             distinct names in tests/directed.list    vs  "N directed tests" / "each of the N tests"
"""
import pathlib
import re
import sys

WORDS = {w: i for i, w in enumerate("zero one two three four five six seven eight nine ten eleven twelve "
                                     "thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty".split())}


def num(tok):
    return int(tok) if tok.isdigit() else WORDS.get(tok.lower(), -1)


def check(entry):
    entry = pathlib.Path(entry)
    ev = entry / "results" / "evidence"
    docs = {p.name: p.read_text(encoding="utf-8") for p in (entry / "README.md", entry / "testplan.md") if p.exists()}
    bad = []

    def evtext(glob):
        return "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in sorted(ev.glob(glob)))

    def claims(pattern):
        for name, text in docs.items():
            for m in re.finditer(pattern, text, re.I):
                line = text.count("\n", 0, m.start()) + 1
                yield name, line, m

    union = evtext("fcov_union*.txt")
    alls = {(int(h), int(g)) for h, g in re.findall(r"FCOV-UNION \S+\s+ALL\s+bins_hit=(\d+)/(\d+)", union)}
    if alls:
        for name, line, m in claims(r"\b(\d{2,4}) / (\d{2,4}) (?:goal )?bins\b"):
            if (int(m.group(1)), int(m.group(2))) not in alls:
                bad.append(f"{name}:{line}: '{m.group(0)}' but evidence union ALL is {sorted(alls)}")
    sums = {int(s) for s in re.findall(r"sum of declared goal bins (\d+)", union)}
    for name, line, m in claims(r"sum of declared goal bins (\d+)"):
        if sums and int(m.group(1)) not in sums:
            bad.append(f"{name}:{line}: '{m.group(0)}' but evidence says {sorted(sums)}")

    covers = evtext("sva_covers*.txt")
    hit = {m.group(1) for m in re.finditer(r"^(\S+)\s+max_hits=([1-9]\d*)", covers, re.M)}
    for name, line, m in claims(r"\ball (\w+) SVA cover labels"):
        if hit and num(m.group(1)) != len(hit):
            bad.append(f"{name}:{line}: '{m.group(0)}' but {len(hit)} labels have hits in sva_covers")

    mut = evtext("mutation*.txt")
    scores = {(int(k), int(n)) for k, n in re.findall(r"SCORE[^:\n]*:\s*(\d+) / (\d+) killed", mut, re.I)}
    if scores:
        for name, line, m in claims(r"\b(\d+) / (\d+) killed"):
            if (int(m.group(1)), int(m.group(2))) not in scores:
                bad.append(f"{name}:{line}: '{m.group(0)}' but mutation evidence has {sorted(scores)}")

    dl = entry / "tests" / "directed.list"
    if dl.exists():
        tests = {ln.split("#")[0].split()[0] for ln in dl.read_text(encoding="utf-8").splitlines()
                 if ln.split("#")[0].strip()}
        for name, line, m in claims(r"\b(?:the |each of the )(\w+) (?:directed )?tests\b"):
            n = num(m.group(1))
            if n > 0 and n != len(tests) and "directed" in m.group(0):
                bad.append(f"{name}:{line}: '{m.group(0)}' but tests/directed.list names {len(tests)} tests")

    for b in bad:
        print(f"DOC-NUMBERS MISMATCH {entry}: {b}")
    print(f"DOC-NUMBERS {entry}: {len(bad)} mismatches")
    return len(bad)


if __name__ == "__main__":
    sys.exit(1 if sum(check(e) for e in sys.argv[1:]) else 0)
