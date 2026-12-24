# RISC-V 5-Stage Pipelined Core

A from-scratch 5-stage pipelined RISC-V core in Verilog (integer subset of RV32I, see [Known Limitations](#known-limitations)) and its verification environment. The core runs C/assembly firmware compiled with the RISC-V GNU toolchain; it is simulated with Verilator and Icarus Verilog, and the testbenches also pass in Questa.

## Overview

- **Microarchitecture**: classic 5-stage pipeline (IF → ID → EX → MEM → WB)
  - EX/MEM and MEM/WB data forwarding, including store data
  - Load-use hazard detection with a one-cycle stall
  - Jumps (`JAL`/`JALR`) resolved in EX, branches resolved in MEM, wrong-path instructions flushed
  - Register file with same-cycle write-through (WB → ID)
- **Verification**: self-checking directed testbenches (module level and full core) with hazard event logging and CPI counters
- **Firmware flow**: C/assembly → ELF → `$readmemh` memory image → Verilator model → VCD

## Repository Layout

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | Design: `cpu.v` (pipeline), `alu.v`, `register_file.v`, `memory.v` |
| [`dv/tb/`](dv/tb/) | Directed self-checking testbenches (Icarus Verilog) |
| [`dv/verilator/`](dv/verilator/) | C++ harness that runs firmware on the Verilator model |
| [`dv/compare/`](dv/compare/) | Compares the core's retirement trace with Spike's commit log |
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

### Run

```bash
make test                               # all directed testbenches
make test-cpu PLUSARGS="+events"        # full core, with a forward / stall / flush log
make mutate                             # mutation testing: do the tests catch injected RTL bugs?
make run-fw                             # run sw/ self-checking firmware on Icarus until it writes tohost: PASS/FAIL
make spike                              # same firmware ELF on Spike, the reference model: PASS/FAIL
make compare                            # run it on both and compare every retired instruction
make sim                                # same firmware on the Verilator model -> build/sim.vcd (waveform only, no PASS/FAIL)
make wave                               # open the waveform in GTKWave
```

All outputs go to `build/`. See `make help` for the full list of targets.

### Run in Questa

```bash
vlib work
vlog -sv rtl/alu.v rtl/memory.v rtl/register_file.v rtl/cpu.v dv/tb/tb_cpu.v
vsim -c tb_cpu -do "run -all; quit -f"
```

## Verification (Current State)

Correctness is verified with **directed, self-checking Verilog testbenches** (`dv/tb/`). The full-core testbench builds its program with instruction encoder functions, runs it until a halt jump retires, and checks register and memory state against expected values. Coverage includes:

- The implemented ALU/ALU-immediate operations (`ADD`/`SUB`/`AND`/`OR`, immediate forms), including 12-bit immediate sign extension at 2047 / -2048
- Word, byte and halfword loads and stores: sign vs zero extension, every byte offset, and partial stores that must leave the other bytes of the word unchanged
- Branch taken/not-taken, `JAL` and `JALR` (including clearing bit 0 of the `JALR` target), with checks that the instructions after a taken branch/jump are not executed and that every retired PC is 4-byte aligned
- Pipeline hazards: EX/MEM forwarding (including `JALR`'s `rs1`), MEM/WB forwarding, load-use stalling, store-data forwarding, branch/jump flush, a taken branch overriding a wrong-path `JALR`
- `x0`: writes are discarded and never forwarded
- Register file write-through (module testbench)

Every testbench exits with a non-zero status on any failed check, so `make test` can serve as a pass/fail gate.

The tests themselves are checked by **mutation testing** (`make mutate`). Each mutant in [`dv/mutation/mutants.py`](dv/mutation/mutants.py) injects one RTL bug (for example: drop register file write-through, let a wrong-path jump override a branch, forward `x0`, never stall on load-use). The runner checks that `make test` fails **and** that the failure comes from the check written for that bug, so a bug caught only by accident is reported. Mutants the current tests cannot catch are listed with the reason (equivalent mutant, or a known gap with the plan to close it), and `make mutate` fails if any mutant stops matching its expectation.

This gives functional confidence but is not yet a scalable or industrial-grade verification methodology (no constrained-random stimulus, no independent reference model, no functional coverage).

### Bugs Found in Design Review (Fixed)

A later review of the pipelined core with a verification mindset found two bugs that the original directed tests passed over, because they never checked the affected state:

- **Taken branch did not squash the instruction behind it.** Branches resolve in MEM, but the flush only cleared IF/ID and ID/EX, so the instruction in EX still retired (including stores). A wrong-path `JAL`/`JALR` in EX could also override the older branch's PC redirect. Fixed by turning EX/MEM into a bubble on a taken branch and giving the MEM-stage branch priority in PC selection. The original test had the skipped instruction (`x14`) in its program but never checked it.
- **Store data was not forwarded.** `sw` wrote the un-forwarded `rs2`, so a store right after the instruction producing its data stored a stale value. The original store test placed the producer far away from the store.

Both are now covered in `dv/tb/tb_cpu.v` (Test 7 `x14`, Test 11).

### Known Limitations

The design implements an integer subset of RV32I:

- **Not implemented**: misaligned loads/stores (e.g. `lw` at an address that is not a multiple of 4; no trap, the result is undefined), `FENCE`, `ECALL`/`EBREAK`, CSRs, exceptions and interrupts. There is no illegal-instruction detection: unsupported encodings silently execute as the base instruction (e.g. an M-extension `mul`, funct7 = `0000001`, runs as `add`).
- **Performance**: branches resolve in MEM (3-cycle penalty).

## Roadmap

- **UVM verification environment**: reusable UVM agents (clock/reset, instruction loading, retirement monitor), constrained-random instruction generation, and a reference-model scoreboard for self-checking (replacing hand-computed expected values)
- **Functional coverage**: opcode/funct3/funct7 space, hazard types, branch outcomes, immediate boundary values
- **Formal verification**: SVA-based assertions for pipeline invariants (stall/flush mutual exclusivity, forwarding-mux legality, PC control-flow correctness)
- Automated regression flow with pass/fail aggregation across directed + random test suites

## License

Personal / educational project. No license specified yet.
