#!/usr/bin/env python3
"""Print the functional coverage of dv/cov/cpu_cov.sv: how often each test suite hit each bin.

`make sva` leaves one merged Verilator coverage file per suite in build/cov/. Fails if no suite hits a bin.
Does not use the percentage of `verilator_coverage --report summary`: that counts illegal bins as holes.
"""

import re
import sys
from pathlib import Path

COV = Path(__file__).resolve().parents[2] / "build" / "cov"
SUITES = ("tb_cpu", "arch_test", "random")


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
    return 1 if holes else 0


if __name__ == "__main__":
    sys.exit(main())
