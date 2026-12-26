# Setup

| For | Needed |
|---|---|
| `make test`, `mutate` | `iverilog`, Python 3 |
| `make run-fw` | also `riscv32-unknown-elf-gcc` (or `riscv64-unknown-elf-gcc`) |
| `make sim` | also `verilator`; `gtkwave` to view the waveform |
| `make compare` | also [Spike](https://github.com/riscv-software-src/riscv-isa-sim), on `PATH` or in `~/tools/riscv/spike/bin/`, else `SPIKE=/path/to/spike` |
| `make arch-test`, `arch-mutants` | also the riscv-arch-test checkout below |
| `make random`, `random-mutants` | also `z3` 4.15.5 and the riscv-dv tools below |
| `make sva`, `sva-mutants`, `cov` | all of the above, with Verilator 5 on `PATH` (tested with 5.053) |

The versions below are the ones the results in the README are for.

## riscv-arch-test

```bash
git clone -b old-framework-3.x https://github.com/riscv-non-isa/riscv-arch-test.git ~/tools/src/arch-test-3x
git -C ~/tools/src/arch-test-3x checkout 9bceaf5
```

For another location, pass `ARCH_TEST=`.

## riscv-dv

```bash
git clone https://github.com/chipsalliance/riscv-dv.git ~/tools/src/riscv-dv
git -C ~/tools/src/riscv-dv checkout 29bc7a3
git clone https://github.com/antmicro/uvm-verilator ~/tools/src/uvm-verilator
git -C ~/tools/src/uvm-verilator checkout 578a467
git clone https://github.com/antmicro/verilator ~/tools/src/verilator-riscv-dv
cd ~/tools/src/verilator-riscv-dv && git checkout ae4ea92
autoconf && ./configure --prefix=$HOME/tools/riscv/verilator-dv && make -j8 && make install
```

For other locations, pass `RISCV_DV=`, `UVM=` and `RISCV_DV_VERILATOR=`.

This Verilator commit is the one riscv-dv's CI uses, and the script accepts no other: 5.053 builds the generator too, but ignores some constraints without a message. The script also stops if the riscv-dv files it uses differ from commit `29bc7a3`.

`z3` solves the constraints. Another version works, but may give other programs for the same seeds.
