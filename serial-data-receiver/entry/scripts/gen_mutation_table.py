#!/usr/bin/env python3
"""gen_mutation_table.py - write the README mutation table from results/evidence/mutation.txt.

The table between the MUTATION-TABLE markers in README.md is generated, never hand-edited,
so it cannot drift from the evidence the CI run collected (scripts/collect_evidence.sh).

    python3 scripts/gen_mutation_table.py          (from entry/) rewrite the README table
    python3 scripts/gen_mutation_table.py --check  exit 1 if the README table differs
"""
import re
import sys

EVID, README = "results/evidence/mutation.txt", "README.md"
BEGIN, END = "<!-- MUTATION-TABLE BEGIN (scripts/gen_mutation_table.py) -->", "<!-- MUTATION-TABLE END -->"


def short_test(t):
    return re.sub(r"^serial_|_test$", "", t)


def short_check(c):
    c = re.sub(r"^tb_top\.dut\.u_\w+?\.", "", c)         # tb_top.dut.u_if_sva.A_X(5) -> A_X(5)
    return c.replace("cg_fsm.sample", "cg_fsm illegal bin")


def table():
    rows = ["| Mutant | Fault | Result | Tests that failed | First checks to fire (tests) | Scoreboard alone (`+SB_ONLY`) |",
            "|---|---|---|---|---|---|"]
    for line in open(EVID, encoding="utf-8"):
        f = [x.strip() for x in line.split(" | ")]
        if not re.match(r"M\d+$", f[0]) or len(f) < 3:
            continue
        if not f[2].startswith("KILLED by:"):
            rows.append(f"| {f[0]} | {f[1]} | **{f[2]}** | | | |")
            continue
        tests = " ".join(short_test(t) for t in f[2][len("KILLED by:"):].split())
        first = " ".join(short_check(c) for c in f[3][len("first checks:"):].split()) if len(f) > 3 else ""
        sb = f[4][len("scoreboard alone (+SB_ONLY):"):].strip().replace(" tests fail,", ":") if len(f) > 4 else ""
        rows.append(f"| {f[0]} | {f[1]} | **killed** | {tests} | {first} | {sb} |")
    return "\n".join(rows)


def main(argv):
    text = open(README, encoding="utf-8").read()
    if BEGIN not in text or END not in text:
        print(f"MUTATION-TABLE: markers not found in {README}"); return 1
    head, rest = text.split(BEGIN, 1)
    _, tail = rest.split(END, 1)
    new = f"{head}{BEGIN}\n{table()}\n{END}{tail}"
    if "--check" in argv:
        ok = new == text
        print(f"CHECK-MUTATION-TABLE: README table {'matches' if ok else 'DIFFERS FROM'} {EVID}")
        return 0 if ok else 1
    open(README, "w", encoding="utf-8", newline="\n").write(new)
    print(f"wrote the mutation table in {README} from {EVID}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
