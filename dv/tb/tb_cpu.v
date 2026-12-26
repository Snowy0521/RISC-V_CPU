`timescale 1ns/1ns

// Directed tests for the 5-stage pipelined CPU.
// Optional plusargs:
//   +trace   print the full pipeline state every cycle
//   +events  print one line per forward / stall / flush
//   +vcd     dump waveforms to tb_cpu.vcd
module tb_cpu;
    localparam int MAX_CYCLES = 1000; // Timeout in case the halt loop is never reached

    logic clk = 0;
    logic reset = 1;

    int test_passed = 0;
    int test_failed = 0;
    int cycles = 0; // Cycles since reset was released

    // Instantiate CPU
    cpu uut (
        .clk(clk),
        .reset(reset)
    );

    // Clock generation
    always #5 clk = ~clk;

    // ================================ Instruction Encoders ================================
    // Arguments follow assembly order, e.g. ADDI(rd, rs1, imm) for `addi rd, rs1, imm`
    function automatic logic [31:0] r_type(input logic [6:0] funct7, input logic [4:0] rs2, rs1,
                                           input logic [2:0] funct3, input logic [4:0] rd);
        return {funct7, rs2, rs1, funct3, rd, 7'b0110011};
    endfunction

    function automatic logic [31:0] ADD(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b000, rd); endfunction
    function automatic logic [31:0] SUB(input logic [4:0] rd, rs1, rs2); return r_type(7'b0100000, rs2, rs1, 3'b000, rd); endfunction
    function automatic logic [31:0] AND(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b111, rd); endfunction
    function automatic logic [31:0] OR (input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b110, rd); endfunction

    function automatic logic [31:0] ADDI(input logic [4:0] rd, rs1, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[11:0], rs1, 3'b000, rd, 7'b0010011};
    endfunction

    function automatic logic [31:0] NOP(); return ADDI(0, 0, 0); endfunction

    // Loads differ only in funct3: rd = mem[rs1 + offset]
    function automatic logic [31:0] load(input logic [2:0] funct3, input logic [4:0] rd, input int offset, input logic [4:0] rs1);
        logic [31:0] i;
        i = offset;
        return {i[11:0], rs1, funct3, rd, 7'b0000011};
    endfunction
    function automatic logic [31:0] LB (input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b000, rd, offset, rs1); endfunction
    function automatic logic [31:0] LH (input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b001, rd, offset, rs1); endfunction
    function automatic logic [31:0] LW (input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b010, rd, offset, rs1); endfunction
    function automatic logic [31:0] LBU(input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b100, rd, offset, rs1); endfunction
    function automatic logic [31:0] LHU(input logic [4:0] rd, input int offset, input logic [4:0] rs1); return load(3'b101, rd, offset, rs1); endfunction

    // Stores differ only in funct3: mem[rs1 + offset] = rs2
    function automatic logic [31:0] store(input logic [2:0] funct3, input logic [4:0] rs2, input int offset, input logic [4:0] rs1);
        logic [31:0] i;
        i = offset;
        return {i[11:5], rs2, rs1, funct3, i[4:0], 7'b0100011};
    endfunction
    function automatic logic [31:0] SB(input logic [4:0] rs2, input int offset, input logic [4:0] rs1); return store(3'b000, rs2, offset, rs1); endfunction
    function automatic logic [31:0] SH(input logic [4:0] rs2, input int offset, input logic [4:0] rs1); return store(3'b001, rs2, offset, rs1); endfunction
    function automatic logic [31:0] SW(input logic [4:0] rs2, input int offset, input logic [4:0] rs1); return store(3'b010, rs2, offset, rs1); endfunction

    // beq rs1, rs2, offset (offset in bytes, relative to this instruction)
    function automatic logic [31:0] BEQ(input logic [4:0] rs1, rs2, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[12], i[10:5], rs2, rs1, 3'b000, i[4:1], i[11], 7'b1100011};
    endfunction

    // jal rd, offset (offset in bytes, relative to this instruction)
    function automatic logic [31:0] JAL(input logic [4:0] rd, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[20], i[10:1], i[11], i[19:12], rd, 7'b1101111};
    endfunction

    // jalr rd, offset(rs1)
    function automatic logic [31:0] JALR(input logic [4:0] rd, rs1, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[11:0], rs1, 3'b000, rd, 7'b1100111};
    endfunction

    // lui rd, imm
    function automatic logic [31:0] LUI(input logic [4:0] rd, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[19:0], rd, 7'b0110111};
    endfunction

    // auipc rd, imm
    function automatic logic [31:0] AUIPC(input logic [4:0] rd, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[19:0], rd, 7'b0010111};
    endfunction

    // sll rd, rs1, rs2
    function automatic logic [31:0] SLL(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b001, rd); endfunction

    // srl rd, rs1, rs2
    function automatic logic [31:0] SRL(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b101, rd); endfunction

    // sra rd, rs1, rs2
    function automatic logic [31:0] SRA(input logic [4:0] rd, rs1, rs2); return r_type(7'b0100000, rs2, rs1, 3'b101, rd); endfunction

    // xor rd, rs1, rs2
    function automatic logic [31:0] XOR(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b100, rd); endfunction

    // xori rd, rs1, imm
    function automatic logic [31:0] XORI(input logic [4:0] rd, rs1, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[11:0], rs1, 3'b100, rd, 7'b0010011};
    endfunction

    // slli rd, rs1, shamt
    function automatic logic [31:0] SLLI(input logic [4:0] rd, rs1, input int shamt);
        logic [31:0] i;
        i = shamt;
        return {7'b0000000, i[4:0], rs1, 3'b001, rd, 7'b0010011};
    endfunction

    // srli rd, rs1, shamt
    function automatic logic [31:0] SRLI(input logic [4:0] rd, rs1, input int shamt);
        logic [31:0] i;
        i = shamt;
        return {7'b0000000, i[4:0], rs1, 3'b101, rd, 7'b0010011};
    endfunction

    // srai rd, rs1, shamt
    function automatic logic [31:0] SRAI(input logic [4:0] rd, rs1, input int shamt);
        logic [31:0] i;
        i = shamt;
        return {7'b0100000, i[4:0], rs1, 3'b101, rd, 7'b0010011};
    endfunction

    // The other branches: same encoding as BEQ, different funct3
    function automatic logic [31:0] b_type(input logic [2:0] funct3, input logic [4:0] rs1, rs2, input int offset);
        logic [31:0] i;
        i = offset;
        return {i[12], i[10:5], rs2, rs1, funct3, i[4:1], i[11], 7'b1100011};
    endfunction
    function automatic logic [31:0] BNE (input logic [4:0] rs1, rs2, input int offset); return b_type(3'b001, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BLT (input logic [4:0] rs1, rs2, input int offset); return b_type(3'b100, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BGE (input logic [4:0] rs1, rs2, input int offset); return b_type(3'b101, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BLTU(input logic [4:0] rs1, rs2, input int offset); return b_type(3'b110, rs1, rs2, offset); endfunction
    function automatic logic [31:0] BGEU(input logic [4:0] rs1, rs2, input int offset); return b_type(3'b111, rs1, rs2, offset); endfunction

    function automatic logic [31:0] SLT (input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b010, rd); endfunction
    function automatic logic [31:0] SLTU(input logic [4:0] rd, rs1, rs2); return r_type(7'b0000000, rs2, rs1, 3'b011, rd); endfunction

    // slti / sltiu / ori / andi rd, rs1, imm (the immediate is sign-extended for all of them)
    function automatic logic [31:0] i_alu(input logic [2:0] funct3, input logic [4:0] rd, rs1, input int imm);
        logic [31:0] i;
        i = imm;
        return {i[11:0], rs1, funct3, rd, 7'b0010011};
    endfunction
    function automatic logic [31:0] SLTI (input logic [4:0] rd, rs1, input int imm); return i_alu(3'b010, rd, rs1, imm); endfunction
    function automatic logic [31:0] SLTIU(input logic [4:0] rd, rs1, input int imm); return i_alu(3'b011, rd, rs1, imm); endfunction
    function automatic logic [31:0] ORI  (input logic [4:0] rd, rs1, input int imm); return i_alu(3'b110, rd, rs1, imm); endfunction
    function automatic logic [31:0] ANDI (input logic [4:0] rd, rs1, input int imm); return i_alu(3'b111, rd, rs1, imm); endfunction

    // fence iorw, iorw, with any value in the reserved rd field
    function automatic logic [31:0] FENCE(input logic [4:0] rd); return {12'h0FF, 5'd0, 3'b000, rd, 7'b0001111}; endfunction

    // ==================================== Helpers ====================================
    int n_inst = 0; // Number of instructions emitted so far

    // Append an instruction to instruction memory
    task automatic emit(input logic [31:0] inst);
        uut.instruction_memory.mem[n_inst] = inst;
        n_inst++;
    endtask

    task automatic check(input logic [31:0] actual, expected, input string name);
        if (actual === expected) begin
            $display("[PASS] %-36s 0x%h", name, actual);
            test_passed++;
        end else begin
            $display("[FAIL] %-36s 0x%h (expected 0x%h)", name, actual, expected);
            test_failed++;
        end
    endtask

    task automatic check_reg(input logic [4:0] r, input logic [31:0] expected, input string name);
        check(uut.register_file_init.registers[r], expected, $sformatf("x%0d %s", r, name));
    endtask

    // addr is a byte address
    task automatic check_mem(input logic [31:0] addr, input logic [31:0] expected, input string name);
        check(uut.data_memory.mem[addr[12:2]], expected, $sformatf("mem[0x%0h] %s", addr, name));
    endtask

    task automatic display_pipeline_state();
        $display("\n--- Cycle %0d ---", cycles);
        $display("IF : PC=0x%h inst=0x%h", uut.pc, uut.instruction);
        $display("ID : PC=0x%h inst=0x%h rs1=x%0d rs2=x%0d rd=x%0d",
                 uut.if_id_pc, uut.if_id_instruction, uut.rs1_addr, uut.rs2_addr, uut.rd_addr);
        $display("EX : opcode=0b%b A=0x%h B=0x%h result=0x%h",
                 uut.id_ex_opcode, uut.alu_a, uut.alu_b, uut.alu_result);
        $display("MEM: addr=0x%h wdata=0x%h rdata=0x%h rd=x%0d",
                 uut.ex_mem_alu_result, uut.ex_mem_rs2_data, uut.mem_rdata, uut.ex_mem_rd_addr);
        $display("WB : wdata=0x%h rd=x%0d we=%b",
                 uut.rd_data_wb, uut.mem_wb_rd_addr, uut.mem_wb_reg_write_enable);
        if (uut.stall)             $display("STALL");
        if (uut.flush)             $display("FLUSH");
        if (uut.forward_a != 2'b00) $display("Forward A: %0d", uut.forward_a);
        if (uut.forward_b != 2'b00) $display("Forward B: %0d", uut.forward_b);
    endtask

    function automatic string fwd_source(input logic [1:0] sel);
        return (sel == 2'b10) ? "EX/MEM" : "MEM/WB";
    endfunction

    // One line per hazard event, PCs are those of the instructions involved
    task automatic display_events();
        if (uut.forward_a != 2'b00)
            $display("[cyc %3d] FORWARD  EX  pc=0x%h rs1=x%0d <- %s",
                     cycles, uut.id_ex_pc, uut.id_ex_rs1_addr, fwd_source(uut.forward_a));
        if (uut.forward_b != 2'b00)
            $display("[cyc %3d] FORWARD  EX  pc=0x%h rs2=x%0d <- %s",
                     cycles, uut.id_ex_pc, uut.id_ex_rs2_addr, fwd_source(uut.forward_b));
        if (uut.stall)
            $display("[cyc %3d] STALL    ID  pc=0x%h waits for load x%0d in EX",
                     cycles, uut.if_id_pc, uut.id_ex_rd_addr);
        if (uut.branch_condition_met)
            $display("[cyc %3d] FLUSH    MEM pc=0x%h branch taken -> 0x%h",
                     cycles, uut.ex_mem_pc_plus4 - 4, uut.pc_next);
        else if (uut.jump_taken_ex)
            $display("[cyc %3d] FLUSH    EX  pc=0x%h jump -> 0x%h",
                     cycles, uut.id_ex_pc, uut.pc_next);
    endtask

    // ================================ Performance Counters ================================
    // The program ends with `jal x0, 0` at halt_pc; it is done once that jump reaches WB
    logic [31:0] halt_pc;
    logic [31:0] auipc_pc; // Address of the Test 18 AUIPC, for its result check
    logic [31:0] jalr_pc; // Address of the Test 12 JALR, for its return address check
    logic [31:0] saved_link; // Test 30: return address that the first instruction of a "function" stores
    logic [31:0] loaded_target; // Test 29: jump target that the JALR gets from a load
    logic        halted = 0;
    logic        pc_escaped = 0; // A PC past halt_pc retired: stop early, but still run check_results
    int          retired = 0; // Instructions that reached WB, excluding the halt jump
    // Every jump and branch in the test program goes forward, so retired PCs must strictly increase.
    // This catches a wrong jump backwards (e.g. to 0, which would silently rerun the program).
    // Replace it with an expected retired count if a test ever needs a backward jump (a loop).
    logic [31:0] last_retired_pc_plus4 = 0;
    int          stall_cycles = 0;
    int          flush_cycles = 0;
    // Test 23: stall cycles counted while one given instruction sits in ID
    logic [31:0] no_stall_pc = 32'hFFFF_FFFF, one_stall_pc = 32'hFFFF_FFFF;
    int          stalls_at_no_stall_pc = 0, stalls_at_one_stall_pc = 0;
    logic        trace;
    logic        events;

    initial begin
        trace  = $test$plusargs("trace");
        events = $test$plusargs("events");
        if ($test$plusargs("vcd")) begin
            $dumpfile("tb_cpu.vcd");
            $dumpvars(0, tb_cpu);
        end
    end

    // Sample on negedge so the pipeline registers have settled after posedge
    always @(negedge clk) begin
        if (!reset && !halted && !pc_escaped) begin
            cycles++;
            if (trace) display_pipeline_state();
            if (events) display_events();
            if (uut.stall) stall_cycles++;
            // A stall holds the dependent instruction in ID, so if_id_pc says which one is waiting
            if (uut.stall && uut.if_id_pc == no_stall_pc)  stalls_at_no_stall_pc++;
            if (uut.stall && uut.if_id_pc == one_stall_pc) stalls_at_one_stall_pc++;
            if (uut.flush) flush_cycles++;
            if (uut.mem_wb_valid) begin
                // RV32I without C: every retired PC is 4-byte aligned
                if (uut.mem_wb_pc_plus4[1:0] != 2'b00)
                    $fatal(1, "misaligned retired PC: 0x%h", uut.mem_wb_pc_plus4 - 4);
                // Every instruction was emitted at 0..halt_pc, so a larger PC means a wrong jump
                // into empty memory. Not $fatal: check_results must still run and print the
                // check written for that bug (e.g. a mutant's killer).
                if (uut.mem_wb_pc_plus4 - 4 > halt_pc) begin
                    $display("[FAIL] PC out of program: retired pc=0x%h > halt_pc=0x%h",
                             uut.mem_wb_pc_plus4 - 4, halt_pc);
                    test_failed++;
                    pc_escaped = 1;
                end else if (uut.mem_wb_pc_plus4 == halt_pc + 4) halted = 1;
                else begin
                    retired++;
                    if (uut.mem_wb_pc_plus4 <= last_retired_pc_plus4)
                        $fatal(1, "PC went backwards: retired pc=0x%h after pc=0x%h",
                               uut.mem_wb_pc_plus4 - 4, last_retired_pc_plus4 - 4);
                    last_retired_pc_plus4 = uut.mem_wb_pc_plus4;
                end
            end
        end
    end

    // ==================================== Test Program ====================================
    task automatic load_program();
        // Start from empty memories so bin/firmware.img doesn't leak into the test
        for (int i = 0; i < 2048; i++) begin
            uut.instruction_memory.mem[i] = 32'b0;
            uut.data_memory.mem[i] = 32'b0;
        end

        // Test 1: Basic ALU operations (no hazards)
        emit(ADDI(1, 0, 1));          // x1 = 1
        emit(ADDI(2, 0, 2));          // x2 = 2
        emit(ADDI(3, 0, 3));          // x3 = 3
        emit(ADDI(4, 0, 4));          // x4 = 4

        // Test 2: EX/MEM -> EX forwarding
        emit(ADD(5, 1, 2));           // x5 = x1 + x2 = 3
        emit(ADD(6, 3, 5));           // x6 = x3 + x5 = 6, x5 forwarded from EX/MEM

        // Test 3: MEM/WB -> EX forwarding
        emit(ADD(7, 0, 4));           // x7 = x4 = 4
        emit(NOP());
        emit(ADD(8, 1, 7));           // x8 = x1 + x7 = 5, x7 forwarded from MEM/WB

        // Test 4: Load-use hazard (1 stall)
        emit(LW(9, 0, 0));            // x9 = mem[0x0] = 4
        emit(ADDI(10, 9, 0));         // x10 = x9 = 4

        // Test 5: Store
        emit(SW(5, 4, 10));           // mem[0x8] = x5 = 3

        // Test 6: Branch not taken
        emit(BEQ(1, 2, 8));           // x1 != x2, falls through
        emit(ADDI(12, 0, -5));        // x12 = -5, must execute

        // Test 7: Branch taken
        emit(ADDI(13, 1, 1));         // x13 = 2
        emit(BEQ(2, 13, 8));          // x2 == x13, skip next
        emit(ADDI(14, 0, -1));        // skipped
        emit(ADDI(15, 0, 6));         // branch target: x15 = 6

        // Test 8: JAL (at PC 0x48)
        emit(JAL(16, 8));             // x16 = 0x4C, skip next
        emit(ADDI(17, 0, -1));        // skipped
        emit(ADDI(18, 0, 7));         // jump target: x18 = 7

        // Test 9: More ALU operations
        emit(SUB(19, 1, 2));          // x19 = 1 - 2 = -1
        emit(AND(20, 1, 2));          // x20 = 1 & 2 = 0
        emit(OR(21, 1, 2));           // x21 = 1 | 2 = 3

        // Test 10: Two loads feeding one add
        emit(LW(22, 4, 20));          // x22 = mem[0x4] = 8
        emit(LW(23, 12, 20));         // x23 = mem[0xC] = 8
        emit(ADD(24, 22, 23));        // x24 = 16

        // Test 11: Store data forwarding (sw right after the write to rs2)
        emit(ADDI(25, 0, 'h77));      // x25 = 0x77
        emit(SW(25, 16, 0));          // mem[0x10] = 0x77

        // Test 12: JALR, rs1 forwarded from EX/MEM
        // x29 first holds a bad target, so a JALR that reads the stale x29 jumps into empty memory
        emit(ADDI(29, 0, 'h700));     // x29 = 0x700 (stale value)
        emit(NOP());
        emit(NOP());
        emit(NOP());
        jalr_pc = (n_inst + 1) * 4;
        emit(ADDI(29, 0, jalr_pc + 8)); // x29 = JALR target
        emit(JALR(26, 29, 1));        // x26 = jalr_pc + 4, jump to (x29 + 1) & ~1 = x29 (odd sum tests the LSB clear)
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(28, 0, 9));         // jump target: x28 = 9

        // Test 13: Taken branch in MEM wins over a wrong-path JALR in EX
        emit(BEQ(0, 0, 16));          // taken, skip next three
        emit(JALR(30, 0, 'h700));     // wrong path: must not redirect the PC or write x30
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(31, 0, 13));        // branch target: x31 = 13

        // Test 14: x0 is never written and never forwarded
        emit(ADDI(0, 0, -1));         // discarded
        emit(SW(0, 'h20, 0));         // mem[0x20] = x0 = 0, x0 write in EX/MEM (rs1 and rs2 paths)
        emit(ADDI(0, 0, -1));         // discarded
        emit(NOP());
        emit(SW(0, 'h2C, 0));         // mem[0x2C] = x0 = 0, x0 write in MEM/WB (rs1 and rs2 paths)

        // Test 15: 12-bit immediate sign extension at the boundaries
        emit(ADDI(29, 0, 2047));      // x29 = 0x7FF
        emit(SW(29, 'h24, 0));        // mem[0x24] = 0x7FF
        emit(ADDI(29, 0, -2048));     // x29 = 0xFFFFF800
        emit(SW(29, 'h28, 0));        // mem[0x28] = 0xFFFFF800

        // Test 16: forwarding priority, EX/MEM over MEM/WB
        emit(ADDI(11, 0, 1));         // x11 = 1, older write, in MEM/WB
        emit(ADDI(11, 0, 2));         // x11 = 2, newer write, in EX/MEM
        emit(ADD(11, 11, 0));         // x11 in rs1: must get 2 (EX/MEM) not 1 (MEM/WB)
        emit(NOP());                  // for symmetry with the rs2 case below
        emit(SW(11, 'h30, 0));        // mem[0x30] = x11 = 2

        emit(ADDI(11, 0, 3));         // x11 = 3, older write, in MEM/WB
        emit(ADDI(11, 0, 4));         // x11 = 4, newer write, in EX/MEM
        emit(ADD(11, 0, 11));         // x11 in rs2: must get 4 (EX/MEM) not 3 (MEM/WB)
        emit(NOP());                  // nop keeps sw from seeing two writers of x11, which would redo the priority choice and mask a wrong add
        emit(SW(11, 'h34, 0));        // mem[0x34] = x11 = 4

        // Test 17: LUI instruction
        emit(ADDI(11, 0, 'h77));      // x11 = 0x77, read only if LUI wrongly treats [19:15] as rs1
        emit(LUI(11, 32'h12358));     // x11 = 0x12358000, imm[7:3] = 01011, so bits [19:15] = 01011 = x11, must not read x11 as rs1
        emit(SW(11, 'h38, 0));        // mem[0x38] = x11 = 0x12358000

        // Test 18: AUIPC instruction
        auipc_pc = n_inst * 4;
        emit(AUIPC(11, 'h12345));     // x11 = auipc_pc + 0x12345000
        emit(SW(11, 'h3C, 0));        // mem[0x3C] = x11 = auipc_pc + 0x12345000

        // Test 19: Shifts, XOR, ADDI with the SUB funct7 pattern in its immediate
        // Operands: x1 = 1, x3 = 3, x12 = -5 (x12[4:0] = 27, upper bits set to catch an unmasked shift amount)
        emit(LUI(11, 'h80000));       // x11 = 0x80000000, negative so that SRA differs from SRL
        emit(SLL(29, 1, 12));         // x29 = x1 << x12[4:0] = 1 << 27
        emit(SW(29, 'h40, 0));        // mem[0x40] = 0x08000000
        emit(SRL(29, 11, 12));        // x29 = x11 >> 27, zero fill
        emit(SW(29, 'h44, 0));        // mem[0x44] = 0x00000010
        emit(SRA(29, 11, 12));        // x29 = x11 >>> 27, sign fill
        emit(SW(29, 'h48, 0));        // mem[0x48] = 0xFFFFFFF0
        emit(XOR(29, 12, 3));         // x29 = x12 ^ x3 = -5 ^ 3
        emit(SW(29, 'h4C, 0));        // mem[0x4C] = 0xFFFFFFF8
        emit(SLLI(29, 3, 4));         // x29 = x3 << 4 = 3 * 16
        emit(SW(29, 'h50, 0));        // mem[0x50] = 0x00000030
        emit(SRLI(29, 11, 4));        // x29 = x11 >> 4, zero fill
        emit(SW(29, 'h54, 0));        // mem[0x54] = 0x08000000
        emit(SRAI(29, 11, 4));        // x29 = x11 >>> 4, sign fill
        emit(SW(29, 'h58, 0));        // mem[0x58] = 0xF8000000
        emit(XORI(29, 3, -1));        // x29 = ~x3
        emit(SW(29, 'h5C, 0));        // mem[0x5C] = 0xFFFFFFFC
        emit(ADDI(29, 0, 1024));      // imm[11:5] = 0100000 must not decode as SUB
        emit(SW(29, 'h60, 0));        // mem[0x60] = 0x00000400

        // Test 20a: signed vs unsigned compares
        // Operands: x1 = 1, x11 = 0x80000000, x12 = -5 (0xFFFFFFFB: smallest signed, largest unsigned)
        // Each branch jumps over a store of x29 = 1: memory stays 0 if taken, becomes 1 if not taken
        emit(ADDI(29, 0, 1));         // marker for the not-taken stores
        emit(BLT(12, 1, 8));          // -5 < 1 signed: taken
        emit(SW(29, 'h64, 0));        // mem[0x64] = 1 only if not taken
        emit(BGE(12, 1, 8));          // -5 >= 1 signed: not taken
        emit(SW(29, 'h68, 0));        // mem[0x68] = 1 only if not taken
        emit(BLTU(12, 1, 8));         // 0xFFFFFFFB < 1 unsigned: not taken
        emit(SW(29, 'h6C, 0));        // mem[0x6C] = 1 only if not taken
        emit(BGEU(12, 1, 8));         // 0xFFFFFFFB >= 1 unsigned: taken
        emit(SW(29, 'h70, 0));        // mem[0x70] = 1 only if not taken
        emit(BLT(11, 1, 8));          // -2^31 < 1: taken; a - b overflows to positive
        emit(SW(29, 'h74, 0));        // mem[0x74] = 1 only if not taken
        emit(SLT(29, 12, 1));         // x29 = (-5 < 1) signed = 1
        emit(SW(29, 'h78, 0));        // mem[0x78] = x29
        emit(SLTU(29, 12, 1));        // x29 = (0xFFFFFFFB < 1) unsigned = 0
        emit(SW(29, 'h7C, 0));        // mem[0x7C] = x29
        emit(SLTI(29, 12, 1));        // x29 = (-5 < 1) signed = 1
        emit(SW(29, 'h80, 0));        // mem[0x80] = x29
        emit(SLTIU(29, 12, -1));      // imm sign-extends to 0xFFFFFFFF: (0xFFFFFFFB < 0xFFFFFFFF) = 1
        emit(SW(29, 'h84, 0));        // mem[0x84] = x29

        // Test 20b: the other direction, and equal operands (a < b vs a <= b)
        emit(ADDI(29, 0, 1));         // marker again: the slt group above overwrote x29
        emit(BLT(1, 1, 8));           // 1 < 1: not taken
        emit(SW(29, 'h88, 0));        // mem[0x88] = 1 only if not taken
        emit(BGE(1, 1, 8));           // 1 >= 1: taken
        emit(SW(29, 'h8C, 0));        // mem[0x8C] = 1 only if not taken
        emit(BLTU(1, 12, 8));         // 1 < 0xFFFFFFFB unsigned: taken
        emit(SW(29, 'h90, 0));        // mem[0x90] = 1 only if not taken
        emit(BGEU(1, 12, 8));         // 1 >= 0xFFFFFFFB unsigned: not taken
        emit(SW(29, 'h94, 0));        // mem[0x94] = 1 only if not taken
        emit(BGEU(1, 1, 8));          // 1 >= 1 unsigned: taken
        emit(SW(29, 'h98, 0));        // mem[0x98] = 1 only if not taken

        // Test 21: byte/halfword loads and stores
        // mem[0xA0] = 0x80FF_7F01: byte 3 = 0x80 and halfword 2 = 0x80FF have the sign bit set,
        // byte 1 = 0x7F and halfword 0 = 0x7F01 do not. Every addr[1:0] is used once.
        // Each load is followed by a store of x29: load-use stall, then MEM/WB forwarding of the extended value
        emit(LB(29, 'hA3, 0));        // byte 3, sign 1
        emit(SW(29, 'hA4, 0));        // mem[0xA4] = 0xFFFFFF80
        emit(LBU(29, 'hA3, 0));       // same byte, zero-extended
        emit(SW(29, 'hA8, 0));        // mem[0xA8] = 0x00000080
        emit(LB(29, 'hA1, 0));        // byte 1, sign 0
        emit(SW(29, 'hAC, 0));        // mem[0xAC] = 0x0000007F
        emit(LH(29, 'hA2, 0));        // halfword at byte 2, sign 1
        emit(SW(29, 'hB0, 0));        // mem[0xB0] = 0xFFFF80FF
        emit(LHU(29, 'hA0, 0));       // halfword at byte 0, zero-extended
        emit(SW(29, 'hB4, 0));        // mem[0xB4] = 0x00007F01
        emit(LHU(29, 'hA2, 0));       // same halfword as the lh above (sign 1), zero-extended
        emit(SW(29, 'hC8, 0));        // mem[0xC8] = 0x000080FF
        // Stores over a 0xDEAD_BEEF background: the bytes outside wstrb must keep their old value,
        // which a zero background could not show. addr[1:0] != 0 so a missing shift is visible.
        emit(LUI(11, 'h1234B));       // x11 = 0x1234B000
        emit(ADDI(11, 11, -1075));    // x11 = 0x1234ABCD (-1075 = 0xBCD - 0x1000)
        emit(SB(11, 'hC1, 0));        // byte 1 of mem[0xC0] = 0xCD
        emit(SH(11, 'hC6, 0));        // bytes 3:2 of mem[0xC4] = 0xABCD

        // Test 22: Taken branch in MEM wins over a wrong-path JAL in EX (Test 13 covers JALR)
        // x29 is a scratch register, so the rd write is observed through memory.
        // The JAL offset must not land on the branch target, or a stolen PC would go unnoticed.
        emit(ADDI(29, 0, 0));         // x29 = 0
        emit(BEQ(0, 0, 16));          // taken, skip next three
        emit(JAL(29, 'h400));         // wrong path: must not redirect the PC or write x29 = PC + 4
        emit(ADDI(27, 0, -1));        // skipped
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'h9C, 0));        // branch target: mem[0x9C] = x29 = 0
        emit(ADDI(29, 0, 1));
        emit(SW(29, 'hB8, 0));        // mem[0xB8] = 1: the PC really reached the branch target

        // Test 23: load-use stalls only for registers the instruction really reads
        // addi x29, x0, 29 has imm[4:0] = 29 in the rs2 field [24:20]; I-type has no rs2, so no stall.
        // The real load-use pair is the positive control: it proves the per-PC count works
        // (an "expect 0" check alone would also pass if the count never matched).
        emit(LW(29, 0, 0));           // x29 = mem[0x0] = 4
        no_stall_pc = n_inst * 4;
        emit(ADDI(29, 0, 29));        // [24:20] = 29 = lw rd, but addi does not read rs2: 0 stalls
        emit(SW(29, 'hBC, 0));        // mem[0xBC] = 29: the addi result, not the loaded 4
        emit(LW(29, 0, 0));           // x29 = 4
        one_stall_pc = n_inst * 4;
        emit(ADD(29, 29, 0));         // reads x29 right after the load: exactly 1 stall

        // Test 24: wrong-path stores must not write memory. They do not retire, so only memory shows them.
        // A store directly behind a taken branch is covered by Test 20.
        emit(ADDI(29, 0, 5));
        emit(JAL(0, 8));
        emit(SW(29, 'hCC, 0));        // wrong path: in ID when the jump is taken in EX
        emit(BEQ(0, 0, 12));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'hD0, 0));        // wrong path: in ID when the branch is taken in MEM

        // Test 25: stall and flush in the same cycle, the flush must win
        // Branch in MEM, load in EX, its user in ID. If the stall wins for the PC, the target is lost
        // and x29 = 5 + 16; if it wins for IF/ID, the user is not flushed and x29 = 5 + 1.
        emit(BEQ(0, 0, 16));
        emit(LW(29, 0, 0));           // wrong path
        emit(ADDI(29, 29, 1));        // wrong path
        emit(ADDI(29, 29, 16));       // wrong path
        emit(SW(29, 'hD4, 0));        // branch target: mem[0xD4] = 5

        // Test 26: both operands forwarded at once, the four cases of cg_forward in dv/cov/cpu_cov.sv.
        // SUB, because ADD hides swapped operands. The last case reads one register twice (there is only one
        // instruction in MEM/WB), and there SUB would give 0 for any value.
        emit(ADDI(29, 0, 3));
        emit(ADD(29, 29, 29));        // rs1 and rs2 from EX/MEM
        emit(SW(29, 'hD8, 0));        // mem[0xD8] = 3 + 3 = 6
        emit(ADDI(29, 0, 3));
        emit(ADDI(11, 0, 10));
        emit(SUB(29, 11, 29));        // rs1 from EX/MEM, rs2 from MEM/WB
        emit(SW(29, 'hDC, 0));        // mem[0xDC] = 10 - 3 = 7
        emit(ADDI(29, 0, 4));
        emit(ADDI(11, 0, 12));
        emit(SUB(29, 29, 11));        // rs1 from MEM/WB, rs2 from EX/MEM
        emit(SW(29, 'hE0, 0));        // mem[0xE0] = 4 - 12 = -8
        emit(ADDI(29, 0, 8));
        emit(NOP());
        emit(ADD(29, 29, 29));        // rs1 and rs2 from MEM/WB
        emit(SW(29, 'hE4, 0));        // mem[0xE4] = 8 + 8 = 16

        // Test 27: the branches that cg_branch in dv/cov/cpu_cov.sv found missing (no BNE at all).
        // x1 = 1, x2 = 2. As in Test 20: memory stays 0 if taken, becomes 1 if not taken.
        emit(ADDI(29, 0, 1));
        emit(BNE(1, 1, 8));           // 1 != 1: not taken
        emit(SW(29, 'hE8, 0));        // mem[0xE8] = 1 only if not taken
        emit(BNE(1, 2, 8));           // 1 != 2: taken
        emit(SW(29, 'hEC, 0));        // mem[0xEC] = 1 only if not taken
        emit(BNE(2, 1, 8));           // 2 != 1: taken
        emit(SW(29, 'hF0, 0));        // mem[0xF0] = 1 only if not taken
        emit(BEQ(2, 1, 8));           // 2 == 1: not taken
        emit(SW(29, 'hF4, 0));        // mem[0xF4] = 1 only if not taken
        emit(BLT(2, 1, 8));           // 2 < 1: not taken
        emit(SW(29, 'hF8, 0));        // mem[0xF8] = 1 only if not taken
        emit(BGE(2, 1, 8));           // 2 >= 1: taken
        emit(SW(29, 'hFC, 0));        // mem[0xFC] = 1 only if not taken
        emit(BLTU(1, 1, 8));          // 1 < 1 unsigned: not taken
        emit(SW(29, 'h100, 0));       // mem[0x100] = 1 only if not taken

        // Test 28: the instructions that cg_instruction in dv/cov/cpu_cov.sv found missing
        // The immediate is sign-extended to 0xFFFFFFF0; OR, AND, XOR and ADD all give different results.
        emit(ADDI(29, 0, 'h5A));
        emit(ORI(11, 29, -16));
        emit(SW(11, 'h104, 0));       // mem[0x104] = 0x5A | 0xFFFFFFF0 = 0xFFFFFFFA
        emit(ANDI(11, 29, -16));
        emit(SW(11, 'h108, 0));       // mem[0x108] = 0x5A & 0xFFFFFFF0 = 0x50
        // The spec reserves the rd field of FENCE and says to ignore it: x29 must not be written
        emit(FENCE(29));
        emit(SW(29, 'h10C, 0));       // mem[0x10C] = x29 = 0x5A

        // Test 29: a loaded value used right away as a base address, branch operand or jump target (p->next->x,
        // a function pointer). Without the stall, EX gets the address of the load instead of its data, so the
        // two must give different results: a loaded 1 would not do for the branch, 1 != 0 and address != 0.
        emit(LW(29, 'h110, 0));       // x29 = 0x114, a pointer
        emit(LW(11, 0, 29));          // x11 = mem[0x114] = 29; without the stall mem[0x110]
        emit(SW(11, 'h118, 0));       // mem[0x118] = 29
        emit(LW(29, 'h11C, 0));       // x29 = 0x120, a pointer
        emit(SW(1, 0, 29));           // mem[0x120] = 1; without the stall mem[0x11C] is written
        emit(LW(29, 'h124, 0));       // x29 = 0
        emit(BEQ(29, 0, 8));          // taken; without the stall 0x124 != 0
        emit(SW(1, 'h128, 0));        // mem[0x128] = 1 only if not taken
        emit(LW(29, 'h124, 0));       // the same with the loaded value in rs2
        emit(BEQ(0, 29, 8));
        emit(SW(1, 'h12C, 0));        // mem[0x12C] = 1 only if not taken
        emit(ADDI(29, 0, 'h700));     // stale value, as in Test 12: 0x700 and 0x600 are both behind the program
        emit(NOP());
        emit(NOP());
        emit(NOP());
        emit(LW(29, 'h600, 0));       // x29 = loaded_target
        emit(JALR(0, 29, 0));
        emit(ADDI(27, 0, -1));        // skipped
        loaded_target = n_inst * 4;
        emit(SW(2, 'h130, 0));        // jump target: mem[0x130] = 2

        // Test 30: the return address of a jump, used by the first instruction at its target: distance 3, so the
        // register file reads x29 in the cycle in which it is written. Real code: an empty function (ret), and a
        // function that saves ra because it calls another one (sw ra). The other users are the rest of cg_depend.
        emit(ADDI(29, 0, 'h700));     // stale value, as in Test 12
        emit(JAL(29, 8));             // x29 = the next address
        emit(ADDI(27, 0, -1));        // skipped
        emit(JALR(0, 29, 12));        // like ret, but 12 further: returning would go backwards, which ends the test
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h134, 0));        // jump target: mem[0x134] = 2
        saved_link = (n_inst + 1) * 4;
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(29, 'h138, 0));       // mem[0x138] = x29
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(LW(11, 'h138 - (n_inst - 1) * 4, 29)); // x29 = (n_inst - 1) * 4, so x11 = mem[0x138]
        emit(SW(11, 'h13C, 0));       // mem[0x13C] = saved_link
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(SW(2, 'h140 - (n_inst - 1) * 4, 29));  // mem[0x140] = 2
        emit(ADDI(11, 0, (n_inst + 2) * 4)); // x11 = what the next JAL writes
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(BEQ(29, 11, 8));         // taken
        emit(SW(1, 'h144, 0));        // mem[0x144] = 1 only if not taken
        emit(ADDI(11, 0, (n_inst + 2) * 4)); // the same with x29 in rs2
        emit(JAL(29, 8));
        emit(ADDI(27, 0, -1));        // skipped
        emit(BEQ(11, 29, 8));         // taken
        emit(SW(1, 'h148, 0));        // mem[0x148] = 1 only if not taken

        // Halt: jump to self
        halt_pc = n_inst * 4;
        emit(JAL(0, 0));

        // Data memory
        uut.data_memory.mem[0] = 32'h4;
        uut.data_memory.mem[1] = 32'h8;
        uut.data_memory.mem[3] = 32'h8;
        uut.data_memory.mem[8]  = 32'hDEAD_BEEF; // Test 14 must overwrite both with 0
        uut.data_memory.mem[11] = 32'hDEAD_BEEF;
        uut.data_memory.mem['hA0/4] = 32'h80FF_7F01; // Test 21 load source
        uut.data_memory.mem['hC0/4] = 32'hDEAD_BEEF; // Test 21 store backgrounds
        uut.data_memory.mem['hC4/4] = 32'hDEAD_BEEF;
        uut.data_memory.mem['h9C/4] = 32'hDEAD_BEEF; // Test 22: expected 0, so the store must really happen
        uut.data_memory.mem['hCC/4] = 32'hDEAD_BEEF; // Test 24: must stay
        uut.data_memory.mem['hD0/4] = 32'hDEAD_BEEF;
        uut.data_memory.mem['h110/4] = 32'h114; // Test 29
        uut.data_memory.mem['h114/4] = 32'd29;
        uut.data_memory.mem['h11C/4] = 32'h120;
        uut.data_memory.mem['h600/4] = loaded_target;
    endtask

    task automatic check_results();
        // Test 1
        check_reg(1,  32'h1, "addi");
        check_reg(2,  32'h2, "addi");
        check_reg(3,  32'h3, "addi");
        check_reg(4,  32'h4, "addi");
        // Test 2
        check_reg(5,  32'h3, "add");
        check_reg(6,  32'h6, "EX/MEM forward");
        // Test 3
        check_reg(7,  32'h4, "add");
        check_reg(8,  32'h5, "MEM/WB forward");
        // Test 4
        check_reg(9,  32'h4, "lw");
        check_reg(10, 32'h4, "load-use stall");
        // Test 5
        check_mem(32'h8, 32'h3, "sw");
        // Test 6 & 7
        check_reg(12, 32'hFFFF_FFFB, "branch not taken");
        check_reg(13, 32'h2, "branch setup");
        check_reg(14, 32'h0, "skipped by branch");
        check_reg(15, 32'h6, "branch target");
        // Test 8
        check_reg(16, 32'h4C, "jal return address");
        check_reg(17, 32'h0, "skipped by jal");
        check_reg(18, 32'h7, "jal target");
        // Test 9
        check_reg(19, 32'hFFFF_FFFF, "sub");
        check_reg(20, 32'h0, "and");
        check_reg(21, 32'h3, "or");
        // Test 10
        check_reg(22, 32'h8, "lw");
        check_reg(23, 32'h8, "lw");
        check_reg(24, 32'h10, "add after two loads");
        // Test 11
        check_reg(25, 32'h77, "addi");
        check_mem(32'h10, 32'h77, "store data forward");
        // Test 12
        check_reg(26, jalr_pc + 4, "jalr return address");
        check_reg(28, 32'h9, "jalr target");
        // Test 12 & 13
        check_reg(27, 32'h0, "skipped by jalr / branch");
        // Test 13
        check_reg(30, 32'h0, "wrong-path jalr not executed");
        check_reg(31, 32'hD, "branch target over jalr");
        // Test 14
        check_reg(0, 32'h0, "x0 not writable");
        check_mem(32'h20, 32'h0, "x0 never forwarded (EX/MEM)");
        check_mem(32'h2C, 32'h0, "x0 never forwarded (MEM/WB)");
        // Test 15
        check_mem(32'h24, 32'h7FF, "imm 2047");
        check_mem(32'h28, 32'hFFFF_F800, "imm -2048");
        // Test 16
        check_mem(32'h30, 32'h2, "forwarding priority rs1");
        check_mem(32'h34, 32'h4, "forwarding priority rs2");
        // Test 17
        check_mem(32'h38, 32'h12358000, "lui");
        // Test 18
        check_mem(32'h3C, auipc_pc + 32'h12345000, "auipc");
        // Test 19
        check_mem(32'h40, 32'h0800_0000, "sll");
        check_mem(32'h44, 32'h0000_0010, "srl");
        check_mem(32'h48, 32'hFFFF_FFF0, "sra");
        check_mem(32'h4C, 32'hFFFF_FFF8, "xor");
        check_mem(32'h50, 32'h0000_0030, "slli");
        check_mem(32'h54, 32'h0800_0000, "srli");
        check_mem(32'h58, 32'hF800_0000, "srai");
        check_mem(32'h5C, 32'hFFFF_FFFC, "xori");
        check_mem(32'h60, 32'h0000_0400, "addi 1024");
        // Test 20a
        check_mem(32'h64, 32'h0, "blt taken");
        check_mem(32'h68, 32'h1, "bge not taken");
        check_mem(32'h6C, 32'h1, "bltu not taken");
        check_mem(32'h70, 32'h0, "bgeu taken");
        check_mem(32'h74, 32'h0, "blt overflow taken");
        check_mem(32'h78, 32'h1, "slt");
        check_mem(32'h7C, 32'h0, "sltu");
        check_mem(32'h80, 32'h1, "slti");
        check_mem(32'h84, 32'h1, "sltiu");
        // Test 20b
        check_mem(32'h88, 32'h1, "blt equal not taken");
        check_mem(32'h8C, 32'h0, "bge equal taken");
        check_mem(32'h90, 32'h0, "bltu taken");
        check_mem(32'h94, 32'h1, "bgeu not taken");
        check_mem(32'h98, 32'h0, "bgeu equal taken");
        // Test 21
        check_mem(32'hA4, 32'hFFFF_FF80, "lb sign 1");
        check_mem(32'hA8, 32'h0000_0080, "lbu");
        check_mem(32'hAC, 32'h0000_007F, "lb sign 0");
        check_mem(32'hB0, 32'hFFFF_80FF, "lh sign 1");
        check_mem(32'hB4, 32'h0000_7F01, "lhu");
        check_mem(32'hC8, 32'h0000_80FF, "lhu sign 1");
        check_mem(32'hC0, 32'hDEAD_CDEF, "sb byte 1");
        check_mem(32'hC4, 32'hABCD_BEEF, "sh bytes 3:2");
        // Test 22
        check_mem(32'h9C, 32'h0, "wrong-path jal no rd write");
        check_mem(32'hB8, 32'h1, "branch target over jal");
        // Test 23
        check_mem(32'hBC, 32'd29, "addi imm = lw rd");
        check(stalls_at_no_stall_pc,  0, "stalls: addi imm[4:0] = lw rd");
        check(stalls_at_one_stall_pc, 1, "stalls: real load-use");
        // Test 24
        check_mem(32'hCC, 32'hDEAD_BEEF, "wrong-path store behind jal");
        check_mem(32'hD0, 32'hDEAD_BEEF, "wrong-path store, second");
        // Test 25
        check_mem(32'hD4, 32'h5, "load-use behind taken branch");
        // Test 26
        check_mem(32'hD8, 32'd6, "forward EX/MEM + EX/MEM");
        check_mem(32'hDC, 32'd7, "forward EX/MEM - MEM/WB");
        check_mem(32'hE0, -32'd8, "forward MEM/WB - EX/MEM");
        check_mem(32'hE4, 32'd16, "forward MEM/WB + MEM/WB");
        // Test 27
        check_mem(32'hE8, 32'h1, "bne equal not taken");
        check_mem(32'hEC, 32'h0, "bne less taken");
        check_mem(32'hF0, 32'h0, "bne greater taken");
        check_mem(32'hF4, 32'h1, "beq greater not taken");
        check_mem(32'hF8, 32'h1, "blt greater not taken");
        check_mem(32'hFC, 32'h0, "bge greater taken");
        check_mem(32'h100, 32'h1, "bltu equal not taken");
        // Test 28
        check_mem(32'h104, 32'hFFFF_FFFA, "ori");
        check_mem(32'h108, 32'h50, "andi");
        check_mem(32'h10C, 32'h5A, "fence does not write rd");
        // Test 29
        check_mem(32'h118, 32'd29, "load from a loaded address");
        check_mem(32'h120, 32'h1, "store to a loaded address");
        check_mem(32'h128, 32'h0, "branch on a loaded rs1");
        check_mem(32'h12C, 32'h0, "branch on a loaded rs2");
        check_mem(32'h130, 32'h2, "jalr to a loaded address");
        // Test 30
        check_mem(32'h134, 32'h2, "jalr on a return address");
        check_mem(32'h138, saved_link, "store a return address");
        check_mem(32'h13C, saved_link, "load base = return address");
        check_mem(32'h140, 32'h2, "store base = return address");
        check_mem(32'h144, 32'h0, "branch on a return address, rs1");
        check_mem(32'h148, 32'h0, "branch on a return address, rs2");
    endtask

    // ==================================== Main ====================================
    initial begin
        $display("================= 5-Stage Pipelined CPU Testbench ==================");

        // Hold reset for a few cycles, then load after the memories' own initial blocks
        repeat (2) @(posedge clk);
        load_program();
        $display("[INFO] Loaded %0d instructions, halt at PC 0x%h", n_inst, halt_pc);

        @(negedge clk);
        reset = 0;

        wait (halted || pc_escaped || cycles >= MAX_CYCLES);
        if (!halted && !pc_escaped) begin
            $display("[FAIL] Timeout: halt not reached after %0d cycles", MAX_CYCLES);
            test_failed++;
        end

        $display("\n=== Results ===");
        check_results();

        $display("\n=== Performance ===");
        $display("Cycles       : %0d (includes 4-cycle pipeline fill)", cycles);
        $display("Retired      : %0d", retired);
        $display("CPI          : %0.2f", real'(cycles) / retired);
        $display("Stall cycles : %0d", stall_cycles);
        $display("Flush cycles : %0d", flush_cycles);

        $display("\n=== Summary: %0d passed, %0d failed ===", test_passed, test_failed);
        if (test_failed != 0) $fatal(1, "Pipelined CPU tests failed");
        $display("ALL TESTS PASSED");
        $finish;
    end

endmodule
