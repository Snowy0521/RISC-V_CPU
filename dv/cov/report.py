#!/usr/bin/env python3
"""Print the functional coverage of dv/cov/cpu_cov.sv: how often each test suite hit each bin.

`make sva` leaves one merged Verilator coverage file per suite in build/cov/. Every suite must hit every bin,
except for those in MISSES, and every bin must be hit by some suite. The total of all suites is not enough:
tb_cpu had no BNE at all, and arch_test hid it (a BNE that worked like BEQ passed all directed tests).
Does not use the percentage of `verilator_coverage --report summary`: that counts illegal bins as holes.
"""

import re
import sys
from pathlib import Path

COV = Path(__file__).resolve().parents[2] / "build" / "cov"
SUITES = ("tb_cpu", "arch_test", "random")

# Bins that a suite does not have to hit: {suite: {bin or group: why}}. A bin listed here that is hit after all
# is an error too, so that the list stays true. "group.*": the suite is not meant to fill this covergroup.
LINK = "the first instruction at a jump target reads the return address only by chance; tb_cpu Test 30 does it"
MISSES = {
    "tb_cpu": {
        "cg_depend.*": "all combinations are the job of the random programs, the directed tests check selected ones",
    },
    "arch_test": {
        "cg_depend.*": "one instruction per test: the operands come from the same few code patterns",
        "cg_control.control.branch_jump": "no jump directly behind a taken branch",
        "cg_control.control.stall": "no load is followed directly by an instruction that uses it",
        "cg_control.control.stall_branch": "the same",
        "cg_forward.rs1_x_rs2.mem_wb_x_mem_wb": "no instruction reads one register twice two cycles after its write",
    },
    "random": {
        "cg_instruction.instruction.FENCE": "riscv-dv runs with +no_fence=1",
        "cg_depend.rs1.load_base_x_link_3": LINK,
        "cg_depend.rs1.store_base_x_link_3": LINK,
        "cg_depend.rs1.branch_x_link_3": LINK,
        "cg_depend.rs1.jalr_x_link_3": LINK,
        "cg_depend.rs2.store_data_x_link_3": LINK,
        "cg_depend.rs2.branch_x_link_3": LINK,
    },
}


def check_suite(hits, misses):
    """Problems of one suite. hits: {bin: hits}, misses: its entry in MISSES."""
    groups = tuple(k[:-1] for k in misses if k.endswith(".*"))
    singles = {k for k in misses if not k.endswith(".*")}
    problems = [(f"not in the coverage model: {k}", k) for k in singles - set(hits)]
    problems += [(f"not in the coverage model: {g}*", g) for g in groups if not any(n.startswith(g) for n in hits)]
    problems += [(f"never hit, and no reason in MISSES: {n}", n) for n in hits
                 if not hits[n] and n not in singles and not n.startswith(groups)]
    problems += [(f"hit, but listed in MISSES: {n}", n) for n in singles if hits.get(n)]
    return [text for text, _ in sorted(problems, key=lambda p: p[1])]


def read_bins(path):
    """{bin name: hits}, without the illegal bins (a hit there has already stopped the simulation)."""
    bins = {}
    for line in path.read_text().splitlines():
        m = re.fullmatch(r"C '(.*)' (\d+)", line)
        if not m:
            continue
        fields = dict(f.split("\x02", 1) for f in m[1].split("\x01") if f)
        if fields.get("t") == "covergroup" and fields.get("bin_type") != "illegal":
            bins[fields["h"]] = bins.get(fields["h"], 0) + int(m[2])
    return bins


def main():
    try:
        hits = {s: read_bins(COV / f"{s}.dat") for s in SUITES}
    except OSError as e:
        sys.exit(f"{e}: run `make cov`")
    names = list(dict.fromkeys(n for s in SUITES for n in hits[s]))
    if not names or any(set(hits[s]) != set(names) for s in SUITES):
        sys.exit("the coverage files have no bins, or not the same ones: run `make cov`")

    print(f"{'cycles in each bin':<40}" + "".join(f"{s:>11}" for s in SUITES))
    for n in names:
        print(f"{n:<40}" + "".join(f"{hits[s][n] or '-':>11}" for s in SUITES))
    covered = [f"{sum(hits[s][n] > 0 for n in names)}/{len(names)}" for s in SUITES]
    print(f"{'bins covered':<40}" + "".join(f"{c:>11}" for c in covered))

    holes = [n for n in names if not any(hits[s][n] for s in SUITES)]
    print(f"\nfunctional coverage: {len(names) - len(holes)}/{len(names)} bins ({100 * (1 - len(holes) / len(names)):.1f}%)"
          + (f", never hit: {', '.join(holes)}" if holes else ""))
    problems = [f"{s}: {p}" for s in SUITES for p in check_suite(hits[s], MISSES[s])]
    if problems:
        print("\n" + "\n".join(problems))
    elif not holes:
        print("every suite hits every bin that it should (exceptions: MISSES in dv/cov/report.py)")
    return 1 if holes or problems else 0


if __name__ == "__main__":
    sys.exit(main())
