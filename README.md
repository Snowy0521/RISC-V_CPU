# RISC-V 5-Stage Pipelined Core

A 5-stage pipelined RV32I core in Verilog, written from scratch, and its verification environment. [Spike](https://github.com/riscv-software-src/riscv-isa-sim) is the reference model: every retired instruction is compared.

![5-stage pipelined core](docs/schematics/cpu.svg)

- Forwarding from EX/MEM and MEM/WB, including store data; one-cycle stall on load-use
- Jumps resolved in EX, branches in MEM; wrong-path instructions flushed
- Runs C and assembly programs compiled with the RISC-V GNU toolchain

## Results

| Check | Result |
|---|---|
| Directed tests, full core | 104 of 104 checks pass |
| [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test), RV32I | 61 of 61 tests match Spike |
| Random programs ([riscv-dv](https://github.com/chipsalliance/riscv-dv), UVM) | 64 of 64 programs match Spike (trace and final memory), about 190,000 instructions |

**Mutation testing** measures how good the tests are: 59 bugs are injected into the RTL, one at a time.

| Tests | Injected bugs caught |
|---|---|
| Directed (`make mutate`) | 58 of 59 |
| riscv-arch-test (`make arch-mutants`) | 40 of 59 |
| Random programs (`make random-mutants`) | 56 of 59 |

The one bug that no test catches does not change the behavior of the core (equivalent mutant). riscv-arch-test misses pipeline hazards such as a missing load-use stall. The directed and random tests catch all of these.

riscv-dv never placed a jump, a store or a load-use pair directly behind a taken branch, and never used a loaded value as an address or jump target. I added three instruction streams: a [jump behind a branch](dv/random/user_extension/branch_then_jump_stream.sv), where both compete for the PC; a [memory access behind a branch or jump](dv/random/user_extension/redirect_then_mem_stream.sv), where a store must be flushed before it writes memory and a flush must win over a load-use stall; and a [loaded pointer, jump target or branch operand](dv/random/user_extension/loaded_value_stream.sv) used 0 to 2 instructions after the load.

## Run

`make test` and `make mutate` need `iverilog` and Python 3. For the others, see [docs/setup.md](docs/setup.md).

```bash
make test          # directed tests
make mutate        # do the directed tests catch the injected bugs?
make compare       # C firmware on the core and on Spike
make arch-test     # riscv-arch-test on the core and on Spike
make random        # random programs on the core and on Spike; NEW=20 for 20 new seeds
make sva           # the same tests on Verilator, with SystemVerilog assertions
make cov           # make sva, then functional coverage: which pipeline situations did the tests create?
make check         # everything, before a commit
```

`make help` lists all targets.

## Layout

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | The core |
| [`dv/`](dv/) | Verification: testbenches, Spike comparison, riscv-arch-test, random and mutation testing, assertions, functional coverage |
| [`sw/`](sw/) | Firmware |
| [`docs/`](docs/) | Setup, schematics, reference |

## Limitations

- No traps, CSRs, interrupts, `ECALL`/`EBREAK` or misaligned loads and stores
- Illegal instructions are not detected by the core; the testbench rejects them

## Next

- More [functional coverage](dv/cov/cpu_cov.sv); so far every instruction, stalls, jumps and taken branches in the same cycle, forwarding sources, what each branch compares, and register dependencies (who reads, what wrote it, how far apart)
- More [assertions](dv/sva/cpu_sva.sv) for the pipeline control logic; so far on stores, the load-use stall, taken branches, jumps and x0

## License

[MIT](LICENSE)
