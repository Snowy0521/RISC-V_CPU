// Runs a compiled program (+firmware=<image>, loaded by memory.v) until it writes tohost.
// tohost = 1: pass; any other non-zero value: fail with test number (value >> 1),
// the riscv-tests / riscv-arch-test convention.
//
// Plusargs:
//   +firmware=<file>  program image (required)
//   +max_cycles=<n>   timeout, default 10000
//   +trace            print one line per retired instruction (format below)
//   +vcd              dump waveforms to tb_firmware.vcd
//
// Trace format, one line per instruction that reaches WB with valid = 1:
//   0x00000018 (0xfe010113) x2  0x00001fe0           register write (writes to x0 are not shown)
//   0x00000024 (0x00f12623) mem 0x00001fec 0x0000000a store: address, data
//                                                    data is only the stored bytes, as in Spike:
//                                                    2 hex digits for sb, 4 for sh, 8 for sw
//   0x00000014 (0x0000006f)                          neither
module tb_firmware;
    localparam logic [31:0] TOHOST = 32'h1000; // must match sw/start.s

    logic clk = 0;
    logic reset = 1;
    int   cycles = 0;
    int   max_cycles = 10000;
    string firmware;
    logic trace;
    logic [31:0] tohost = 0; // value of the tohost store, once seen in MEM

    cpu uut(.clk(clk), .reset(reset));

    always #5 clk = ~clk;

    initial begin
        if (!$value$plusargs("firmware=%s", firmware))
            $fatal(1, "no program: pass +firmware=<image>");
        void'($value$plusargs("max_cycles=%d", max_cycles));
        trace = $test$plusargs("trace");
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb_firmware.vcd");
            $dumpvars(0, tb_firmware);
        end

        repeat (2) @(posedge clk);
        @(negedge clk);
        reset = 0;
    end

    // Sample on negedge: pipeline registers change on posedge.
    always @(negedge clk) begin
        if (!reset) begin
            cycles++;

            // Retirement trace. rd_data_wb is what the register file actually writes:
            // the ALU result, the load data, or PC + 4 for JAL/JALR.
            if (trace && uut.mem_wb_valid) begin
                if (uut.mem_wb_reg_write_enable && uut.mem_wb_rd_addr != 0)
                    $display("0x%h (0x%h) x%-2d 0x%h", uut.mem_wb_pc_plus4 - 4, uut.mem_wb_instruction,
                             uut.mem_wb_rd_addr, uut.rd_data_wb);
                else if (uut.mem_wb_mem_write_enable)
                    // instruction[13:12] = funct3[1:0] = store width. %h prints as many digits as the
                    // operand is wide, so the part select also sets the digit count.
                    case (uut.mem_wb_instruction[13:12])
                        2'b00:   $display("0x%h (0x%h) mem 0x%h 0x%h", uut.mem_wb_pc_plus4 - 4, uut.mem_wb_instruction,
                                          uut.mem_wb_alu_result, uut.mem_wb_rs2_data[7:0]);  // sb
                        2'b01:   $display("0x%h (0x%h) mem 0x%h 0x%h", uut.mem_wb_pc_plus4 - 4, uut.mem_wb_instruction,
                                          uut.mem_wb_alu_result, uut.mem_wb_rs2_data[15:0]); // sh
                        default: $display("0x%h (0x%h) mem 0x%h 0x%h", uut.mem_wb_pc_plus4 - 4, uut.mem_wb_instruction,
                                          uut.mem_wb_alu_result, uut.mem_wb_rs2_data);       // sw
                    endcase
                else
                    $display("0x%h (0x%h)", uut.mem_wb_pc_plus4 - 4, uut.mem_wb_instruction);
            end

            // The tohost store was seen in MEM last cycle and has now retired (and been traced): stop.
            if (tohost != 0) begin
                if (tohost == 1)
                    $display("PASS: %s (%0d cycles)", firmware, cycles);
                else
                    $fatal(1, "FAIL: %s, tohost = 0x%h, test %0d", firmware, tohost, tohost >> 1);
                $finish;
            end

            // mem_write already includes ex_mem_valid, so a flushed store is never taken for a halt.
            if (uut.data_memory.mem_write && uut.data_memory.addr == TOHOST && uut.data_memory.wdata != 0)
                tohost = uut.data_memory.wdata;

            if (cycles >= max_cycles)
                $fatal(1, "FAIL: %s, timeout after %0d cycles (tohost never written)", firmware, max_cycles);
        end
    end
endmodule
