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

# Outputs
ELF = $(BUILD_DIR)/obj/firmware.elf
IMG = $(BUILD_DIR)/bin/firmware.img
SIM = $(BUILD_DIR)/verilator/Vcpu
WAVE = $(BUILD_DIR)/sim.vcd

# Extra vvp plusargs, e.g. `make test-cpu PLUSARGS="+events +trace +vcd"`
PLUSARGS ?=

.PHONY: all test test-alu test-regfile test-memory test-cpu mutate run-fw sim wave view-asm clean help

all: test run-fw sim

# ------------------------------------------------------------------ Firmware
$(ELF): $(FIRMWARE_SRC) $(LINKER_SCRIPT)
	@mkdir -p $(dir $@)
	$(RISCV_PREFIX)-gcc $(ARCH_FLAGS) $(FIRMWARE_SRC) -nostdlib -T $(LINKER_SCRIPT) -o $@
	$(RISCV_PREFIX)-objdump -D $@ > $@.lst

# Memory image for $readmemh: one 32-bit word per line, zero-padded to 2048 words (8 KB)
$(IMG): $(ELF)
	@mkdir -p $(dir $@)
	$(RISCV_PREFIX)-objcopy -O binary $< $(dir $@)firmware.bin
	hexdump -v -e '1/4 "%08x" "\n"' $(dir $@)firmware.bin > $@
	@rm -f $(dir $@)firmware.bin
	@n=$$(wc -l < $@); while [ $$n -lt 2048 ]; do echo 00000000; n=$$((n + 1)); done >> $@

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
# Run the compiled program (sw/) until it writes tohost; PLUSARGS="+vcd +max_cycles=N" optional
run-fw: $(IMG)
	@mkdir -p $(BUILD_DIR)
	iverilog -g2012 -o $(BUILD_DIR)/tb_firmware.vvp $(RTL) $(TB_DIR)/tb_firmware.v
	cd $(BUILD_DIR) && vvp tb_firmware.vvp +firmware=bin/firmware.img $(PLUSARGS)

# ------------------------------------------------------- Firmware on Verilator
$(SIM): $(RTL) $(VERILATOR_TOP)
	@mkdir -p $(BUILD_DIR)
	verilator -Wall --cc --exe --trace --trace-structs -O2 --top-module cpu \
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
	@echo "make test           all directed testbenches (Icarus)"
	@echo "make test-cpu       full-core testbench; PLUSARGS=\"+events +trace +vcd\" for hazard log / trace / waveform"
	@echo "make test-alu | test-regfile | test-memory"
	@echo "make mutate         mutation testing: check that the tests catch each bug in dv/mutation/mutants.py"
	@echo "make run-fw         build firmware (sw/) and run it on Icarus until it writes tohost: PASS/FAIL"
	@echo "make sim            build firmware (sw/) and run it on the Verilator model -> $(WAVE) (waveform only, no PASS/FAIL)"
	@echo "make wave           open $(WAVE) in GTKWave"
	@echo "make view-asm       show the firmware disassembly"
	@echo "make clean          remove $(BUILD_DIR)/"
