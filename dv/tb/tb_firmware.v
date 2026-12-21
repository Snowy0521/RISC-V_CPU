// Runs a compiled program (+firmware=<image>, loaded by memory.v) until it writes tohost.
// tohost = 1: pass; any other non-zero value: fail with test number (value >> 1),
// the riscv-tests / riscv-arch-test convention.
//
// Plusargs:
//   +firmware=<file>  program image (required)
//   +max_cycles=<n>   timeout, default 10000
//   +vcd              dump waveforms to tb_firmware.vcd
module tb_firmware;
    localparam logic [31:0] TOHOST = 32'h1000; // must match sw/start.s

    logic clk = 0;
    logic reset = 1;
    int   cycles = 0;
    int   max_cycles = 10000;
    string firmware;

    cpu uut(.clk(clk), .reset(reset));

    always #5 clk = ~clk;

    initial begin
        if (!$value$plusargs("firmware=%s", firmware))
            $fatal(1, "no program: pass +firmware=<image>");
        void'($value$plusargs("max_cycles=%d", max_cycles));
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb_firmware.vcd");
            $dumpvars(0, tb_firmware);
        end

        repeat (2) @(posedge clk);
        @(negedge clk);
        reset = 0;
    end

    // Sample on negedge: the store's address and data come from EX/MEM, which changes on posedge.
    // mem_write already includes ex_mem_valid, so a flushed store is never taken for a halt.
    always @(negedge clk) begin
        if (!reset) begin
            cycles++;
            if (uut.data_memory.mem_write && uut.data_memory.addr == TOHOST && uut.data_memory.wdata != 0) begin
                if (uut.data_memory.wdata == 1)
                    $display("PASS: %s (%0d cycles)", firmware, cycles);
                else
                    $fatal(1, "FAIL: %s, tohost = 0x%h, test %0d",
                           firmware, uut.data_memory.wdata, uut.data_memory.wdata >> 1);
                $finish;
            end
            if (cycles >= max_cycles)
                $fatal(1, "FAIL: %s, timeout after %0d cycles (tohost never written)", firmware, max_cycles);
        end
    end
endmodule
