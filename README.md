# RISC-V 5-Stage Pipelined Core

A from-scratch 5-stage pipelined RISC-V core in Verilog (RV32I without traps or CSRs, see [Known Limitations](#known-limitations)) and its verification environment. It passes the RV32I tests of the RISC-V architectural test suite (39 of 39), with [Spike](https://github.com/riscv-software-src/riscv-isa-sim) as the reference model. The core runs C/assembly firmware compiled with the RISC-V GNU toolchain; it is simulated with Icarus Verilog and Verilator.

## Overview

- **Microarchitecture**: classic 5-stage pipeline (IF → ID → EX → MEM → WB)
  - EX/MEM and MEM/WB data forwarding, including store data
  - Load-use hazard detection with a one-cycle stall
  - Jumps (`JAL`/`JALR`) resolved in EX, branches resolved in MEM, wrong-path instructions flushed
  - Register file with same-cycle write-through (WB → ID)
- **Verification**:
  - self-checking directed testbenches (module level and full core) with hazard event logging and CPI counters
  - every retired instruction compared with Spike, for C firmware and for riscv-arch-test
  - mutation testing: injected RTL bugs show what each of these checks can and cannot catch
- **Firmware flow**: C/assembly → ELF → `$readmemh` memory image → Icarus (PASS/FAIL, trace) or Verilator (waveform)

## Repository Layout

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Design: `cpu.v` (pipeline), `alu.v`, `register_file.v`, `memory.v` |
| [`dv/tb/`](dv/tb/) | Directed self-checking testbenches (Icarus Verilog) |
| [`dv/verilator/`](dv/verilator/) | C++ harness that runs firmware on the Verilator model |
| [`dv/compare/`](dv/compare/) | Compares the core's retirement trace with Spike's commit log |
| [`dv/arch_test/`](dv/arch_test/) | Runs riscv-arch-test on the core and on Spike: target macros, linker script, runner |
| [`dv/mutation/`](dv/mutation/) | Mutation testing: mutant list and runner |
| [`sw/`](sw/) | Firmware: startup code, `main.c`, linker script |
| [`docs/`](docs/) | Schematics, diagrams, reference notes |

## Documentation

- [`docs/schematics/`](docs/schematics/): block-level schematic of every module in `rtl/`
- [`docs/images/`](docs/images/): simulation flow, store data forwarding
- [`docs/reference/`](docs/reference/): Patterson & Hennessy, *Computer Organization and Design* (RISC-V Edition), which the design follows

![5-stage pipelined core](docs/schematics/cpu.svg)

## Getting Started

### Prerequisites

- `iverilog`, `verilator`
- `riscv32-unknown-elf-gcc` (preferred) or `riscv64-unknown-elf-gcc`
- `gtkwave` (optional, for waveform viewing)
- [Spike](https://github.com/riscv-software-src/riscv-isa-sim), for `make spike`, `compare` and `arch-test`. Found on `PATH` or in `~/tools/riscv/spike/bin/`; otherwise pass `SPIKE=/path/to/spike`
- riscv-arch-test, framework 3.x, for `make arch-test`. It is not part of this repository:

  ```bash
  git clone -b old-framework-3.x https://github.com/riscv-non-isa/riscv-arch-test.git ~/tools/src/arch-test-3x
  git -C ~/tools/src/arch-test-3x checkout 9bceaf5   # the version these results are for
  ```

  For another location, pass `ARCH_TEST=/path/to/checkout`

`make test` and `make mutate` need only `iverilog` and Python 3.

### Run

```bash
make test                               # all directed testbenches
make test-cpu PLUSARGS="+events"        # full core, with a forward / stall / flush log
make mutate                             # mutation testing: do the tests catch injected RTL bugs?
make run-fw                             # run sw/ self-checking firmware on Icarus until it writes tohost: PASS/FAIL
make spike                              # same firmware ELF on Spike, the reference model: PASS/FAIL
make compare                            # run it on both and compare every retired instruction
make arch-test                          # riscv-arch-test RV32I on both: compare trace and signature
make check                              # all of the above plus the Verilator build: run before every commit
make sim                                # same firmware on the Verilator model -> build/sim.vcd (waveform only, no PASS/FAIL)
make wave                               # open the waveform in GTKWave
```

All outputs go to `build/`. See `make help` for the full list of targets.

### Run in Questa

Not re-checked with the current version; the results below are from Icarus.

```bash
vlib work
vlog -sv rtl/alu.v rtl/memory.v rtl/register_file.v rtl/cpu.v dv/tb/tb_cpu.v
vsim -c tb_cpu -do "run -all; quit -f"
```

## Verification (Current State)

| Check | Result |
|---|---|
| `make test`, full core | 76 of 76 checks pass |
| `make arch-test` | 39 of 39 tests match Spike (83,976 instructions, 12,628 signature words) |
| `make mutate` | 37 of 39 injected bugs caught by the check written for them; the other 2 are equivalent mutants |

### Directed Tests

The testbenches in `dv/tb/` are directed and self-checking. The full-core testbench builds its program with instruction encoder functions, runs it until a halt jump retires, and checks register and memory state against expected values. Coverage includes:

- ALU and ALU-immediate operations, `LUI` and `AUIPC`, including 12-bit immediate sign extension at 2047 / -2048 and signed vs unsigned compares
- Word, byte and halfword loads and stores: sign vs zero extension, every byte offset, and partial stores that must leave the other bytes of the word unchanged
- Branch taken/not-taken, `JAL` and `JALR` (including clearing bit 0 of the `JALR` target), with checks that the instructions after a taken branch/jump are not executed and that every retired PC is 4-byte aligned
- Pipeline hazards: EX/MEM forwarding (including `JALR`'s `rs1`), MEM/WB forwarding, load-use stalling, store-data forwarding, branch/jump flush, a taken branch overriding a wrong-path `JALR`
- `x0`: writes are discarded and never forwarded
- Register file write-through (module testbench)

Every testbench exits with a non-zero status on any failed check, so `make test` can serve as a pass/fail gate.

### Comparison with Spike

Spike is an independent implementation of the ISA, so the expected results do not come from this design. The same ELF runs on both, linked at `0x80000000`, where Spike has its RAM.

- **Trace** (`make compare`, `make arch-test`): PC, encoding, register write, memory address and store data of every retired instruction must match. The first mismatch is printed with its disassembly.
- **Signature** (`make arch-test`): each architectural test stores its results in a memory region, which is compared at the end of the run. This covers what the trace cannot: the trace shows the value a store *should* write, the signature what is really in memory.
- An empty, missing or incomplete trace or signature is an error, never a match.

riscv-arch-test checks each instruction, not the pipeline. Running the 39 mutants against it shows the difference: it catches 32, two of them (`sb`/`sh` writing the wrong bytes) only through the signature. Among the 7 it misses is "never stall on load-use", because no test uses a loaded value in the next instruction. Two of the 7 are equivalent mutants and one only costs cycles; the directed tests catch all but the two equivalent ones.

### Mutation Testing

The tests themselves are checked by **mutation testing** (`make mutate`). Each mutant in [`dv/mutation/mutants.py`](dv/mutation/mutants.py) injects one RTL bug (for example: drop register file write-through, let a wrong-path jump override a branch, forward `x0`, never stall on load-use). The runner checks that `make test` fails **and** that the failure comes from the check written for that bug, so a bug caught only by accident is reported. Mutants the current tests cannot catch are listed with the reason (equivalent mutant, or a known gap with the plan to close it), and `make mutate` fails if any mutant stops matching its expectation.

Not done yet: constrained-random programs and functional coverage, so hazard combinations are covered only where a directed test creates them.

### Bugs Found in Design Review (Fixed)

A later review of the pipelined core with a verification mindset found two bugs that the original directed tests passed over, because they never checked the affected state:

- **Taken branch did not squash the instruction behind it.** Branches resolve in MEM, but the flush only cleared IF/ID and ID/EX, so the instruction in EX still retired (including stores). A wrong-path `JAL`/`JALR` in EX could also override the older branch's PC redirect. Fixed by turning EX/MEM into a bubble on a taken branch and giving the MEM-stage branch priority in PC selection. The original test had the skipped instruction (`x14`) in its program but never checked it.
- **Store data was not forwarded.** `sw` wrote the un-forwarded `rs2`, so a store right after the instruction producing its data stored a stale value. The original store test placed the producer far away from the store.

Both are now covered in `dv/tb/tb_cpu.v` (Test 7 `x14`, Test 11).

### Known Limitations

The design implements the RV32I integer instructions without any trap support:

- **Not implemented**: misaligned loads/stores (e.g. `lw` at an address that is not a multiple of 4; no trap, the result is undefined), `ECALL`/`EBREAK`, CSRs, exceptions and interrupts. The riscv-arch-test tests that need a trap handler are therefore not run: the privileged ones and all misaligned ones except `misalign1-jalr`, whose target is aligned once `JALR` has cleared bit 0.
- **No illegal-instruction detection**: an unknown opcode does nothing, and an unsupported encoding of a known opcode executes as the base instruction (e.g. an M-extension `mul`, funct7 = `0000001`, runs as `add`). `tb_firmware.v` therefore checks every retired instruction against the RV32I encoding tables and fails the run on any other.
- **`FENCE`** executes as a no-op, which is enough for a single in-order hart without caches.
- **Performance**: branches resolve in MEM (3-cycle penalty).

## Roadmap

- **Constrained-random regression**: riscv-dv programs with dense hazards, compared with Spike by the same trace comparison; many seeds in parallel, failing seeds kept
- **Functional coverage**: opcode/funct3/funct7 space, hazard types, branch outcomes, immediate boundary values
- **Formal verification**: SVA-based assertions for pipeline invariants (stall/flush mutual exclusivity, forwarding-mux legality, PC control-flow correctness)
- **UVM environment**: reusable agents (clock/reset, instruction loading, retirement monitor)

## License

Personal / educational project. No license specified yet.
