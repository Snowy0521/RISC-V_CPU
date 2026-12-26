# Build, simulate and test the 5-stage pipelined RV32I core.
#
# All generated files go under BUILD_DIR, and simulations run there, so VCDs land there too.
# A program image is loaded only with +firmware=<file>: the directed tests (make test) write
# their own programs and do not need the RISC-V toolchain.

BUILD_DIR = build

# Sources
RTL = rtl/cpu.v rtl/alu.v rtl/register_file.v rtl/memory.v
TB_DIR = dv/tb
VERILATOR_TOP = dv/verilator/top.cpp
FIRMWARE_SRC = sw/start.s sw/main.c
LINKER_SCRIPT = sw/link.ld

# RISC-V toolchain: prefer riscv32-unknown-elf, fall back to riscv64-unknown-elf.
# The core implements RV32I only, so pin the ISA regardless of toolchain defaults.
ifndef RISCV_PREFIX
RISCV_PREFIX := $(if $(shell command -v riscv32-unknown-elf-gcc),riscv32-unknown-elf,riscv64-unknown-elf)
endif
ARCH_FLAGS = -march=rv32i -mabi=ilp32

# Memory map for compiled programs: must match sw/link.ld and dv/tb/tb_firmware.v
# (arch-test uses a larger memory, set in dv/arch_test/)
MEM_BASE = 80000000
MEM_ADDR_BITS = 16
MEM_SIZE = $(shell echo $$((1 << $(MEM_ADDR_BITS))))

# Reference model; override with SPIKE=/path/to/spike
SPIKE ?= $(or $(shell command -v spike),$(HOME)/tools/riscv/spike/bin/spike)

# riscv-arch-test checkout, framework 3.x (branch old-framework-3.x); not part of this repo
ARCH_TEST ?= $(HOME)/tools/src/arch-test-3x

# Random program generator: riscv-dv, UVM for Verilator, and the Verilator commit that riscv-dv's CI
# uses (checked by the script; the Verilator on PATH is not used for this). Not part of this repo.
RISCV_DV ?= $(HOME)/tools/src/riscv-dv
UVM ?= $(HOME)/tools/src/uvm-verilator
RISCV_DV_VERILATOR ?= $(HOME)/tools/riscv/verilator-dv/bin/verilator

# Outputs
ELF = $(BUILD_DIR)/obj/firmware.elf
IMG = $(BUILD_DIR)/bin/firmware.img
SIM = $(BUILD_DIR)/verilator/Vcpu
WAVE = $(BUILD_DIR)/sim.vcd

# Extra vvp plusargs, e.g. `make test-cpu PLUSARGS="+events +trace +vcd"`
PLUSARGS ?=

.PHONY: all test test-alu test-regfile test-memory test-cpu mutate run-fw spike compare arch-test arch-mutants random random-mutants sva sva-mutants cov check sim wave view-asm clean help

all: test run-fw sim

# ------------------------------------------------------------------ Firmware
$(ELF): $(FIRMWARE_SRC) $(LINKER_SCRIPT) Makefile
	@mkdir -p $(dir $@)
	$(RISCV_PREFIX)-gcc $(ARCH_FLAGS) $(FIRMWARE_SRC) -nostdlib -T $(LINKER_SCRIPT) \
		-Wl,--no-warn-rwx-segments -o $@
	$(RISCV_PREFIX)-objdump -D $@ > $@.lst

# Memory image for $readmemh: one 32-bit word per line, zero-padded to the memory size
$(IMG): $(ELF)
	@mkdir -p $(dir $@)
	$(RISCV_PREFIX)-objcopy -O binary --gap-fill 0 \
		--pad-to $$((0x$(MEM_BASE) + $(MEM_SIZE))) $< $(dir $@)firmware.bin
	hexdump -v -e '1/4 "%08x" "\n"' $(dir $@)firmware.bin > $@
	@rm -f $(dir $@)firmware.bin

view-asm: $(ELF)
	@head -30 $(ELF).lst

# ------------------------------------------------- Directed testbenches (Icarus)
# $(1) = testbench name in TB_DIR, $(2) = RTL sources
define run_tb
	@mkdir -p $(BUILD_DIR)
	iverilog -g2012 -o $(BUILD_DIR)/$(1).vvp $(2) $(TB_DIR)/$(1).v
	cd $(BUILD_DIR) && vvp $(1).vvp $(PLUSARGS)
endef

test: test-alu test-regfile test-memory test-cpu

test-alu:
	$(call run_tb,tb_alu,rtl/alu.v)

test-regfile:
	$(call run_tb,tb_register_file,rtl/register_file.v)

test-memory:
	$(call run_tb,tb_memory,rtl/memory.v)

test-cpu:
	$(call run_tb,tb_cpu,$(RTL))

# Mutation testing: each mutant in dv/mutation/mutants.py must be killed by its intended
# check (or survive, if listed as an expected survivor). MUTANTS="m1_no_writethrough ..." runs a subset.
mutate:
	python3 dv/mutation/run_mutants.py $(MUTANTS)

# --------------------------------------------------------- Firmware on Icarus
# Run the compiled program (sw/) until it writes tohost; PLUSARGS="+vcd +max_cycles=N" optional.
# The tohost address comes from the ELF, so the linker is free to move it.
run-fw: $(IMG)
	@mkdir -p $(BUILD_DIR)
	iverilog -g2012 -o $(BUILD_DIR)/tb_firmware.vvp $(RTL) $(TB_DIR)/tb_firmware.v
	cd $(BUILD_DIR) && vvp tb_firmware.vvp +firmware=bin/firmware.img \
		+tohost=$$($(RISCV_PREFIX)-nm obj/firmware.elf | awk '$$3 == "tohost" {print $$1}') $(PLUSARGS)

# Same ELF on Spike with the same memory. Spike exits with tohost >> 1: 0 = pass, n = test n failed.
# The timeout covers a program that never writes tohost.
spike: $(ELF)
	@timeout 20 $(SPIKE) --isa=rv32i -m0x$(MEM_BASE):$(MEM_SIZE) $(ELF); rc=$$?; \
	if [ $$rc -eq 0 ]; then echo "PASS (Spike): $(ELF)"; \
	else echo "FAIL (Spike): $(ELF), exit code $$rc"; exit 1; fi

# Run the ELF on both and compare every retired instruction. The simulators' own exit codes are
# ignored: a run that stops early or never halts shows up as a mismatch or error in the comparison.
compare: $(IMG)
	@mkdir -p $(BUILD_DIR)
	iverilog -g2012 -o $(BUILD_DIR)/tb_firmware.vvp $(RTL) $(TB_DIR)/tb_firmware.v
	@tohost=$$($(RISCV_PREFIX)-nm $(ELF) | awk '$$3 == "tohost" {print $$1}'); \
	(cd $(BUILD_DIR) && vvp tb_firmware.vvp +firmware=bin/firmware.img +tohost=$$tohost +trace $(PLUSARGS)) \
		> $(BUILD_DIR)/dut.trace 2>&1; \
	timeout 20 $(SPIKE) --isa=rv32i -m0x$(MEM_BASE):$(MEM_SIZE) --instructions=100000 --log-commits $(ELF) \
		> $(BUILD_DIR)/spike.trace 2>&1; \
	python3 dv/compare/compare_trace.py $(BUILD_DIR)/dut.trace $(BUILD_DIR)/spike.trace \
		--tohost $$tohost --start $(MEM_BASE) --lst $(ELF).lst

# RISC-V architectural tests (RV32I): compile each test, run it on the core and on Spike, compare
# the trace and the signature. TESTS="add-01 sb-align-01" runs a subset.
arch-test:
	python3 dv/arch_test/run_arch_test.py --suite $(ARCH_TEST) --spike $(SPIKE) --prefix $(RISCV_PREFIX) $(TESTS)

# Which mutants would riscv-arch-test have found? About a minute, so not part of `make check`.
arch-mutants:
	python3 dv/arch_test/run_arch_test.py --suite $(ARCH_TEST) --spike $(SPIKE) --prefix $(RISCV_PREFIX) --mutants

# Random programs from riscv-dv on the core and on Spike. Fixed seeds by default; NEW=20 runs 20 new
# seeds, SEEDS="3 17" runs these (a failing run prints its seeds).
SVA_FLAG = $(if $(filter sva sva-mutants,$@),--sva)
RUN_RANDOM = python3 dv/random/run_random.py --riscv-dv $(RISCV_DV) --uvm $(UVM) \
	--verilator $(RISCV_DV_VERILATOR) --spike $(SPIKE) --prefix $(RISCV_PREFIX) $(if $(NEW),--new $(NEW)) $(SVA_FLAG) $(SEEDS)

random:
	$(RUN_RANDOM)

# Which mutants would the random programs have found?
random-mutants:
	$(RUN_RANDOM) --mutants

# The directed tests, riscv-arch-test and the random programs again, on Verilator with the assertions in
# dv/sva/ (Icarus has no concurrent assertions). A failing assertion stops the run and fails the target.
# Also collects the functional coverage of dv/cov/ in build/cov/, see `make cov`.
sva:
	@mkdir -p $(BUILD_DIR)/cov
	verilator --binary --timing --assert --coverage-user -Wno-fatal -Wno-TIMESCALEMOD -j 0 --top-module tb_cpu \
		-Mdir $(BUILD_DIR)/tb_cpu.sva.obj -o $(abspath $(BUILD_DIR))/tb_cpu.sva $(RTL) $(TB_DIR)/tb_cpu.v \
		dv/sva/cpu_sva.sv dv/cov/cpu_cov.sv
	cd $(BUILD_DIR) && ./tb_cpu.sva +verilator+coverage+file+cov/tb_cpu.dat
	python3 dv/arch_test/run_arch_test.py --suite $(ARCH_TEST) --spike $(SPIKE) --prefix $(RISCV_PREFIX) --sva
	$(RUN_RANDOM)

# Functional coverage: how often did each suite create the situations in dv/cov/cpu_cov.sv?
# Fails if a suite misses one that it should have, see MISSES in dv/cov/report.py.
cov: sva
	python3 dv/cov/report.py

# Do the assertions catch the mutants they were written for?
sva-mutants:
	$(RUN_RANDOM) --mutants

# Everything, before a commit. Needs Spike, the arch-test checkout and the riscv-dv tools.
# cov (which runs sva) is not a prerequisite because it writes to the same directories as arch-test and random.
check: all mutate compare arch-test random
	$(MAKE) cov
	@echo "make check: all passed"

# ------------------------------------------------------- Firmware on Verilator
$(SIM): $(RTL) $(VERILATOR_TOP) Makefile
	@mkdir -p $(BUILD_DIR)
	verilator -Wall --cc --exe --trace --trace-structs -O2 --top-module cpu \
		-GRESET_PC="32'h$(MEM_BASE)" -GMEM_ADDR_BITS=$(MEM_ADDR_BITS) \
		--Mdir $(BUILD_DIR)/verilator $(VERILATOR_TOP) $(RTL)
	$(MAKE) -C $(BUILD_DIR)/verilator -f Vcpu.mk

$(WAVE): $(SIM) $(IMG)
	cd $(BUILD_DIR) && verilator/Vcpu +firmware=bin/firmware.img

sim: $(WAVE)

wave: $(WAVE)
	gtkwave $(WAVE)

# ------------------------------------------------------------------- Utility
clean:
	rm -rf $(BUILD_DIR)

help:
	@echo "make check          run before every commit: all + mutate + compare + arch-test + random + cov"
	@echo "make test           all directed testbenches (Icarus)"
	@echo "make test-cpu       full-core testbench; PLUSARGS=\"+events +trace +vcd\" for hazard log / trace / waveform"
	@echo "make test-alu | test-regfile | test-memory"
	@echo "make mutate         mutation testing: check that the tests catch each bug in dv/mutation/mutants.py"
	@echo "make run-fw         build firmware (sw/) and run it on Icarus until it writes tohost: PASS/FAIL"
	@echo "make spike          run the same firmware ELF on Spike, the reference model: PASS/FAIL"
	@echo "make compare        run the firmware on the core and on Spike, compare every retired instruction"
	@echo "make arch-test      riscv-arch-test RV32I on the core and on Spike: compare trace and signature; TESTS=\"add-01\" for a subset"
	@echo "make arch-mutants   the same tests on every mutant: which bugs does riscv-arch-test find?"
	@echo "make random         random riscv-dv programs on the core and on Spike, compare trace and final memory; NEW=20 for new seeds, SEEDS=\"3 17\" to rerun"
	@echo "make random-mutants the same programs on every mutant: which bugs does the random regression find?"
	@echo "make sva            directed, arch and random tests on Verilator with the assertions in dv/sva/"
	@echo "make cov            make sva, then the functional coverage in dv/cov/: which situations did the tests create?"
	@echo "make sva-mutants    do the assertions catch the mutants they were written for?"
	@echo "make sim            build firmware (sw/) and run it on the Verilator model -> $(WAVE) (waveform only, no PASS/FAIL)"
	@echo "make wave           open $(WAVE) in GTKWave"
	@echo "make view-asm       show the firmware disassembly"
	@echo "make clean          remove $(BUILD_DIR)/"
