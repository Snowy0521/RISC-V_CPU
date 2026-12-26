#!/usr/bin/env python3
"""Run the riscv-arch-test tests for RV32I on the core and on Spike and compare the results.

For each test: compile it, run the ELF on both simulators, then compare
  trace      every retired instruction (dv/compare/compare_trace.py): finds the first wrong one
  signature  the words between begin_signature and end_signature at the end of the run: what the
             stores really left in memory, which the trace cannot show (it prints rs2, not the
             bytes written)
The expected signature comes from Spike. A saved run of the core itself would only show that a
result changed, not that it was wrong.

A test passes only if both match. A missing, empty or short signature is an error, never a match.
A full run also fails if the checkout does not contain exactly EXPECTED_TESTS tests.
Exit code: 0 only if every selected test passes.

--mutants also runs every mutant of dv/mutation/mutants.py on the same tests: which bugs would this
suite have found?

Usage: run_arch_test.py --suite <riscv-arch-test checkout> [--spike PATH] [--prefix PREFIX] [--mutants] [test ...]
"""

import argparse
import os
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple, Optional

sys.dont_write_bytecode = True  # keep dv/compare/ free of __pycache__
HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(ROOT / "dv" / "compare"), str(ROOT / "dv" / "mutation")]
import compare_trace as ct  # noqa: E402
import cosim  # noqa: E402
from cosim import MEM_BASE, RunError, must  # noqa: E402

WORK = ROOT / "build" / "arch_test"

# (directory under riscv-test-suite/rv32i_m, which tests to take, prefix for the test name)
SOURCES = [
    ("I/src", "*.S", ""),
    # HINT encodings, mostly instructions with rd = x0: they must change nothing but the PC.
    # The files have the same names as in I/src, hence the prefix.
    ("hints/src", "*.S", "hints-"),
    # The other misalign* tests need a trap handler or compressed instructions. This one does not:
    # only bit 0 of the JALR target is set, and JALR clears it, so the target is aligned.
    ("privilege/src", "misalign1-jalr-01.S", ""),
]
EXPECTED_TESTS = 61  # 38 + 22 + 1, at riscv-arch-test commit 9bceaf5

MEM_ADDR_BITS = 21     # 2 MB, must match link.ld
MAX_CYCLES = 200000    # DUT timeout
MAX_INSNS = 100000     # Spike timeout, in instructions
FILL = 0xDEADBEEF      # the tests pre-fill the signature with this
SHOW = 3               # failing tests printed in detail


class Result(NamedTuple):
    test: str
    insns: int = 0                       # instructions in the Spike trace
    words: int = 0                       # words in the signature
    trace_at: Optional[int] = None       # index of the first trace mismatch
    sig_at: Optional[int] = None         # index of the first signature mismatch
    sig_diffs: int = 0
    detail: Optional[tuple] = None       # (dut, ref, dut_sig, ref_sig, begin), only on a mismatch
    sym: Optional[dict] = None
    error: Optional[str] = None

    @property
    def ok(self):
        return self.error is None and self.trace_at is None and self.sig_at is None


def build(args, src, base):
    """Compile one test; write .elf, .lst and .img. Returns {symbol: address}."""
    elf = base.with_suffix(".elf")
    # -mno-relax: with relaxation, the padding of the suite's LA macro contains 16-bit c.nop,
    # which RV32I does not have
    must([f"{args.prefix}-gcc", "-march=rv32i", "-mabi=ilp32", "-mno-relax", "-static", "-nostdlib",
          "-DXLEN=32", "-DTEST_CASE_1=True", "-T", HERE / "link.ld", "-Wl,--no-warn-rwx-segments",
          "-I", HERE, "-I", args.suite / "riscv-test-suite" / "env", src, "-o", elf])
    return cosim.make_image(args.prefix, base, ("tohost", "begin_signature", "end_signature"))


def signature_options(path, sym):
    """Options that make tb_firmware.v write the signature to `path`."""
    return f"+signature={path}", f"+sig_begin={sym['begin_signature']:x}", f"+sig_end={sym['end_signature']:x}"


def run_test(args, test, src):
    base = WORK / test
    out = {k: WORK / f"{test}.{k}" for k in ("dut.trace", "spike.trace", "dut.sig", "spike.sig")}
    for path in out.values():
        path.unlink(missing_ok=True)  # a result left over from an earlier run must not be compared
    try:
        sym = build(args, src, base)
        begin, end = sym["begin_signature"], sym["end_signature"]
        words = (end - begin) // 4
        if words <= 0:
            raise RunError("the signature region is empty, nothing to compare")

        cosim.run_dut(args.sim, base, sym["tohost"], MAX_CYCLES, *signature_options(out["dut.sig"], sym))
        cosim.run_spike(args.spike, base, MEM_ADDR_BITS, MAX_INSNS,
                        f"+signature={out['spike.sig']}", "+signature-granularity=4")

        ref = ct.cut_spike(ct.parse_file(out["spike.trace"]), MEM_BASE, sym["tohost"])
        dut = ct.parse_file(out["dut.trace"])
        trace_at = ct.first_mismatch(dut, ref)

        ref_sig = cosim.read_signature(out["spike.sig"], words, "Spike")
        if all(w == FILL for w in ref_sig):
            raise RunError("the test stored nothing in the signature")
        if trace_at is not None and not out["dut.sig"].exists():
            # Stopped before tohost, so there is no signature: the trace mismatch is the finding
            return Result(test, len(ref), words, trace_at, detail=(dut, ref, None, ref_sig, begin))
        dut_sig = cosim.read_signature(out["dut.sig"], words, "DUT")
    except (RunError, ct.TraceError, OSError, ValueError) as e:
        return Result(test, error=str(e))

    diffs = [i for i in range(words) if dut_sig[i] != ref_sig[i]]
    sig_at = diffs[0] if diffs else None
    detail = (dut, ref, dut_sig, ref_sig, begin) if diffs or trace_at is not None else None
    return Result(test, len(ref), words, trace_at, sig_at, len(diffs), detail, sym)


def show_detail(r):
    print(f"\n--- {r.test}")
    dut, ref, dut_sig, ref_sig, begin = r.detail
    if r.trace_at is not None:
        ct.report(r.trace_at, dut, ref, ct.load_disassembly(WORK / f"{r.test}.lst"))
    if r.sig_at is not None:
        i = r.sig_at
        print(f"SIGNATURE: {r.sig_diffs} of {r.words} words differ, first is word {i} (0x{begin + 4 * i:08x})")
        print(f"  Spike  {ref_sig[i]:08x}")
        print(f"  DUT    {dut_sig[i]:08x}{'  (never written)' if dut_sig[i] == FILL else ''}")


def run_mutants(args, results):
    """Run every mutant on the tests until one shows a mismatch, in the trace or in the signature."""
    import cosim_mutants

    refs = {}
    for r in sorted(results, key=lambda r: r.insns):  # short tests first: most mutants fail early
        ref = ct.cut_spike(ct.parse_file(WORK / f"{r.test}.spike.trace"), MEM_BASE, r.sym["tohost"])
        refs[r.test] = r.sym, ref, cosim.read_signature(WORK / f"{r.test}.spike.sig", r.words, "Spike")

    def find(sim, work):
        trace, sig = work / "dut.trace", work / "dut.sig"
        for test, (sym, ref, ref_sig) in refs.items():
            sig.unlink(missing_ok=True)
            cosim.run_dut(sim, WORK / test, sym["tohost"], cosim.max_cycles(len(ref)),
                          *signature_options(sig, sym), trace=trace)
            try:
                dut = ct.parse_file(trace)
            except ct.TraceError:
                dut = []  # nothing retired
            at = ct.first_mismatch(dut, ref)
            if at is not None:
                return f"{test}, instruction {at}"
            if cosim.read_signature(sig, len(ref_sig), "DUT") != ref_sig:
                return f"{test}, signature"
        return None

    return cosim_mutants.run("arch", f"{len(results)} arch tests", find, WORK / "mutants",
                             MEM_ADDR_BITS, os.cpu_count() or 1, args.sim.name)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("tests", nargs="*", help="run only these tests, e.g. add-01")
    ap.add_argument("--suite", type=Path, required=True, help="riscv-arch-test checkout (framework 3.x)")
    ap.add_argument("--spike", default="spike")
    ap.add_argument("--prefix", default="riscv32-unknown-elf", help="toolchain prefix")
    ap.add_argument("--mutants", action="store_true", help="also run the mutants on these tests")
    ap.add_argument("-j", "--jobs", type=int, default=min(8, os.cpu_count() or 1))
    ap.add_argument("--sva", action="store_true", help="simulate with Verilator, the assertions in dv/sva and the coverage in dv/cov")
    args = ap.parse_args()
    args.sim = WORK / ("tb_firmware.sva" if args.sva else "tb_firmware.vvp")
    if args.mutants and args.tests:
        ap.error("--mutants needs all tests: the misses listed in mutants.py are for the whole suite")

    src_root = args.suite / "riscv-test-suite" / "rv32i_m"
    sources = {prefix + p.stem: p for subdir, pattern, prefix in SOURCES
               for p in sorted((src_root / subdir).glob(pattern))}
    if not sources:
        sys.exit(f"no tests in {src_root}: set ARCH_TEST to a riscv-arch-test checkout (framework 3.x)")
    # "2/2 passed" on an incomplete checkout would look like success
    if not args.tests and len(sources) != EXPECTED_TESTS:
        sys.exit(f"found {len(sources)} tests in {src_root}, expected {EXPECTED_TESTS}: incomplete checkout, "
                 "or another version of the suite (then check the list and update EXPECTED_TESTS)")
    unknown = sorted(set(args.tests) - set(sources))
    if unknown:
        sys.exit(f"unknown test(s): {', '.join(unknown)}")
    selected = [t for t in sources if not args.tests or t in args.tests]

    WORK.mkdir(parents=True, exist_ok=True)
    try:
        cosim.build_tb(args.sim, MEM_ADDR_BITS)
    except RunError as e:
        sys.exit(str(e))

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(lambda test: run_test(args, test, sources[test]), selected))

    print(f"{'test':<20}{'insns':>7}  {'trace':<10}{'words':>6}  signature")
    for r in results:
        if r.error:
            print(f"{r.test:<20}ERROR: {r.error}")
            continue
        trace = "match" if r.trace_at is None else "MISMATCH"
        sig = ("none (stopped early)" if r.detail and r.detail[2] is None
               else "match" if r.sig_at is None else "MISMATCH")
        print(f"{r.test:<20}{r.insns:>7}  {trace:<10}{r.words:>6}  {sig}")

    failed = [r for r in results if not r.ok]
    for r in [r for r in failed if r.detail][:SHOW]:
        show_detail(r)
    print(f"\n{len(results) - len(failed)}/{len(results)} passed. Files: {WORK.relative_to(ROOT)}/")
    if failed:
        print(f"failed: {', '.join(r.test for r in failed)}")
        if args.mutants:
            print("mutants not run: the unmutated design must match first")
        return 1
    if args.sva:
        cosim.merge_coverage("arch_test", [WORK / r.test for r in results])
    return 0 if not args.mutants or run_mutants(args, results) else 1


if __name__ == "__main__":
    sys.exit(main())
