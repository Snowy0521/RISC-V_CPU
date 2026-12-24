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

Usage: run_arch_test.py --suite <riscv-arch-test checkout> [--spike PATH] [--prefix PREFIX] [test ...]
"""

import argparse
import os
import struct
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple, Optional

sys.dont_write_bytecode = True  # keep dv/compare/ free of __pycache__
HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "dv" / "compare"))
import compare_trace as ct  # noqa: E402

WORK = ROOT / "build" / "arch_test"
RTL = [ROOT / "rtl" / f for f in ("cpu.v", "alu.v", "register_file.v", "memory.v")]
TB = ROOT / "dv" / "tb" / "tb_firmware.v"
VVP = WORK / "tb_firmware.vvp"

# Directories under riscv-test-suite/rv32i_m, and which tests to take from each
SOURCES = [
    ("I/src", "*.S"),
    # The other misalign* tests need a trap handler or compressed instructions. This one does not:
    # only bit 0 of the JALR target is set, and JALR clears it, so the target is aligned.
    ("privilege/src", "misalign1-jalr-01.S"),
]
EXPECTED_TESTS = 39  # 38 + 1, at riscv-arch-test commit 9bceaf5

MEM_BASE = 0x80000000  # must match link.ld and tb_firmware.v
MEM_ADDR_BITS = 21     # 2 MB, must match link.ld
MAX_CYCLES = 200000    # DUT timeout
MAX_INSNS = 100000     # Spike timeout, in instructions
TIMEOUT_S = 120        # wall clock per command, in case a simulator hangs
FILL = 0xDEADBEEF      # the tests pre-fill the signature with this
SHOW = 3               # failing tests printed in detail


class RunError(Exception):
    """The test produced nothing that can be compared."""


class Result(NamedTuple):
    test: str
    insns: int = 0                       # instructions in the Spike trace
    words: int = 0                       # words in the signature
    trace_at: Optional[int] = None       # index of the first trace mismatch
    sig_at: Optional[int] = None         # index of the first signature mismatch
    sig_diffs: int = 0
    detail: Optional[tuple] = None       # (dut, ref, dut_sig, ref_sig, begin), only on a mismatch
    error: Optional[str] = None

    @property
    def ok(self):
        return self.error is None and self.trace_at is None and self.sig_at is None


def run(cmd, log=None):
    """Run cmd, return (exit code, output). The output also goes to log, if given."""
    try:
        p = subprocess.run([str(c) for c in cmd], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=TIMEOUT_S)
    except subprocess.TimeoutExpired:
        raise RunError(f"{Path(cmd[0]).name} still running after {TIMEOUT_S} s") from None
    if log:
        log.write_text(p.stdout)
    return p.returncode, p.stdout


def must(cmd):
    rc, out = run(cmd)
    if rc != 0:
        errors = [line for line in out.splitlines() if "rror" in line] or out.splitlines() or ["no output"]
        raise RunError(f"{Path(cmd[0]).name} failed: {errors[0]}")
    return out


def build(args, src, base):
    """Compile one test; write .elf, .lst and .img. Returns {symbol: address}."""
    elf = base.with_suffix(".elf")
    # -mno-relax: with relaxation, the padding of the suite's LA macro contains 16-bit c.nop,
    # which RV32I does not have
    must([f"{args.prefix}-gcc", "-march=rv32i", "-mabi=ilp32", "-mno-relax", "-static", "-nostdlib",
          "-DXLEN=32", "-DTEST_CASE_1=True", "-T", HERE / "link.ld", "-Wl,--no-warn-rwx-segments",
          "-I", HERE, "-I", args.suite / "riscv-test-suite" / "env", src, "-o", elf])
    base.with_suffix(".lst").write_text(must([f"{args.prefix}-objdump", "-d", elf]))
    # The image ends where the program ends; memory.v leaves the rest of the memory at zero
    binary = base.with_suffix(".bin")
    must([f"{args.prefix}-objcopy", "-O", "binary", elf, binary])
    data = binary.read_bytes()
    data += bytes(-len(data) % 4)
    base.with_suffix(".img").write_text("".join(f"{w:08x}\n" for (w,) in struct.iter_unpack("<I", data)))
    binary.unlink()

    symbols = {}
    for line in must([f"{args.prefix}-nm", elf]).splitlines():
        fields = line.split()
        if len(fields) == 3:
            symbols[fields[2]] = int(fields[0], 16)
    for name in ("tohost", "begin_signature", "end_signature"):
        if name not in symbols:
            raise RunError(f"no symbol {name} in the ELF")
    return symbols


def read_signature(path, words, who):
    if not path.exists():
        raise RunError(f"{who} wrote no signature, see {path.stem.split('.')[0]}.{who.lower()}.trace")
    sig = [int(line, 16) for line in path.read_text().split()]
    if len(sig) != words:
        raise RunError(f"{who} signature has {len(sig)} words, expected {words}")
    return sig


def run_test(args, src):
    test = src.stem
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

        # Exit codes are ignored: a run that stops early shows up in the trace or signature
        run(["vvp", VVP, f"+firmware={base}.img", f"+tohost={sym['tohost']:x}", f"+max_cycles={MAX_CYCLES}",
             "+trace", f"+signature={out['dut.sig']}", f"+sig_begin={begin:x}", f"+sig_end={end:x}"],
            out["dut.trace"])
        run([args.spike, "--isa=rv32i", f"-m0x{MEM_BASE:x}:{1 << MEM_ADDR_BITS}",
             f"--instructions={MAX_INSNS}", "--log-commits",
             f"+signature={out['spike.sig']}", "+signature-granularity=4", f"{base}.elf"], out["spike.trace"])

        ref = ct.cut_spike(ct.parse_file(out["spike.trace"]), MEM_BASE, sym["tohost"])
        dut = ct.parse_file(out["dut.trace"])
        trace_at = ct.first_mismatch(dut, ref)

        ref_sig = read_signature(out["spike.sig"], words, "Spike")
        if all(w == FILL for w in ref_sig):
            raise RunError("the test stored nothing in the signature")
        if trace_at is not None and not out["dut.sig"].exists():
            # Stopped before tohost, so there is no signature: the trace mismatch is the finding
            return Result(test, len(ref), words, trace_at, detail=(dut, ref, None, ref_sig, begin))
        dut_sig = read_signature(out["dut.sig"], words, "DUT")
    except (RunError, ct.TraceError, OSError, ValueError) as e:
        return Result(test, error=str(e))

    diffs = [i for i in range(words) if dut_sig[i] != ref_sig[i]]
    sig_at = diffs[0] if diffs else None
    detail = (dut, ref, dut_sig, ref_sig, begin) if diffs or trace_at is not None else None
    return Result(test, len(ref), words, trace_at, sig_at, len(diffs), detail)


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


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("tests", nargs="*", help="run only these tests, e.g. add-01")
    ap.add_argument("--suite", type=Path, required=True, help="riscv-arch-test checkout (framework 3.x)")
    ap.add_argument("--spike", default="spike")
    ap.add_argument("--prefix", default="riscv32-unknown-elf", help="toolchain prefix")
    ap.add_argument("-j", "--jobs", type=int, default=min(8, os.cpu_count() or 1))
    args = ap.parse_args()

    src_root = args.suite / "riscv-test-suite" / "rv32i_m"
    sources = {p.stem: p for subdir, pattern in SOURCES for p in sorted((src_root / subdir).glob(pattern))}
    if not sources:
        sys.exit(f"no tests in {src_root}: set ARCH_TEST to a riscv-arch-test checkout (framework 3.x)")
    # "2/2 passed" on an incomplete checkout would look like success
    if not args.tests and len(sources) != EXPECTED_TESTS:
        sys.exit(f"found {len(sources)} tests in {src_root}, expected {EXPECTED_TESTS}: incomplete checkout, "
                 "or another version of the suite (then check the list and update EXPECTED_TESTS)")
    unknown = sorted(set(args.tests) - set(sources))
    if unknown:
        sys.exit(f"unknown test(s): {', '.join(unknown)}")
    selected = [sources[t] for t in sources if not args.tests or t in args.tests]

    WORK.mkdir(parents=True, exist_ok=True)
    try:
        must(["iverilog", "-g2012", f"-Ptb_firmware.MEM_ADDR_BITS={MEM_ADDR_BITS}", "-o", VVP, *RTL, TB])
    except RunError as e:
        sys.exit(str(e))

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(lambda src: run_test(args, src), selected))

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
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
