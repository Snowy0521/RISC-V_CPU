#!/usr/bin/env python3
"""Compare the core's retirement trace with Spike's commit log, instruction by instruction.

  DUT    tb_firmware.v +trace         0x80000050 (0x02112623) mem 0x8000fffc 0x8000000c
  Spike  --log-commits        core   0: 3 0x80000050 (0x02112623) mem 0x8000fffc 0x8000000c

Every retired instruction must match in PC, encoding, rd and its value, memory address and
store data. Values are compared as numbers; the access width is part of the encoding.

Two parts of the Spike log have no counterpart in the DUT trace and are cut off:
  - the boot ROM, which runs before the first instruction at --start;
  - everything after the first non-zero store to tohost: Spike polls tohost only every few
    thousand instructions and spins in the halt loop until then.
The DUT stops at that store, so after the cut both traces must have the same length.

Exit code: 0 only if the traces match and the program passed (tohost = 1); 1 for a mismatch
or a failed program; 2 when a trace cannot be used (empty, unknown line, no tohost store).

Usage: compare_trace.py dut.trace spike.trace --tohost 80000180 [--lst firmware.elf.lst]
"""

import argparse
import re
import sys
from typing import NamedTuple, Optional

LINE = re.compile(
    r"(?:core\s+\d+: \d )?"                                         # Spike only: hart, privilege
    r"0x(?P<pc>[0-9a-f]+) \(0x(?P<insn>[0-9a-f]+)\)"
    r"(?:\s+x(?P<rd>\d+)\s+0x(?P<rd_val>[0-9a-f]+))?"               # register write
    r"(?:\s+mem 0x(?P<addr>[0-9a-f]+)(?: 0x(?P<data>[0-9a-f]+))?)?"  # load: address; store: + data
    r"\s*"
)

CONTEXT = 5  # matching instructions shown before the first mismatch


class TraceError(Exception):
    """The trace cannot be compared at all."""


class Retired(NamedTuple):
    pc: int
    insn: int
    rd: Optional[int]
    rd_val: Optional[int]
    addr: Optional[int]
    data: Optional[int]


def parse_line(line):
    m = LINE.fullmatch(line)
    if not m:
        return None
    return Retired(**{name: None if text is None else int(text, 10 if name == "rd" else 16)
                      for name, text in m.groupdict().items()})


def parse_file(path):
    records = []
    with open(path) as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            # Other output (PASS/FAIL, simulator messages) is not trace. A line that looks like
            # trace but does not parse is an error: skipping it would hide an instruction.
            if not line.startswith(("0x", "core")):
                continue
            record = parse_line(line)
            if record is None:
                raise TraceError(f"{path}:{n}: cannot parse trace line: {line!r}")
            records.append(record)
    if not records:
        raise TraceError(f"{path}: no trace lines, nothing to compare")
    return records


def is_halt(r, tohost):
    return r.addr == tohost and bool(r.data)  # data is None for a load


def cut_spike(records, start, tohost):
    """Keep the instructions from the first one at `start` up to and including the halt store."""
    first = next((i for i, r in enumerate(records) if r.pc == start), None)
    if first is None:
        raise TraceError(f"Spike never reached the start address 0x{start:08x}")
    last = next((i for i in range(first, len(records)) if is_halt(records[i], tohost)), None)
    if last is None:
        raise TraceError(f"Spike never wrote tohost (0x{tohost:08x}): the program does not halt")
    return records[first:last + 1]


def first_mismatch(dut, ref):
    """Index of the first difference, len(shorter) if one trace is a prefix, or None if equal."""
    for i, (d, r) in enumerate(zip(dut, ref)):
        if d != r:
            return i
    return None if len(dut) == len(ref) else min(len(dut), len(ref))


def load_disassembly(path):
    """PC -> 'mnemonic operands' from an objdump listing."""
    insns = {}
    with open(path) as f:
        for line in f:
            m = re.match(r"\s*([0-9a-f]+):\t[0-9a-f]+\s+\t(.+)", line)
            if m:
                insns[int(m[1], 16)] = m[2].strip().replace("\t", " ")
    return insns


def show(r, dis):
    text = f"0x{r.pc:08x} (0x{r.insn:08x})"
    if r.rd is not None:
        text += f" x{r.rd}=0x{r.rd_val:08x}"
    if r.addr is not None:
        text += f" mem[0x{r.addr:08x}]"
    if r.data is not None:
        text += f"=0x{r.data:x}"
    return f"{text:<64}{dis.get(r.pc, '')}".rstrip()


def report(i, dut, ref, dis):
    print(f"MISMATCH at instruction {i} (counting from 0)")
    for j in range(max(0, i - CONTEXT), i):
        print(f"  same   {show(ref[j], dis)}")
    print(f"  Spike  {show(ref[i], dis) if i < len(ref) else '(trace ended)'}")
    print(f"  DUT    {show(dut[i], dis) if i < len(dut) else '(trace ended)'}")
    if i < len(dut) and i < len(ref):
        fields = [f for f in Retired._fields if getattr(dut[i], f) != getattr(ref[i], f)]
        print(f"  differs in: {', '.join(fields)}")
    elif i == len(dut):
        print(f"  DUT stopped {len(ref) - i} instruction(s) early: timeout or fatal error in tb_firmware?")
    else:
        print("  DUT kept running after the tohost store")


def main():
    hex_int = lambda s: int(s, 16)  # noqa: E731
    ap = argparse.ArgumentParser(description="Compare the DUT retirement trace with a Spike commit log.")
    ap.add_argument("dut")
    ap.add_argument("spike")
    ap.add_argument("--tohost", type=hex_int, required=True, help="address of the tohost symbol (hex)")
    ap.add_argument("--start", type=hex_int, default=0x80000000, help="first PC to compare (hex)")
    ap.add_argument("--lst", help="objdump listing, adds the disassembly to a mismatch report")
    args = ap.parse_args()

    try:
        dut = parse_file(args.dut)
        ref = cut_spike(parse_file(args.spike), args.start, args.tohost)
        dis = load_disassembly(args.lst) if args.lst else {}
    except (TraceError, OSError) as e:
        print(f"ERROR: {e}")
        return 2

    i = first_mismatch(dut, ref)
    if i is not None:
        report(i, dut, ref, dis)
        return 1

    # Identical traces only prove that the core agrees with Spike, not that the program passed
    tohost = ref[-1].data
    if tohost != 1:
        print(f"FAIL: {len(ref)} instructions match Spike, but the program itself failed: "
              f"tohost = 0x{tohost:x}, test {tohost >> 1}")
        return 1
    print(f"MATCH: {len(ref)} instructions, program passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
