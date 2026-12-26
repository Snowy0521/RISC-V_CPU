#!/usr/bin/env python3
"""Random regression: riscv-dv programs on the core and on Spike, traces and final memory compared.

For each seed: generate a program with riscv-dv (SystemVerilog/UVM, simulated with Verilator),
compile it, run the ELF on both simulators, then compare
  trace      every retired instruction (dv/compare/compare_trace.py)
  memory     from the start of the program to _end, when the program has stopped. The trace prints what
             a store should write, and only for stores that retire. A store that hits the wrong bytes, or
             one that should have been flushed, shows up there only if a later load reads the word.
The seed decides the program, so a failing seed reproduces the failure.

  fixed seeds (default)  same programs every time: a failure comes from the change under test
  --new N                N new seeds: looks for bugs that the fixed programs do not reach

The generator is built once under build/random/ and rebuilt when its sources change. Generating a
program takes 10 to 20 s, so the programs are kept and reused while the generator, its options and
the seed stay the same. The simulations always run.
user_extension/ adds streams that riscv-dv does not have: a jump right behind a branch, and a
memory access right behind a branch or a jump.

A run fails if any program mismatches, does not halt or cannot be generated, and also if the
programs did not contain the situations they are meant to create (see SITUATIONS): a regression
that stopped generating hazards would otherwise keep passing.

--mutants also runs every mutant of dv/mutation/mutants.py on the same programs: which bugs would
this regression have found?

Usage: run_random.py --riscv-dv DIR --uvm DIR --verilator PATH [--spike PATH] [--new N] [seed ...]
"""

import argparse
import hashlib
import os
import random
import shutil
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import NamedTuple, Optional

sys.dont_write_bytecode = True  # keep dv/ free of __pycache__
HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path[:0] = [str(ROOT / "dv" / "compare"), str(ROOT / "dv" / "mutation")]
import compare_trace as ct  # noqa: E402
import cosim  # noqa: E402
from cosim import MEM_BASE, RunError, must, run  # noqa: E402

WORK = ROOT / "build" / "random"
GEN_DIR = WORK / "generator"
GENERATOR = GEN_DIR / "Vuvm"
USER_EXT = HERE / "user_extension"

# The Verilator commit that riscv-dv's own CI uses. Verilator 5.053 also builds the generator, but
# silently ignores some constraints: load/store streams overwrite their own base register.
VERILATOR_REV = "ae4ea92"

# riscv-dv creates an instruction as a shallow copy of a template: `new instr_template[name]`. The
# copy includes the template's random generator state, so every copy starts from the same state:
# without this fix, all ~60 slti of a program had the same immediate and 15 of 16 bne were
# identical. Reseeding each copy fixes it. The patched file goes to GEN_DIR; the checkout is not changed.
COPY_FILE = Path("isa") / "riscv_instr.sv"
COPY_LINE = "     instr_h = new instr_template[name];\n"
COPY_COUNT = 3
RESEED_LINE = "     instr_h.srandom($urandom());\n"

# Another version of riscv-dv gives other programs for the same seeds. Compared by content and only
# where this script uses it, so a branch that changes something else (pygen) is fine.
RISCV_DV_REV = "29bc7a3"
RISCV_DV_USED = ("files.f", "src", "test", "target/rv32i", "scripts/link.ld")

DEFAULT_SEEDS = range(1, 9)
MEM_ADDR_BITS = 21     # 2 MB, enough for the data and stack sections of riscv-dv
MAX_INSNS = 50000      # Spike timeout, in instructions
MIN_INSNS = 500        # a shorter run means that the generated program is broken
SHOW = 3               # failing seeds printed in detail

GEN_OPTIONS = [
    "+UVM_TESTNAME=riscv_instr_base_test", "+UVM_VERBOSITY=UVM_LOW", "+num_of_tests=1", "+start_idx=0",
    "+instr_cnt=500", "+num_of_sub_program=0",
    # RV32I without traps, CSRs or compressed instructions
    "+bare_program_mode=1", "+boot_mode=m", "+disable_compressed_instr=1", "+no_csr_instr=1",
    "+no_ebreak=1", "+no_wfi=1", "+no_dret=1", "+no_fence=1",
]
# Directed streams mixed into the random instructions: (class name, streams per 1000 instructions)
STREAMS = [
    ("riscv_load_store_rand_instr_stream", 20),
    ("riscv_hazard_instr_stream", 40),              # few registers, so many dependencies
    ("riscv_load_store_hazard_instr_stream", 20),   # loads and stores to the same addresses
    ("riscv_jal_instr", 20),
    ("riscv_loop_instr", 10),                       # backward branches
    ("branch_then_jump_stream", 30),                # user_extension/
    ("redirect_then_mem_stream", 60),               # user_extension/
    ("loaded_value_stream", 40),                    # user_extension/
]

VERILATE_FLAGS = ["--cc", "--exe", "--main", "--timing", "--vpi", "--top-module", "riscv_instr_gen_tb_top",
                  "-Wno-fatal", "-Wno-lint", "-Wno-ENUMVALUE", "-Wno-COVERIGN", "-Wno-CONSTRAINTIGN",
                  "-Wno-SYMRSVDWORD"]

# Situations that the programs must contain, counted in the Spike trace. lu-: a load and right behind it an
# instruction that uses the result, by what it uses it for. A total hid that some uses never happened.
SITUATIONS = ("lu-alu", "lu-ld-base", "lu-st-base", "lu-st-data", "lu-branch", "lu-jalr", "br+jal", "br+jalr", "br+store", "br+load-use", "jump+store")


class Result(NamedTuple):
    seed: int
    insns: int = 0
    counts: Optional[dict] = None
    mismatch_at: Optional[int] = None    # index of the first trace mismatch
    mem_diffs: Optional[list] = None     # [(address, DUT word, Spike word)]; None: the DUT stopped early
    detail: Optional[tuple] = None       # (dut, ref), only on a mismatch
    sym: Optional[dict] = None
    error: Optional[str] = None

    @property
    def ok(self):
        return self.error is None and self.mismatch_at is None and self.mem_diffs == []


# ------------------------------------------------------------------ Generator
def tool_env(args):
    env = dict(os.environ, RISCV_DV_ROOT=str(args.riscv_dv))
    env.pop("VERILATOR_ROOT", None)  # may point to another Verilator installation
    return env


def check_riscv_dv(path):
    rc, out = run(["git", "-C", path, "diff", "--quiet", RISCV_DV_REV, "--", *RISCV_DV_USED])
    if rc == 1:
        raise RunError(f"{path} differs from riscv-dv commit {RISCV_DV_REV} in {', '.join(RISCV_DV_USED)}: "
                       "the seeds would give other programs (see docs/setup.md)")
    if rc != 0:
        raise RunError(f"cannot compare {path} with riscv-dv commit {RISCV_DV_REV}: "
                       f"{(out.splitlines() or ['git failed'])[0]}")


def build_generator(args):
    """Returns a string that changes whenever the generated programs could change."""
    for path, what in ((args.riscv_dv / "files.f", "RISCV_DV"), (args.uvm / "src" / "uvm.sv", "UVM"),
                       (args.verilator, "RISCV_DV_VERILATOR")):
        if not path.exists():
            raise RunError(f"{path} not found: set {what} (see docs/setup.md)")
    check_riscv_dv(args.riscv_dv)
    env = tool_env(args)
    version = must([args.verilator, "--version"], env=env).strip()
    if VERILATOR_REV not in version:
        raise RunError(f"{version} is not the pinned commit {VERILATOR_REV}; others may ignore constraints")

    # Verilator solves the constraints with the z3 on PATH; another version gives other programs
    if not shutil.which("z3"):
        raise RunError("z3 not found on PATH: Verilator needs it to solve constraints")
    z3 = must(["z3", "--version"]).strip()

    # Rebuild when any input changed
    digest = hashlib.sha256(" ".join([version, *VERILATE_FLAGS, RESEED_LINE]).encode())
    inputs = [args.riscv_dv / "files.f", *USER_EXT.glob("*.sv*")]
    for tree in (args.riscv_dv / "src", args.riscv_dv / "test", args.riscv_dv / "target" / "rv32i",
                 args.uvm / "src"):
        inputs += [p for p in tree.rglob("*") if p.is_file()]
    for path in sorted(inputs):
        digest.update(str(path).encode() + path.read_bytes())
    stamp = GEN_DIR / "inputs.sha256"
    program_key = f"{digest.hexdigest()} {z3}"
    if GENERATOR.exists() and stamp.exists() and stamp.read_text() == digest.hexdigest():
        return program_key

    print("building the riscv-dv generator (a minute or two, only when its sources change) ...", flush=True)
    GEN_DIR.mkdir(parents=True, exist_ok=True)
    stamp.unlink(missing_ok=True)
    source = (args.riscv_dv / "src" / COPY_FILE).read_text()
    if source.count(COPY_LINE) != COPY_COUNT:
        raise RunError(f"riscv-dv {COPY_FILE} changed: check whether the reseed fix is still needed")
    patched = GEN_DIR / "patched"
    (patched / COPY_FILE).parent.mkdir(parents=True, exist_ok=True)
    (patched / COPY_FILE).write_text(source.replace(COPY_LINE, COPY_LINE + RESEED_LINE))

    jobs = str(args.jobs)
    uvm = args.uvm / "src"
    log = GEN_DIR / "build.log"
    # These two directories come first, so their files are used instead of riscv-dv's
    rc, _ = run([args.verilator, *VERILATE_FLAGS, "-Mdir", GEN_DIR, "-o", GENERATOR.name, "-j", jobs,
                 f"+incdir+{patched}", f"+incdir+{USER_EXT}", uvm / "uvm.sv", uvm / "dpi" / "uvm_dpi.cc", "-f", "files.f",
                 f"+incdir+{uvm}", f"+incdir+{args.riscv_dv / 'target' / 'rv32i'}"],
                log, timeout=600, cwd=args.riscv_dv, env=env)
    if rc != 0:
        raise RunError(f"verilator failed, see {log.relative_to(ROOT)}")
    # -O0: the C++ compile time matters more than the 2 s run time of the generator
    rc, _ = run(["make", "-C", GEN_DIR, "-j", jobs, "-f", "Vriscv_instr_gen_tb_top.mk", "OPT_FAST=-O0",
                 "OPT_SLOW=-O0", "OPT_GLOBAL=-O1", *(["OBJCACHE=ccache"] if shutil.which("ccache") else [])],
                log, timeout=1800, env=env)
    if rc != 0:
        raise RunError(f"compiling the generator failed, see {log.relative_to(ROOT)}")
    stamp.write_text(digest.hexdigest())
    return program_key


def generate(args, seed, base):
    """Write <base>.S, or keep it if it is what the generator would write again."""
    log, source, stamp = Path(f"{base}.gen.log"), Path(f"{base}.S"), Path(f"{base}.S.sha256")
    streams = [f"+directed_instr_{i}={name},{ratio}" for i, (name, ratio) in enumerate(STREAMS)]

    def key():  # includes the program itself, so an edited file is generated again
        inputs = " ".join([args.program_key, *GEN_OPTIONS, *streams, str(seed)])
        return hashlib.sha256(inputs.encode() + source.read_bytes()).hexdigest()

    if source.exists() and stamp.exists() and stamp.read_text() == key():
        return
    source.unlink(missing_ok=True)
    out = base.parent / "gen"   # riscv-dv appends _<test index>
    rc, text = run([GENERATOR, *GEN_OPTIONS, *streams, f"+asm_file_name={out}", f"+verilator+seed+{seed}"],
                   log, cwd=base.parent, env=tool_env(args))
    asm = base.parent / "gen_0.S"
    # Not only the exit code: after a constraint failure the program may exist but be wrong
    bad = [line for line in text.splitlines() if line.startswith(("UVM_FATAL", "UVM_ERROR", "%Error"))
           and not line.endswith(":    0")]
    if rc != 0 or bad or not asm.exists():
        raise RunError(f"generator failed: {bad[0] if bad else f'exit code {rc}'}, see {log.relative_to(ROOT)}")
    asm.replace(source)
    stamp.write_text(key())


# ------------------------------------------------------------------ One seed
def reads(insn):
    """Registers read by an RV32I instruction."""
    opcode, rs1, rs2 = insn & 0x7F, insn >> 15 & 31, insn >> 20 & 31
    if opcode in (0x33, 0x23, 0x63):              # OP, STORE, BRANCH
        return {rs1, rs2}
    return {rs1} if opcode in (0x13, 0x03, 0x67) else set()  # OP-IMM, LOAD, JALR


def load_uses(rd, insn):
    """The SITUATIONS lu-* for an instruction right behind a load to rd."""
    by_rs1 = {0x33: "lu-alu", 0x13: "lu-alu", 0x03: "lu-ld-base", 0x23: "lu-st-base", 0x63: "lu-branch", 0x67: "lu-jalr"}
    by_rs2 = {0x33: "lu-alu", 0x23: "lu-st-data", 0x63: "lu-branch"}
    uses = {by_rs1.get(insn & 0x7F) if insn >> 15 & 31 == rd else None,
            by_rs2.get(insn & 0x7F) if insn >> 20 & 31 == rd else None}
    return uses - {None}


def count_situations(ref, image):
    """image: the program as a list of words. The instructions behind a taken branch or a jump never
    retire, so they are not in the trace and have to be read from there."""
    counts = dict.fromkeys(SITUATIONS, 0)
    for r, following in zip(ref, ref[1:]):
        opcode = r.insn & 0x7F
        if opcode == 0x03 and r.rd:
            for use in load_uses(r.rd, following.insn):
                counts[use] += 1
        if opcode == 0x63 and following.pc != r.pc + 4:
            behind, second = image[(r.pc + 4 - MEM_BASE) // 4] & 0x7F, image[(r.pc + 8 - MEM_BASE) // 4]
            loaded = image[(r.pc + 4 - MEM_BASE) // 4] >> 7 & 31
            counts["br+jal"] += behind == 0x6F
            counts["br+jalr"] += behind == 0x67
            counts["br+store"] += behind == 0x23
            counts["br+load-use"] += behind == 0x03 and loaded != 0 and loaded in reads(second)
        if opcode in (0x6F, 0x67):
            counts["jump+store"] += image[(r.pc + 4 - MEM_BASE) // 4] & 0x7F == 0x23
    return counts


def check_variety(text):
    """The instructions must differ from each other, see COPY_LINE."""
    # slti, sltiu, xori, ori, andi: the immediate is random. addi also comes from la and li.
    imms = [w >> 20 for w in text if w & 0x7F == 0x13 and w >> 12 & 7 in (2, 3, 4, 6, 7)]
    if not imms or len(set(imms)) < len(imms) / 2:
        raise RunError(f"only {len(set(imms))} different immediates in {len(imms)} instructions: "
                       "the generator is not random")


def dump_memory(path, sym):
    """Options that make tb_firmware.v write the memory from MEM_BASE to _end to `path`."""
    return f"+signature={path}", f"+sig_begin={MEM_BASE:x}", f"+sig_end={sym['_end']:x}"


def compare_memory(path, ref_mem, sym):
    """[(address, DUT word, Spike word)] for the words that differ at the end of the run."""
    dut_mem = cosim.read_signature(path, len(ref_mem), "DUT")
    diffs = [(MEM_BASE + 4 * i, d, r) for i, (d, r) in enumerate(zip(dut_mem, ref_mem)) if d != r]
    # Spike clears tohost after reading it. The trace already compares the store to it.
    return [diff for diff in diffs if diff[0] != sym["tohost"]]


def report_memory(diffs, ref, dis):
    addr, dut_word, ref_word = diffs[0]
    print(f"MEMORY: {len(diffs)} words differ at the end of the run, first is 0x{addr:08x}")
    print(f"  Spike  {ref_word:08x}\n  DUT    {dut_word:08x}")
    stores = [r for r in ref if r.insn & 0x7F == 0x23 and r.addr & ~3 == addr]
    if stores:
        print("last store to this word in the trace:")
        print(f"  {ct.show(stores[-1], dis)}")
    else:
        print("no store in the trace writes this word: a wrong address, or a store that should have been flushed")


def run_seed(args, seed):
    base = WORK / f"seed_{seed}" / "test"
    base.parent.mkdir(parents=True, exist_ok=True)
    for ext in ("elf", "img", "dut.trace", "spike.trace", "dut.mem", "spike.mem"):
        Path(f"{base}.{ext}").unlink(missing_ok=True)  # an earlier result must not be compared
    try:
        generate(args, seed, base)
        # -mno-relax: relaxation would change the instructions that riscv-dv chose
        must([f"{args.prefix}-gcc", "-march=rv32i", "-mabi=ilp32", "-mno-relax", "-static", "-nostdlib",
              "-nostartfiles", "-I", USER_EXT, "-T", args.riscv_dv / "scripts" / "link.ld",
              "-Wl,--no-warn-rwx-segments",
              # Spike dumps the memory between these two symbols: the whole program, .text to the stack
              f"-Wl,--defsym=begin_signature=0x{MEM_BASE:x},--defsym=end_signature=_end",
              f"{base}.S", "-o", f"{base}.elf"])
        sym = cosim.make_image(args.prefix, base, ("tohost", "_end"))
        tohost = sym["tohost"]
        image = [int(word, 16) for word in Path(f"{base}.img").read_text().split()]
        check_variety(image[:(tohost - MEM_BASE) // 4])  # tohost is the first section after .text

        cosim.run_spike(args.spike, base, MEM_ADDR_BITS, MAX_INSNS,
                        f"+signature={base}.spike.mem", "+signature-granularity=4")
        ref = ct.cut_spike(ct.parse_file(f"{base}.spike.trace"), MEM_BASE, tohost)
        if len(ref) < MIN_INSNS:
            raise RunError(f"only {len(ref)} instructions retired, expected at least {MIN_INSNS}")
        ref_mem = cosim.read_signature(Path(f"{base}.spike.mem"), (sym["_end"] - MEM_BASE) // 4, "Spike")
        if ref_mem == image + [0] * (len(ref_mem) - len(image)):
            raise RunError("the program changed nothing in memory, nothing to compare")

        dut_mem = Path(f"{base}.dut.mem")
        cosim.run_dut(args.sim, base, tohost, cosim.max_cycles(len(ref)), *dump_memory(dut_mem, sym))
        dut = ct.parse_file(f"{base}.dut.trace")
        at = ct.first_mismatch(dut, ref)
        # Stopped before tohost, so there is no dump: the trace mismatch is the finding
        stopped = at is not None and not dut_mem.exists()
        diffs = None if stopped else compare_memory(dut_mem, ref_mem, sym)
    except (RunError, ct.TraceError, OSError, ValueError) as e:
        return Result(seed, error=str(e))
    return Result(seed, len(ref), count_situations(ref, image), at, diffs,
                  (dut, ref) if at is not None or diffs else None, sym)


# ------------------------------------------------------------------ Mutants
def run_mutants(args, results):
    """Run every mutant on the programs until one shows a mismatch, in the trace or in memory."""
    import cosim_mutants

    refs = {}
    for r in results:
        base = WORK / f"seed_{r.seed}" / "test"
        ref = ct.cut_spike(ct.parse_file(f"{base}.spike.trace"), MEM_BASE, r.sym["tohost"])
        mem = cosim.read_signature(Path(f"{base}.spike.mem"), (r.sym["_end"] - MEM_BASE) // 4, "Spike")
        refs[r.seed] = ref, mem

    def find(sim, work):
        trace, dut_mem = work / "dut.trace", work / "dut.mem"
        for r in results:
            ref, ref_mem = refs[r.seed]
            dut_mem.unlink(missing_ok=True)
            cosim.run_dut(sim, WORK / f"seed_{r.seed}" / "test", r.sym["tohost"], cosim.max_cycles(len(ref)),
                          *dump_memory(dut_mem, r.sym), trace=trace)
            try:
                dut = ct.parse_file(trace)
            except ct.TraceError:
                dut = []  # nothing retired
            at = ct.first_mismatch(dut, ref)
            if at is not None:
                return f"seed {r.seed}, instruction {at}"
            diffs = compare_memory(dut_mem, ref_mem, r.sym)
            if diffs:
                return f"seed {r.seed}, memory 0x{diffs[0][0]:08x}"
        return None

    return cosim_mutants.run("random", f"{len(results)} random programs", find, WORK / "mutants",
                             MEM_ADDR_BITS, args.jobs, args.sim.name)


# ------------------------------------------------------------------ Main
def seed_arg(text):
    seed = int(text)
    if not 0 < seed < 2**31:  # Verilator picks a random seed for 0
        raise argparse.ArgumentTypeError("a seed must be between 1 and 2147483647")
    return seed


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("seeds", nargs="*", type=seed_arg, help="run these seeds (default: 1 to 8)")
    ap.add_argument("--new", type=int, default=0, metavar="N", help="run N new random seeds instead")
    ap.add_argument("--mutants", action="store_true", help="also run the mutants on these programs")
    ap.add_argument("--riscv-dv", type=Path, required=True, help="riscv-dv checkout")
    ap.add_argument("--uvm", type=Path, required=True, help="uvm-verilator checkout")
    ap.add_argument("--verilator", type=Path, required=True, help=f"Verilator at commit {VERILATOR_REV}")
    ap.add_argument("--spike", default="spike")
    ap.add_argument("--prefix", default="riscv32-unknown-elf", help="toolchain prefix")
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 1)
    ap.add_argument("--sva", action="store_true", help="simulate with Verilator, the assertions in dv/sva and the coverage in dv/cov")
    args = ap.parse_args()
    args.sim = WORK / ("tb_firmware.sva" if args.sva else "tb_firmware.vvp")
    if args.seeds and args.new:
        ap.error("give seeds or --new, not both")
    if args.new < 0:
        ap.error("--new needs a positive number")
    args.riscv_dv, args.uvm = args.riscv_dv.resolve(), args.uvm.resolve()
    seeds = random.sample(range(1, 2**31), args.new) if args.new else list(dict.fromkeys(args.seeds or DEFAULT_SEEDS))

    WORK.mkdir(parents=True, exist_ok=True)
    try:
        args.program_key = build_generator(args)
        cosim.build_tb(args.sim, MEM_ADDR_BITS)
    except RunError as e:
        sys.exit(str(e))

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        results = list(pool.map(lambda seed: run_seed(args, seed), seeds))

    print(f"{'seed':<12}{'insns':>7}" + "".join(f"{s:>12}" for s in SITUATIONS) + "  trace     memory")
    for r in results:
        if r.error:
            print(f"{r.seed:<12}ERROR: {r.error}")
        else:
            print(f"{r.seed:<12}{r.insns:>7}" + "".join(f"{r.counts[s]:>12}" for s in SITUATIONS)
                  + ("  match     " if r.mismatch_at is None else "  MISMATCH  ")
                  + ("none (stopped early)" if r.mem_diffs is None else "MISMATCH" if r.mem_diffs else "match"))

    failed = [r for r in results if not r.ok]
    for r in [r for r in failed if r.detail][:SHOW]:
        print(f"\n--- seed {r.seed}")
        dis = ct.load_disassembly(WORK / f"seed_{r.seed}" / "test.lst")
        if r.mismatch_at is not None:
            ct.report(r.mismatch_at, *r.detail, dis)
        if r.mem_diffs:
            report_memory(r.mem_diffs, r.detail[1], dis)

    total = {s: sum(r.counts[s] for r in results if r.counts) for s in SITUATIONS}
    print(f"\n{len(results) - len(failed)}/{len(results)} programs match, {sum(r.insns for r in results)} instructions, "
          + ", ".join(f"{n} {s}" for s, n in total.items()) + f". Files: {WORK.relative_to(ROOT)}/seed_*/")
    ok = not failed
    if failed:
        print("rerun the failing seeds: make random SEEDS=\"" + " ".join(str(r.seed) for r in failed) + "\"")
    missing = [s for s, n in total.items() if n == 0]
    if missing:
        ok = False
        print(f"the programs contain no {', '.join(missing)}: the regression does not test what it should")

    if args.sva and ok:
        cosim.merge_coverage("random", [WORK / f"seed_{r.seed}" / "test" for r in results])

    if args.mutants:
        if ok:
            ok = run_mutants(args, results)
        else:
            print("mutants not run: the unmutated design must match first")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
