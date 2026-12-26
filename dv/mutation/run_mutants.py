#!/usr/bin/env python3
"""Mutation testing for the directed testbenches.

For each mutant in mutants.py: copy the repo sources into build/mutation/<id>/, apply the
edits, run `make -k test`, and compare the result with the mutant's expectation.

  killed    make test failed, and the output contains the mutant's `killer` text
  KILLED?   make test failed, but not by the expected check (caught by accident)
  survived  make test passed

The unmutated design is run first and must pass. The script exits non-zero when any
mutant does not match its expectation, or when an edit does not apply.

Usage: python3 dv/mutation/run_mutants.py [-j N] [mutant_id ...]
"""

import argparse
import os
import re
import shutil
import signal
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True  # keep dv/mutation/ free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
from mutants import KIND_REQUIRED_AFTER, KINDS, MUTANTS  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "build" / "mutation"
COPY = ["Makefile", "rtl", "dv/tb", "sw"]
TIMEOUT_S = 300


def check_list(mutants):
    """Catch list mistakes that would silently weaken the run."""
    errors = []
    for i, m in enumerate(mutants):
        missing = [k for k in ("id", "desc", "edits", "expect") if k not in m]
        if missing:
            errors.append(f"entry {i} ({m.get('id', '?')}): missing {', '.join(missing)}")
    if errors:
        sys.exit("mutants.py:\n  " + "\n  ".join(errors))
    ids = [m["id"] for m in mutants]
    for dup in sorted({i for i in ids if ids.count(i) > 1}):
        errors.append(f"duplicate id: {dup}")
    for m in mutants:
        if m["expect"] not in ("killed", "survives"):
            errors.append(f"{m['id']}: expect must be 'killed' or 'survives'")
        if m["expect"] == "killed" and not m.get("killer"):
            errors.append(f"{m['id']}: a killed mutant needs a killer (else accidental kills go unnoticed)")
        if m["expect"] == "survives" and not m.get("note"):
            errors.append(f"{m['id']}: a surviving mutant needs a note saying why")
        for suite in set(m.get("misses", {})) - {"arch", "random"}:
            errors.append(f"{m['id']}: unknown suite {suite!r} in misses")
        if "kind" in m and m["kind"] not in KINDS:
            errors.append(f"{m['id']}: unknown kind {m['kind']!r}; one of {', '.join(KINDS)}")
        num = re.match(r"m(\d+)", m["id"])  # m21a -> 21
        if num and int(num.group(1)) > KIND_REQUIRED_AFTER and "kind" not in m:
            errors.append(f"{m['id']}: new mutants need a kind (see KINDS and the checklist in mutants.py)")
        for rel, _, _ in m["edits"]:
            if not rel.startswith("rtl/"):
                errors.append(f"{m['id']}: edits {rel}; mutants may only change rtl/")
    if errors:
        sys.exit("mutants.py:\n  " + "\n  ".join(errors))


def make_copy(name):
    """Fresh copy of the sources needed by `make test`."""
    dst = WORK / name
    if dst.exists():
        shutil.rmtree(dst)
    for item in COPY:
        src = ROOT / item
        if src.is_dir():
            shutil.copytree(src, dst / item)
        else:
            (dst / item).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst / item)
    return dst


def apply_edits(dst, edits):
    for rel, find, replace in edits:
        path = dst / rel
        text = path.read_text()
        n = text.count(find)
        if n != 1:
            raise ValueError(f"{rel}: pattern found {n} times, expected 1: {find[:60]!r}")
        path.write_text(text.replace(find, replace))


def run_make(dst, name):
    log = WORK / f"{name}.log"
    # Own process group, so a timeout kills vvp/iverilog too, not just make
    p = subprocess.Popen(["make", "-k", "test"], cwd=dst, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, start_new_session=True)
    try:
        out, _ = p.communicate(timeout=TIMEOUT_S)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        out, _ = p.communicate()
        out += f"\n[run_mutants] make timed out after {TIMEOUT_S}s\n"
        rc = -1
    log.write_text(out)
    return rc, out, log


def run_mutant(m):
    dst = WORK / m["id"]
    try:
        make_copy(m["id"])
        apply_edits(dst, m["edits"])
    except (ValueError, OSError) as e:
        shutil.rmtree(dst, ignore_errors=True)
        return dict(m, result="ERROR", ok=False, detail=str(e))

    rc, out, log = run_make(dst, m["id"])
    if rc == 0:
        result = "survived"
    elif m.get("killer") and m["killer"] not in out:
        result = "KILLED?"
    else:
        result = "killed"

    ok = (result == "killed") if m["expect"] == "killed" else (result == "survived")
    detail = m.get("killer", "") if result == "killed" else m.get("note", "")
    if result == "KILLED?":
        detail = f"expected '{m['killer']}' not in output, see {log.relative_to(ROOT)}"
    shutil.rmtree(dst, ignore_errors=True)  # keep only the log
    return dict(m, result=result, ok=ok, detail=detail)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("ids", nargs="*", help="run only these mutants")
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 1)
    args = ap.parse_args()

    check_list(MUTANTS)
    mutants = [m for m in MUTANTS if not args.ids or m["id"] in args.ids]
    unknown = set(args.ids) - {m["id"] for m in MUTANTS}
    if unknown:
        sys.exit(f"unknown mutant(s): {', '.join(sorted(unknown))}")

    WORK.mkdir(parents=True, exist_ok=True)

    # The unmutated design must pass, or every mutant would look killed
    print("baseline: running make test on the unmutated design ...", flush=True)
    rc, _, log = run_make(make_copy("baseline"), "baseline")
    shutil.rmtree(WORK / "baseline", ignore_errors=True)
    if rc != 0:
        sys.exit(f"baseline fails make test, see {log.relative_to(ROOT)}")

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(run_mutant, mutants))

    w = max(len(r["id"]) for r in results)
    print(f"\n{'mutant':<{w}}  {'expect':<8}  {'result':<8}  ok    detail")
    for r in results:
        print(f"{r['id']:<{w}}  {r['expect']:<8}  {r['result']:<8}  {'yes' if r['ok'] else 'NO ':<4}  {r['detail']}")

    killed = sum(r["result"] == "killed" for r in results)
    bad = [r["id"] for r in results if not r["ok"]]
    print(f"\n{killed}/{len(results)} killed by their intended check; "
          f"{sum(r['expect'] == 'survives' for r in results)} expected survivors. Logs: {WORK.relative_to(ROOT)}/")
    if bad:
        sys.exit(f"mismatch with expectation: {', '.join(bad)}")
    print("all mutants match their expectation")


if __name__ == "__main__":
    main()
