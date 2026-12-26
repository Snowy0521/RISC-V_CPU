"""Run one ELF on the core (tb_firmware.v on Icarus, or on Verilator with the
assertions of dv/sva) and on Spike. Shared by dv/arch_test and dv/random."""

import re
import struct
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RTL = ("cpu.v", "alu.v", "register_file.v", "memory.v")
TB = ROOT / "dv" / "tb" / "tb_firmware.v"
SVA = ROOT / "dv" / "sva" / "cpu_sva.sv"
COV = ROOT / "dv" / "cov" / "cpu_cov.sv"
MEM_BASE = 0x80000000  # must match tb_firmware.v and the linker scripts
TIMEOUT_S = 120        # wall clock per command, in case a simulator hangs


class RunError(Exception):
    """The test produced nothing that can be compared."""


class AssertionFired(RunError):
    """An assertion in dv/sva failed or an illegal bin in dv/cov was hit, which also stops the simulation."""


def run(cmd, log=None, timeout=TIMEOUT_S, **kwargs):
    """Run cmd, return (exit code, output). The output also goes to log, if given."""
    try:
        p = subprocess.run([str(c) for c in cmd], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=timeout, **kwargs)
    except subprocess.TimeoutExpired:
        raise RunError(f"{Path(cmd[0]).name} still running after {timeout} s") from None
    if log:
        log.write_text(p.stdout)
    return p.returncode, p.stdout


def must(cmd, **kwargs):
    rc, out = run(cmd, **kwargs)
    if rc != 0:
        errors = [line for line in out.splitlines() if "rror" in line] or out.splitlines() or ["no output"]
        raise RunError(f"{Path(cmd[0]).name} failed: {errors[0]}")
    return out


def build_tb(sim, mem_addr_bits, rtl_dir=ROOT / "rtl"):
    """sim: <name>.vvp is built with Icarus, <name>.sva with Verilator, the assertions and the coverage."""
    sources = [*[rtl_dir / f for f in RTL], TB]
    if sim.suffix == ".sva":
        must(["verilator", "--binary", "--timing", "--assert", "--coverage-user", "-Wno-fatal", "-Wno-TIMESCALEMOD", "-j", "2",
              "--top-module", "tb_firmware", f"-GMEM_ADDR_BITS={mem_addr_bits}",
              "-Mdir", f"{sim}.obj", "-o", sim, *sources, SVA, COV])
    else:
        must(["iverilog", "-g2012", f"-Ptb_firmware.MEM_ADDR_BITS={mem_addr_bits}", "-o", sim, *sources])


def make_image(prefix, base, symbols):
    """From <base>.elf write <base>.lst and <base>.img. Returns {symbol: address}; `symbols` must exist."""
    elf = f"{base}.elf"
    Path(f"{base}.lst").write_text(must([f"{prefix}-objdump", "-d", elf]))
    # The image ends where the program ends; memory.v leaves the rest of the memory at zero
    binary = Path(f"{base}.bin")
    must([f"{prefix}-objcopy", "-O", "binary", elf, binary])
    data = binary.read_bytes()
    data += bytes(-len(data) % 4)
    Path(f"{base}.img").write_text("".join(f"{w:08x}\n" for (w,) in struct.iter_unpack("<I", data)))
    binary.unlink()

    found = {}
    for line in must([f"{prefix}-nm", elf]).splitlines():
        fields = line.split()
        if len(fields) == 3:
            found[fields[2]] = int(fields[0], 16)
    for name in symbols:
        if name not in found:
            raise RunError(f"no symbol {name} in the ELF")
    return found


def max_cycles(insns):
    """DUT timeout when the length of the run is known from Spike."""
    # The worst instruction costs 4 cycles (taken branch); more means that the core is stuck
    return 4 * insns + 100


# Exit codes of both simulators are ignored: a run that stops early shows up in the comparison.

def run_dut(sim, base, tohost, max_cycles, *plusargs, trace=None):
    """The trace goes to <base>.dut.trace, or to `trace`. Raises AssertionFired if an assertion fails."""
    trace = trace or Path(f"{base}.dut.trace")
    if sim.suffix == ".sva":
        plusargs += (f"+verilator+coverage+file+{trace.with_suffix('.cov')}",)
    _, out = run([*(["vvp"] if sim.suffix == ".vvp" else []), sim, f"+firmware={base}.img", f"+tohost={tohost:x}",
                  f"+max_cycles={max_cycles}", "+trace", *plusargs], trace)
    fired = re.search(r"Assertion failed in \S*\.(\w+): (.*)", out)
    if fired:
        raise AssertionFired(f"assertion {fired[1]}: {fired[2]}")


def merge_coverage(suite, bases):
    """Add up the coverage of the programs of a suite in build/cov/<suite>.dat, for dv/cov/report.py."""
    out = ROOT / "build" / "cov" / f"{suite}.dat"
    out.parent.mkdir(parents=True, exist_ok=True)
    must(["verilator_coverage", "--write", out, *(f"{base}.dut.cov" for base in bases)])


def run_spike(spike, base, mem_addr_bits, max_insns, *options):
    run([spike, "--isa=rv32i", f"-m0x{MEM_BASE:x}:{1 << mem_addr_bits}", f"--instructions={max_insns}",
         "--log-commits", *options, f"{base}.elf"], Path(f"{base}.spike.trace"))


def read_signature(path, words, who):
    """The memory dump of one simulator (`who`: DUT or Spike) as a list of words."""
    if not path.exists():
        raise RunError(f"{who} wrote no signature, see {path.stem.split('.')[0]}.{who.lower()}.trace")
    sig = [int(line, 16) for line in path.read_text().split()]
    if len(sig) != words:
        raise RunError(f"{who} signature has {len(sig)} words, expected {words}")
    return sig
