// Functional coverage of cpu.v, bound like the assertions in dv/sva: did the tests create the situations
// that are hard for the pipeline? `make cov` runs all tests with it and prints the bins.
//
// In a cross, Verilator 5.053 ignores ignore_bins (only a COVERIGN warning) and counts impossible
// combinations as holes. So a combination is one coverpoint over all its signals, with a bin for each case.
module cpu_cov (
    input logic clk,
    input logic reset,
    input logic stall,                // load-use: the instruction in ID has to wait one cycle
    input logic jump_taken_ex,        // there is a jump in EX
    input logic branch_condition_met, // the branch in MEM is taken
    input logic id_ex_valid,          // there is an instruction in EX, not a bubble
    input logic [1:0] forward_a,      // where EX takes rs1 and rs2 from
    input logic [1:0] forward_b,
    input logic id_ex_branch,         // the instruction in EX is a conditional branch
    input logic [2:0] id_ex_funct3,   // which one
    input logic [31:0] alu_a_fwd,     // rs1 and rs2 in EX, after forwarding
    input logic [31:0] alu_b_fwd,
    input logic mem_wb_valid,         // the instruction in WB retires
    input logic [31:0] mem_wb_instruction
);
    // What wants to change the normal flow in this cycle. When two do, one must win.
    covergroup cg_control;
        control: coverpoint {stall, branch_condition_met, jump_taken_ex} {
            bins none         = {3'b000};
            bins jump         = {3'b001};
            bins branch       = {3'b010};
            bins branch_jump  = {3'b011}; // the jump is on the wrong path
            bins stall        = {3'b100};
            bins stall_branch = {3'b110}; // the load-use pair is on the wrong path
            // Impossible: a stall needs a load in EX, a jump needs JAL or JALR there. Stops the simulation.
            illegal_bins stall_jump = {3'b101, 3'b111};
        }
    endgroup

    // Where EX really took the two operands from: the choice of the core, right or wrong. A missing forward counts
    // as no_fwd here; which dependencies the programs contain is in cg_depend. Only instructions whose result counts: a
    // bubble keeps old register numbers that can still match, and a taken branch in MEM flushes EX.
    covergroup cg_forward;
        rs1: coverpoint forward_a {
            bins no_fwd = {2'b00};
            bins mem_wb = {2'b01};
            bins ex_mem = {2'b10};
            illegal_bins unused = {2'b11};
        }
        rs2: coverpoint forward_b {
            bins no_fwd = {2'b00};
            bins mem_wb = {2'b01};
            bins ex_mem = {2'b10};
            illegal_bins unused = {2'b11};
        }
        rs1_x_rs2: cross rs1, rs2;
    endgroup

    // What each branch compares. Taken or not taken is not enough: a BGE that is really "greater than" is
    // wrong only for equal operands, and a BLT that is really BLTU only if the two comparisons disagree.
    logic less_signed, less_unsigned;
    logic [1:0] order; // as the branch itself sees it: BLTU and BGEU have funct3[1] = 1
    assign less_signed   = $signed(alu_a_fwd) < $signed(alu_b_fwd);
    assign less_unsigned = alu_a_fwd < alu_b_fwd;
    assign order = {alu_a_fwd == alu_b_fwd, id_ex_funct3[1] ? less_unsigned : less_signed};

    covergroup cg_branch;
        branch: coverpoint id_ex_funct3 {
            bins beq  = {3'b000};
            bins bne  = {3'b001};
            bins blt  = {3'b100};
            bins bge  = {3'b101};
            bins bltu = {3'b110};
            bins bgeu = {3'b111};
        }
        order: coverpoint order {
            bins greater = {2'b00};
            bins less    = {2'b01};
            bins equal   = {2'b10};
        }
        branch_x_order: cross branch, order;
        // Signed and unsigned give different answers: the top bits of rs1 and rs2 differ
        signs_differ: coverpoint id_ex_funct3 iff (less_signed != less_unsigned) {
            bins blt  = {3'b100};
            bins bge  = {3'b101};
            bins bltu = {3'b110};
            bins bgeu = {3'b111};
        }
    endgroup

    // Every instruction of RV32I that the core supports (all but ECALL and EBREAK). Sampled in WB, because an
    // instruction that gets there retires; in an earlier stage it may still be flushed.
    // {instruction[30], funct3, opcode}. Bit 30 separates ADD/SUB and SRL/SRA; elsewhere it can be immediate.
    // Bin names are in capitals because `and`, `or` and `xor` are keywords.
    covergroup cg_instruction;
        instruction: coverpoint {mem_wb_instruction[30], mem_wb_instruction[14:12], mem_wb_instruction[6:0]} {
            wildcard bins LUI   = {11'b?_???_0110111};
            wildcard bins AUIPC = {11'b?_???_0010111};
            wildcard bins JAL   = {11'b?_???_1101111};
            wildcard bins JALR  = {11'b?_000_1100111};
            wildcard bins BEQ   = {11'b?_000_1100011};
            wildcard bins BNE   = {11'b?_001_1100011};
            wildcard bins BLT   = {11'b?_100_1100011};
            wildcard bins BGE   = {11'b?_101_1100011};
            wildcard bins BLTU  = {11'b?_110_1100011};
            wildcard bins BGEU  = {11'b?_111_1100011};
            wildcard bins LB    = {11'b?_000_0000011};
            wildcard bins LH    = {11'b?_001_0000011};
            wildcard bins LW    = {11'b?_010_0000011};
            wildcard bins LBU   = {11'b?_100_0000011};
            wildcard bins LHU   = {11'b?_101_0000011};
            wildcard bins SB    = {11'b?_000_0100011};
            wildcard bins SH    = {11'b?_001_0100011};
            wildcard bins SW    = {11'b?_010_0100011};
            wildcard bins ADDI  = {11'b?_000_0010011};
            wildcard bins SLTI  = {11'b?_010_0010011};
            wildcard bins SLTIU = {11'b?_011_0010011};
            wildcard bins XORI  = {11'b?_100_0010011};
            wildcard bins ORI   = {11'b?_110_0010011};
            wildcard bins ANDI  = {11'b?_111_0010011};
            wildcard bins SLLI  = {11'b0_001_0010011};
            wildcard bins SRLI  = {11'b0_101_0010011};
            wildcard bins SRAI  = {11'b1_101_0010011};
            wildcard bins ADD   = {11'b0_000_0110011};
            wildcard bins SUB   = {11'b1_000_0110011};
            wildcard bins SLL   = {11'b0_001_0110011};
            wildcard bins SLT   = {11'b0_010_0110011};
            wildcard bins SLTU  = {11'b0_011_0110011};
            wildcard bins XOR   = {11'b0_100_0110011};
            wildcard bins SRL   = {11'b0_101_0110011};
            wildcard bins SRA   = {11'b1_101_0110011};
            wildcard bins OR    = {11'b0_110_0110011};
            wildcard bins AND   = {11'b0_111_0110011};
            wildcard bins FENCE = {11'b?_000_0001111};
        }
    endgroup

    // Which dependencies the programs contain: who reads a register, what wrote it, how many cycles apart.
    // Worked out from the retired instructions alone, not from forward_a/b or stall, so a wrong core cannot
    // hide a dependency. A cross without the reader hid that no loaded value was ever used as an address.
    localparam logic [6:0] OP = 7'h33, OP_IMM = 7'h13, LOAD = 7'h03, STORE = 7'h23, BRANCH = 7'h63,
                           JALR = 7'h67, JAL = 7'h6F, FENCE = 7'h0F;

    // The last three cycles of WB, [1] is the cycle before this one. They hold what the three stages in
    // front of the reader (EX/MEM, MEM/WB, register file) held when it was in EX.
    logic [3:1]      past_valid;  // an instruction retired, not a bubble
    logic [3:1][6:0] past_opcode;
    logic [3:1][4:0] past_rd;     // x0: writes nothing
    logic [6:0] wb_opcode;
    logic [4:0] wb_rd;
    assign wb_opcode = mem_wb_instruction[6:0];
    assign wb_rd = wb_opcode inside {STORE, BRANCH, FENCE} ? 5'd0 : mem_wb_instruction[11:7];

    always_ff @(posedge clk) begin
        if (reset) begin
            past_valid <= '0;
        end else begin
            past_valid  <= {past_valid[2:1], mem_wb_valid};
            past_opcode <= {past_opcode[2:1], wb_opcode};
            past_rd     <= {past_rd[2:1], wb_rd};
        end
    end

    typedef enum logic [2:0] {
        NONE,                     // x0, or written longer ago
        ALU_1, ALU_2, ALU_3,      // the number is the distance in cycles; ALU includes LUI and AUIPC
        LOAD_STALL,               // distance 2 with a bubble in between: the reader was right behind the load
        LOAD_2, LOAD_3,           // the same distances without a stall
        LINK_3                    // return address of a jump, read by the instruction at its target
    } writer_t;
    // No bins for a load at distance 1 (a_load_use forbids it) and a link at 1 or 2 (a_jump_flushes: two bubbles)

    // Who wrote register r last. The nearest one counts, an older value is dead.
    function automatic writer_t writer_of(logic [4:0] r);
        for (int d = 1; d <= 3; d++) begin
            if (r != 5'd0 && past_valid[d] && past_rd[d] == r) begin
                if (past_opcode[d] == LOAD) return d == 3 ? LOAD_3 : d == 2 && !past_valid[1] ? LOAD_STALL : d == 2 ? LOAD_2 : NONE;
                if (past_opcode[d] inside {JAL, JALR}) return d == 3 ? LINK_3 : NONE;
                return d == 1 ? ALU_1 : d == 2 ? ALU_2 : ALU_3;
            end
        end
        return NONE;
    endfunction

    writer_t rs1_writer, rs2_writer;
    always_comb begin
        rs1_writer = writer_of(mem_wb_instruction[19:15]);
        rs2_writer = writer_of(mem_wb_instruction[24:20]);
    end

    covergroup cg_depend;
        // The instructions that read rs1 / rs2; the others have no bin
        rs1_reader: coverpoint wb_opcode {
            bins op         = {OP};
            bins op_imm     = {OP_IMM};
            bins load_base  = {LOAD};
            bins store_base = {STORE};
            bins branch     = {BRANCH};
            bins jalr       = {JALR};
        }
        rs2_reader: coverpoint wb_opcode {
            bins op         = {OP};
            bins store_data = {STORE};
            bins branch     = {BRANCH};
        }
        rs1_writer: coverpoint rs1_writer {
            bins alu_1 = {ALU_1}; bins alu_2 = {ALU_2}; bins alu_3 = {ALU_3};
            bins load_stall = {LOAD_STALL}; bins load_2 = {LOAD_2}; bins load_3 = {LOAD_3};
            bins link_3 = {LINK_3};
        }
        rs2_writer: coverpoint rs2_writer {
            bins alu_1 = {ALU_1}; bins alu_2 = {ALU_2}; bins alu_3 = {ALU_3};
            bins load_stall = {LOAD_STALL}; bins load_2 = {LOAD_2}; bins load_3 = {LOAD_3};
            bins link_3 = {LINK_3};
        }
        rs1: cross rs1_reader, rs1_writer;
        rs2: cross rs2_reader, rs2_writer;
    endgroup

    cg_control control_cov = new;
    cg_forward forward_cov = new;
    cg_branch  branch_cov  = new;
    cg_instruction instruction_cov = new;
    cg_depend  depend_cov  = new;

    // Sampled by hand, not with `covergroup ... @(posedge clk)`: Verilator 5.053 then samples after the
    // registers have changed, and can mix new registers with old combinational values.
    always @(posedge clk) begin
        if (!reset) begin
            control_cov.sample();
            if (id_ex_valid && !branch_condition_met) begin
                forward_cov.sample();
                if (id_ex_branch) branch_cov.sample();
            end
            if (mem_wb_valid) begin
                instruction_cov.sample();
                depend_cov.sample();
            end
        end
    end
endmodule

bind cpu cpu_cov cov (.*);
