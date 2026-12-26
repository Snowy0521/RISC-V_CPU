# RISC-V 5-Stage Pipelined Core

A 5-stage pipelined RV32I core in Verilog, written from scratch, and its verification environment. [Spike](https://github.com/riscv-software-src/riscv-isa-sim) is the reference model: every retired instruction is compared.

![5-stage pipelined core](docs/schematics/cpu.svg)

- Forwarding from EX/MEM and MEM/WB, including store data; one-cycle stall on load-use
- Jumps resolved in EX, branches in MEM; wrong-path instructions flushed
- Runs C and assembly programs compiled with the RISC-V GNU toolchain

## Results

| Check | Result |
|---|---|
| Directed tests, full core | 76 of 76 checks pass |
| [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test), RV32I | 61 of 61 tests match Spike |
| Random programs ([riscv-dv](https://github.com/chipsalliance/riscv-dv), UVM) | 64 of 64 programs match Spike (trace and final memory), about 165,000 instructions |

**Mutation testing** measures how good the tests are: 39 bugs are injected into the RTL, one at a time.

| Tests | Injected bugs caught |
|---|---|
| Directed (`make mutate`) | 38 of 39 |
| riscv-arch-test (`make arch-mutants`) | 32 of 39 |
| Random programs (`make random-mutants`) | 37 of 39 |

The one bug that no test catches does not change the behavior of the core (equivalent mutant). riscv-arch-test misses pipeline hazards such as a missing load-use stall; the directed and random tests cover them.

riscv-dv never placed a jump or a store directly behind a taken branch. The [jump](dv/random/user_extension/branch_then_jump_stream.sv) competes with the branch for the PC; the [store](dv/random/user_extension/branch_then_store_stream.sv) must be flushed before it writes memory. I added an instruction stream for each case.

## Run

`make test` and `make mutate` need `iverilog` and Python 3. For the others, see [docs/setup.md](docs/setup.md).

```bash
make test          # directed tests
make mutate        # do the directed tests catch the injected bugs?
make compare       # C firmware on the core and on Spike
make arch-test     # riscv-arch-test on the core and on Spike
make random        # random programs on the core and on Spike; NEW=20 for 20 new seeds
make check         # everything, before a commit
```

`make help` lists all targets.

## Layout

| Path | Contents |
|---|---|
| [`rtl/`](rtl/) | The core |
| [`dv/`](dv/) | Verification: testbenches, Spike comparison, riscv-arch-test, random and mutation testing |
| [`sw/`](sw/) | Firmware |
| [`docs/`](docs/) | Setup, schematics, reference |

## Limitations

- No traps, CSRs, interrupts, `ECALL`/`EBREAK` or misaligned loads and stores
- Illegal instructions are not detected by the core; the testbench rejects them

## Next

- Functional coverage
- Assertions (SVA) for the pipeline control logic

## License

[MIT](LICENSE)
