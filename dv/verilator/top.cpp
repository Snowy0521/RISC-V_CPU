// Verilator harness: runs the program given with +firmware=<image> and dumps sim.vcd.
// For looking at waveforms only. It does not detect tohost or report PASS/FAIL:
// that is tb_firmware.v on Icarus (make run-fw). It stops after +max_cycles=<n>
// clock cycles after reset (default 10000), or earlier on $finish.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <verilated.h>
#include <verilated_vcd_c.h>
#include "Vcpu.h"

static const int CLK_PERIOD   = 10;  // time units per clock cycle
static const int RESET_TIME   = 100; // reset is held for the first 10 cycles
static const long DEFAULT_MAX_CYCLES = 10000;

int main(int argc, char** argv, char** env) {
    Verilated::commandArgs(argc, argv);

    // commandArgsPlusMatch returns the whole "+max_cycles=<n>" argument, or "" if absent
    long max_cycles = DEFAULT_MAX_CYCLES;
    const char* arg = Verilated::commandArgsPlusMatch("max_cycles=");
    if (arg[0] != '\0') max_cycles = atol(arg + strlen("+max_cycles="));
    const uint64_t max_time = RESET_TIME + max_cycles * CLK_PERIOD;

    Vcpu* top = new Vcpu;

    Verilated::traceEverOn(true);
    VerilatedVcdC* tfp = new VerilatedVcdC;
    top->trace(tfp, 99);
    tfp->open("sim.vcd");

    uint64_t sim_time = 0;
    while (sim_time < max_time && !Verilated::gotFinish()) {
        top->clk = (sim_time % CLK_PERIOD) < CLK_PERIOD / 2;
        top->reset = (sim_time < RESET_TIME) ? 1 : 0;

        top->eval();
        tfp->dump(sim_time);
        sim_time++;
    }

    printf("sim.vcd: %ld cycles after reset (waveform only, no PASS/FAIL check)\n",
           (long)((sim_time - RESET_TIME) / CLK_PERIOD));

    tfp->close();
    delete top;
    return 0;
}
