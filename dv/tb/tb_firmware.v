// Runs a compiled program (+firmware=<image>, loaded by memory.v) until it writes tohost.
// tohost = 1: pass; any other non-zero value: fail with test number (value >> 1),
// the riscv-tests / riscv-arch-test convention.
//
// Plusargs:
//   +firmware=<file>  program image (required)
//   +tohost=<hex>     address of the tohost symbol in the ELF (required; make run-fw gets it from nm)
//   +max_cycles=<n>   timeout, default 10000
//   +trace            print one line per retired instruction (format below)
//   +vcd              dump waveforms to tb_firmware.vcd
//   +signature=<file> after the tohost store, write data memory from +sig_begin=<hex> up to (not
//                     including) +sig_end=<hex> to a file, one 32-bit word per line, as Spike does
//                     (used by dv/arch_test/)
//
// Trace format, one line per instruction that reaches WB with valid = 1:
//   0x80000018 (0xfe010113) x2  0x8000ffe0           register write (writes to x0 are not shown)
//   0x80000024 (0x00f12623) mem 0x8000ffec 0x0000000a store: address, data
//                                                    data is only the stored bytes, as in Spike:
//                                                    2 hex digits for sb, 4 for sh, 8 for sw
//   0x80000030 (0x01c12083) x1  0x8000000c mem 0x8000fffc  load: value and address (address only if rd = x0)
//   0x80000014 (0x0000006f)                          neither
//
// Stops with FAIL when the program does something the core does not support and would otherwise
// get silently wrong: an access outside memory, or an instruction that is not in RV32I.
module tb_firmware #(
    parameter int MEM_ADDR_BITS = 16 // 64 KB; dv/arch_test/ overrides it with iverilog -P
);
    // Memory map: must match the linker script of the program and the Makefile
    localparam logic [31:0] MEM_BASE      = 32'h8000_0000;
    localparam logic [31:0] MEM_SIZE      = 32'd1 << MEM_ADDR_BITS;
    localparam logic [6:0]  OPCODE_LOAD   = 7'b0000011;

    logic clk = 0;
    logic reset = 1;
    int   cycles = 0;
    int   max_cycles = 10000;
    string firmware;
    logic trace;
    logic [31:0] tohost_addr;
    logic [31:0] tohost = 0; // value of the tohost store, once seen in MEM
    string signature_file = "";
    logic [31:0] sig_begin, sig_end;

    cpu #(.RESET_PC(MEM_BASE), .MEM_ADDR_BITS(MEM_ADDR_BITS)) uut(.clk(clk), .reset(reset));

    // Unsigned, so an address below MEM_BASE wraps to a huge offset and fails too
    function automatic logic in_mem(input logic [31:0] addr);
        return (addr - MEM_BASE) < MEM_SIZE;
    endfunction

    // Is this an RV32I instruction the core supports? Written from the encoding tables in the ISA
    // manual, not from the decoder in cpu.v: a check that reuses the decoder repeats its mistakes.
    // Not supported, so rejected: ECALL, EBREAK and CSR instructions (opcode 1110011), and every
    // extension. 16-bit instructions have insn[1:0] != 11, so they match no opcode here.
    function automatic logic is_supported(input logic [31:0] insn);
        logic [2:0] funct3;
        logic [6:0] funct7;
        funct3 = insn[14:12];
        funct7 = insn[31:25];
        // Assign the result once per branch: `return` inside this case crashes Icarus
        case (insn[6:0])
            7'b0110111, 7'b0010111, 7'b1101111:                                     // LUI, AUIPC, JAL
                is_supported = 1'b1;
            7'b1100111: is_supported = (funct3 == 3'b000);                          // JALR
            7'b1100011: is_supported = (funct3 != 3'b010 && funct3 != 3'b011);      // branches
            7'b0000011: is_supported = (funct3 != 3'b011 && funct3 < 3'b110);       // LB LH LW LBU LHU
            7'b0100011: is_supported = (funct3 < 3'b011);                           // SB SH SW
            7'b0010011: case (funct3)
                3'b001:  is_supported = (funct7 == 7'b0000000);                     // SLLI
                3'b101:  is_supported = (funct7 == 7'b0000000 || funct7 == 7'b0100000); // SRLI, SRAI
                default: is_supported = 1'b1;                                       // no funct7: it is imm[11:5]
            endcase
            7'b0110011: is_supported = (funct7 == 7'b0000000)                       // R-type; 0000001 is MUL/DIV
                || (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101)); // SUB, SRA
            7'b0001111: is_supported = (funct3 == 3'b000);                          // FENCE; 001 is FENCE.I
            default:    is_supported = 1'b0;
        endcase
    endfunction

    // Read data_memory: stores only go there, instruction_memory still holds the initial image.
    task automatic write_signature;
        int fd = $fopen(signature_file, "w");
        if (fd == 0)
            $fatal(1, "cannot write signature file %s", signature_file);
        for (logic [31:0] a = sig_begin; a < sig_end; a += 4)
            $fdisplay(fd, "%h", uut.data_memory.mem[(a - MEM_BASE) >> 2]);
        $fclose(fd);
    endtask

    always #5 clk = ~clk;

    initial begin
        if (!$value$plusargs("firmware=%s", firmware))
            $fatal(1, "no program: pass +firmware=<image>");
        if (!$value$plusargs("tohost=%h", tohost_addr))
            $fatal(1, "no tohost address: pass +tohost=<hex address of the tohost symbol>");
        void'($value$plusargs("max_cycles=%d", max_cycles));
        trace = $test$plusargs("trace");
        if ($value$plusargs("signature=%s", signature_file)) begin
            if (!$value$plusargs("sig_begin=%h", sig_begin) || !$value$plusargs("sig_end=%h", sig_end))
                $fatal(1, "+signature needs +sig_begin=<hex> and +sig_end=<hex>");
            if (sig_end <= sig_begin || !in_mem(sig_begin) || !in_mem(sig_end - 1)
                || sig_begin[1:0] != 0 || sig_end[1:0] != 0)
                $fatal(1, "bad signature range 0x%h..0x%h", sig_begin, sig_end);
        end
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

            // Retirement trace, built up in pieces. rd_data_wb is what the register file actually
            // writes: the ALU result, the load data, or PC + 4 for JAL/JALR.
            if (trace && uut.mem_wb_valid) begin
                $write("0x%h (0x%h)", uut.mem_wb_pc_plus4 - 4, uut.mem_wb_instruction);
                if (uut.mem_wb_reg_write_enable && uut.mem_wb_rd_addr != 0)
                    $write(" x%-2d 0x%h", uut.mem_wb_rd_addr, uut.rd_data_wb);
                // Separate from the register write: a load to x0 still reads memory
                if (uut.mem_wb_instruction[6:0] == OPCODE_LOAD)
                    $write(" mem 0x%h", uut.mem_wb_alu_result);
                if (uut.mem_wb_mem_write_enable) begin
                    $write(" mem 0x%h", uut.mem_wb_alu_result);
                    // instruction[13:12] = funct3[1:0] = store width. %h prints as many digits as the
                    // operand is wide, so the part select also sets the digit count.
                    case (uut.mem_wb_instruction[13:12])
                        2'b00:   $write(" 0x%h", uut.mem_wb_rs2_data[7:0]);  // sb
                        2'b01:   $write(" 0x%h", uut.mem_wb_rs2_data[15:0]); // sh
                        default: $write(" 0x%h", uut.mem_wb_rs2_data);       // sw
                    endcase
                end
                $display("");
            end

            // The core has no illegal-instruction trap: it would run mul as add and carry on.
            // Checked at retirement, because wrong-path fetches may be data or anything else.
            // !== also catches an X.
            if (uut.mem_wb_valid && is_supported(uut.mem_wb_instruction) !== 1'b1)
                $fatal(1, "FAIL: %s, unsupported instruction 0x%h at PC 0x%h", firmware,
                       uut.mem_wb_instruction, uut.mem_wb_pc_plus4 - 4);

            // The tohost store was seen in MEM last cycle and has now retired (and been traced): stop.
            // Every older store is in memory by now, so the signature is complete.
            if (tohost != 0) begin
                if (signature_file != "")
                    write_signature();
                if (tohost == 1)
                    $display("PASS: %s (%0d cycles)", firmware, cycles);
                else
                    $fatal(1, "FAIL: %s, tohost = 0x%h, test %0d", firmware, tohost, tohost >> 1);
                $finish;
            end

            // memory.v ignores the upper address bits, so an access outside it would silently
            // land on some other word. PCs are checked at retirement: wrong-path fetches may be anywhere.
            if (uut.mem_wb_valid && !in_mem(uut.mem_wb_pc_plus4 - 4))
                $fatal(1, "FAIL: %s, retired PC 0x%h is outside memory", firmware, uut.mem_wb_pc_plus4 - 4);
            if ((uut.data_memory.mem_read || uut.data_memory.mem_write) && !in_mem(uut.data_memory.addr))
                $fatal(1, "FAIL: %s, data access to 0x%h (PC 0x%h) is outside memory", firmware,
                       uut.data_memory.addr, uut.ex_mem_pc_plus4 - 4);

            // mem_write already includes ex_mem_valid, so a flushed store is never taken for a halt.
            if (uut.data_memory.mem_write && uut.data_memory.addr[31:2] == tohost_addr[31:2]) begin
                // sb/sh replicate the data over the word, so wdata would not be the stored value
                if (uut.data_memory.wstrb != 4'b1111)
                    $fatal(1, "FAIL: %s, tohost must be written with sw (PC 0x%h)", firmware, uut.ex_mem_pc_plus4 - 4);
                tohost = uut.data_memory.wdata;
            end

            if (cycles >= max_cycles)
                $fatal(1, "FAIL: %s, timeout after %0d cycles (tohost never written)", firmware, max_cycles);
        end
    end
endmodule
