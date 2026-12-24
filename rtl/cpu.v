module cpu #(
    parameter logic [31:0] RESET_PC      = 32'h0, // first instruction fetched after reset
    parameter int          MEM_ADDR_BITS = 13     // each memory holds 2^MEM_ADDR_BITS bytes
)(
    input clk,
    input reset
);
    // Parameter for opcodes
    parameter OPCODE_LOAD   = 7'b0000011; // Load instructions
    parameter OPCODE_STORE  = 7'b0100011; // Store instructions
    parameter OPCODE_ARITH  = 7'b0010011; // Arithmetic instructions
    parameter OPCODE_BRANCH = 7'b1100011; // Branch instructions
    parameter OPCODE_JAL    = 7'b1101111; // JAL instruction
    parameter OPCODE_JALR   = 7'b1100111; // JALR instruction
    parameter OPCODE_LUI    = 7'b0110111; // Less Immediate Upper Immediate
    parameter OPCODE_AUIPC  = 7'b0010111; // Add Upper Immediate to pc_jalr
    parameter OPCODE_R_TYPE = 7'b0110011; // R-type instructions

    // Signals used before the stage that drives them (declared first for strict SV tools)
    logic        stall; // Stall signal (hazard detection unit)
    logic [31:0] alu_a, alu_b; // ALU inputs
    logic [1:0]  forward_a, forward_b; // Forwarding control signals
    logic [31:0] alu_a_fwd, alu_b_fwd; // Forwarded ALU inputs
    logic [31:0] rd_data_wb; // Data to write back to register

    // ==================================== Pipeline Registers ====================================
    // IF/ID Pipeline Register
    logic [31:0] if_id_pc;
    logic [31:0] if_id_instruction;
    logic [31:0] if_id_pc_plus4;
    logic        if_id_valid;

    // ID/EX Pipeline Register
    logic [31:0] id_ex_pc;
    logic [31:0] id_ex_instruction;
    logic [31:0] id_ex_rs1_data;
    logic [31:0] id_ex_rs2_data;
    logic [31:0] id_ex_imm;
    logic [31:0] id_ex_pc_plus4;
    logic        id_ex_valid;

    logic        id_ex_alu_src;
    logic        id_ex_mem_to_reg;
    logic        id_ex_mem_read_enable;
    logic        id_ex_mem_write_enable;
    logic  [1:0] id_ex_alu_op;
    logic        id_ex_branch;
    logic  [2:0] id_ex_funct3;
    logic  [6:0] id_ex_funct7; // For distinguishing ADD/SUB
    logic  [6:0] id_ex_opcode;
    logic  [4:0] id_ex_rs1_addr;
    logic  [4:0] id_ex_rs2_addr;
    logic  [4:0] id_ex_rd_addr;
    logic        id_ex_reg_write_enable;

    // EX/MEM Pipeline Register
    logic [31:0] ex_mem_pc_branch;
    logic [31:0] ex_mem_alu_result;
    logic [31:0] ex_mem_rs2_data; // For store instruction
    logic [31:0] ex_mem_pc_plus4;
    logic [31:0] ex_mem_instruction;
    logic        ex_mem_valid;

    logic        ex_mem_zero;
    logic        ex_mem_branch;
    logic        ex_mem_mem_read_enable;
    logic        ex_mem_mem_write_enable;
    logic        ex_mem_mem_to_reg;
    logic [6:0]  ex_mem_opcode;
    logic [4:0]  ex_mem_rd_addr;
    logic        ex_mem_reg_write_enable;
    logic [2:0]  ex_mem_funct3;

    // MEM/WB Pipeline Register
    logic [31:0] mem_wb_alu_result;
    logic [31:0] mem_wb_mem_rdata;
    logic [6:0]  mem_wb_opcode;
    logic        mem_wb_mem_to_reg;
    logic [4:0]  mem_wb_rd_addr;
    logic        mem_wb_reg_write_enable;
    logic [31:0] mem_wb_pc_plus4;
    // Retirement trace only: read by the testbench, not by the pipeline
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] mem_wb_instruction;
    logic [31:0] mem_wb_rs2_data;          // store data
    logic        mem_wb_mem_write_enable;  // the retiring instruction is a store
    /* verilator lint_on UNUSEDSIGNAL */
    logic        mem_wb_valid;

    // ==================================== IF Stage ====================================
    logic [31:0] pc; // Program counter
    logic [31:0] pc_plus4; // PC + 4 for next instruction fetch
    logic [31:0] pc_next; // Next program counter
    logic [31:0] instruction; // Current instruction
    logic        flush; // Flush signal

    assign pc_plus4 = pc + 32'd4;

    // Jump in EX Stage
    logic        jump_taken_ex;
    logic [31:0] jump_target_ex;

    always_comb begin
        jump_taken_ex = 1'b0;
        jump_target_ex = 32'b0;

        if (id_ex_valid) begin
            if(id_ex_opcode == OPCODE_JAL) begin
                jump_taken_ex = 1'b1;
                jump_target_ex = id_ex_pc + id_ex_imm;
            end else if (id_ex_opcode == OPCODE_JALR) begin
                jump_taken_ex = 1'b1;
                jump_target_ex = (alu_a + id_ex_imm) & ~32'b1;
            end
        end
    end

    // Branch logic in MEM stage
    logic branch_condition_met;
    always_comb begin
        branch_condition_met = 1'b0;
        if (ex_mem_valid && ex_mem_branch) begin
            case (ex_mem_funct3)
                3'b000: branch_condition_met = ex_mem_zero; // BEQ: branch if equal
                3'b001: branch_condition_met = ~ex_mem_zero; // BNE: branch if not equal
                3'b100: branch_condition_met = ex_mem_alu_result[0]; // BLT: branch if less than
                3'b101: branch_condition_met = ~ex_mem_alu_result[0]; // BGE: branch if greater or equal
                3'b110: branch_condition_met = ex_mem_alu_result[0]; // BLTU: branch if less than unsigned
                3'b111: branch_condition_met = ~ex_mem_alu_result[0]; // BGEU: branch if greater or equal unsigned
                default: branch_condition_met = 1'b0;
            endcase
        end
    end

    assign flush = jump_taken_ex || branch_condition_met;

    // PC logic
    // A taken branch in MEM is older than a jump in EX, so it wins (the jump is on the wrong path)
    always_comb begin
        if (branch_condition_met) begin
            pc_next = ex_mem_pc_branch;
        end else if (jump_taken_ex) begin
            pc_next = jump_target_ex;
        end else if (stall) begin
            pc_next = pc; // Hold the PC value during stall
        end else begin
            pc_next = pc_plus4; // Default: PC + 4
        end
    end

    // PC update
    always_ff @(posedge clk) begin
        if (reset) begin
            pc <= RESET_PC;
        end else begin
            pc <= pc_next; // Update PC
        end
    end

    // Instantiate the instruction memory
    memory #(.ADDR_BITS(MEM_ADDR_BITS)) instruction_memory(
        .clk(clk),
        .mem_read(1'b1), // Instruction memory is read-only
        .mem_write(1'b0), // No write operation for instruction memory
        .addr(pc),
        .wdata(32'b0), // No write data for instruction memory
        .wstrb(4'b0000), // No write strobe for instruction memory
        .rdata(instruction) // Read instruction
    );

    // IF/ID Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset || flush) begin
            if_id_pc <= 32'b0;
            if_id_instruction <= 32'b0;
            if_id_pc_plus4 <= 32'b0;
            if_id_valid <= 1'b0;
        end else if (!stall) begin
            if_id_pc <= pc;
            if_id_instruction <= instruction;
            if_id_pc_plus4 <= pc_plus4;
            if_id_valid <= 1'b1;
        end
        // If stall, hold the values (do not update)
    end

    // ==================================== ID Stage ====================================

    logic [4:0]  rs1_addr, rs2_addr, rd_addr; // Register addresses
    logic        uses_rs1, uses_rs2; // Whether the instruction really reads rs1 / rs2
    logic [31:0] rs1_data, rs2_data; // Register file data
    logic [31:0] imm; // Immediate values
    logic [6:0]  opcode;
    logic [2:0]  funct3;
    logic [6:0]  funct7; // Instruction funct7

    // Control signals
    logic        alu_src; // ALU source 2 select (0: register, 1: immediate)
    logic        mem_to_reg; // Memory to register signal (0: ALU result, 1: Memory data)
    logic        reg_write_enable; // Register write enable, control signal
    logic        mem_read_enable; // Data memory read enable, control signal
    logic        mem_write_enable; // Data memory write enable, control signal
    logic        branch;  // Branch signal
    logic  [1:0] alu_op; // ALU operation type

    // Instruction decode
    assign opcode = if_id_instruction[6:0];
    assign rd_addr = if_id_instruction[11:7];
    assign funct3 = if_id_instruction[14:12];
    // Only R/S/B have an rs2 field, and U-type and JAL have no rs1 field: in those instructions the bits
    // are immediate. Forcing an unused address to x0 keeps it out of the load-use stall, forwarding
    // and the register read in one place (x0 never stalls, is never forwarded, and reads 0).
    assign uses_rs1 = (opcode == OPCODE_R_TYPE) || (opcode == OPCODE_ARITH) || (opcode == OPCODE_LOAD) ||
                      (opcode == OPCODE_STORE)  || (opcode == OPCODE_BRANCH) || (opcode == OPCODE_JALR);
    assign uses_rs2 = (opcode == OPCODE_R_TYPE) || (opcode == OPCODE_STORE) || (opcode == OPCODE_BRANCH);
    assign rs1_addr = uses_rs1 ? if_id_instruction[19:15] : 5'd0;
    assign rs2_addr = uses_rs2 ? if_id_instruction[24:20] : 5'd0;
    assign funct7 = if_id_instruction[31:25];

    // Immediate generation (I-type, S-type, B-type, U-type, J-type)
    always_comb begin
        case (opcode)
            OPCODE_LOAD, OPCODE_ARITH, OPCODE_JALR: // I-type (load, arithmetic, JALR)
                imm = {{21{if_id_instruction[31]}}, if_id_instruction[30:20]};
            OPCODE_STORE: // S-type (store)
                imm = {{21{if_id_instruction[31]}}, if_id_instruction[30:25], if_id_instruction[11:7]};
            OPCODE_BRANCH: // B-type (branch)
                imm = {{20{if_id_instruction[31]}}, if_id_instruction[7], if_id_instruction[30:25], if_id_instruction[11:8], 1'b0};
            OPCODE_LUI, OPCODE_AUIPC: // U-type (LUI, AUIPC)
                imm = {if_id_instruction[31:12], 12'b0};
            OPCODE_JAL: // J-type (JAL)
                imm = {{12{if_id_instruction[31]}}, if_id_instruction[19:12], if_id_instruction[20], if_id_instruction[30:21], 1'b0};
            default:
                imm = 32'b0;
        endcase
    end

    // Control unit
    always_comb begin
        // Default values
        alu_src = 1'b0;
        mem_to_reg = 1'b0;
        reg_write_enable = 1'b0;
        mem_read_enable = 1'b0;
        mem_write_enable = 1'b0;
        branch = 1'b0;
        alu_op = 2'b00;

        if(if_id_valid) begin
            case(opcode)
                OPCODE_LOAD: begin // Load instructions
                    alu_src = 1'b1; // Immediate
                    mem_to_reg = 1'b1; // Memory data to register
                    reg_write_enable = 1'b1; // Enable register write
                    mem_read_enable = 1'b1; // Enable memory read
                    alu_op = 2'b00; // ADD operation
                end
                OPCODE_STORE: begin // Store instructions
                    alu_src = 1'b1; // Immediate
                    mem_write_enable = 1'b1; // Enable memory write
                    alu_op = 2'b00; // ADD operation
                end
                OPCODE_ARITH: begin // I-type arithmetic instructions
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b10; // R-type arithmetic
                end
                OPCODE_R_TYPE: begin // R-type arithmetic instructions
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b10; // R-type arithmetic
                end
                OPCODE_BRANCH: begin // Branch instructions
                    branch = 1'b1; // Enable branch
                    alu_op = 2'b01; // SUB operation
                end
                OPCODE_JAL: begin // JAL instruction
                    reg_write_enable = 1'b1; // Enable register write
                end
                OPCODE_JALR: begin // JALR instruction
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b00; // ADD operation
                end
                OPCODE_LUI: begin // LUI instruction
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b00; // ADD operation (to pass immediate)
                end
                OPCODE_AUIPC: begin // AUIPC instruction
                    alu_src = 1'b1; // Immediate
                    reg_write_enable = 1'b1; // Enable register write
                    alu_op = 2'b00; // ADD operation (to add immediate to PC)
                end
                default: begin
                end
            endcase
        end
    end

    // Instantiate the register file
    register_file register_file_init(
        .clk(clk),
        .we(mem_wb_valid && mem_wb_reg_write_enable), // Write enable from WB stage
        .raddr1(rs1_addr),
        .raddr2(rs2_addr),
        .waddr(mem_wb_rd_addr),
        .wdata(rd_data_wb), // Data to write back to register
        .rdata1(rs1_data),
        .rdata2(rs2_data)
    );

    // ID/EX Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset) begin
            id_ex_pc <= 32'b0;
            id_ex_instruction <= 32'b0;
            id_ex_rs1_data <= 32'b0;
            id_ex_rs2_data <= 32'b0;
            id_ex_imm <= 32'b0;
            id_ex_rs1_addr <= 5'b0;
            id_ex_rs2_addr <= 5'b0;
            id_ex_rd_addr <= 5'b0;
            id_ex_pc_plus4 <= 32'b0;
            id_ex_funct3 <= 3'b000;
            id_ex_funct7 <= 7'b0000000;
            id_ex_opcode <= 7'b0000000;

            // Control signals reset
            id_ex_valid <= 1'b0;
            id_ex_alu_src <= 1'b0;
            id_ex_mem_to_reg <= 1'b0;
            id_ex_mem_read_enable <= 1'b0;
            id_ex_mem_write_enable <= 1'b0;
            id_ex_alu_op <= 2'b00;
            id_ex_branch <= 1'b0;
            id_ex_reg_write_enable <= 1'b0;
        end else if (stall || flush) begin
            id_ex_valid <= 1'b0;
            id_ex_alu_src <= 1'b0;
            id_ex_mem_to_reg <= 1'b0;
            id_ex_mem_read_enable <= 1'b0;
            id_ex_mem_write_enable <= 1'b0;
            id_ex_alu_op <= 2'b00;
            id_ex_branch <= 1'b0;
            id_ex_reg_write_enable <= 1'b0;
        end else begin
            id_ex_pc <= if_id_pc;
            id_ex_instruction <= if_id_instruction;
            id_ex_rs1_data <= rs1_data;
            id_ex_rs2_data <= rs2_data;
            id_ex_imm <= imm;
            id_ex_rs1_addr <= rs1_addr;
            id_ex_rs2_addr <= rs2_addr;
            id_ex_rd_addr <= rd_addr;
            id_ex_pc_plus4 <= if_id_pc_plus4;
            id_ex_funct3 <= funct3;
            id_ex_funct7 <= funct7;
            id_ex_opcode <= opcode;

            // Control signals update
            id_ex_valid <= if_id_valid;
            id_ex_alu_src <= alu_src;
            id_ex_mem_to_reg <= mem_to_reg;
            id_ex_mem_read_enable <= mem_read_enable;
            id_ex_mem_write_enable <= mem_write_enable;
            id_ex_alu_op <= alu_op;
            id_ex_branch <= branch;
            id_ex_reg_write_enable <= reg_write_enable;
        end
    end

    // -------------------------------- Hazard Detection Unit --------------------------------
    assign stall = id_ex_valid && id_ex_mem_read_enable &&
                   ((id_ex_rd_addr == rs1_addr) || (id_ex_rd_addr == rs2_addr)) && (id_ex_rd_addr != 0);

    // ==================================== EX Stage ====================================
    assign alu_a = (id_ex_opcode == OPCODE_AUIPC) ? id_ex_pc : alu_a_fwd; // AUIPC own PC, otherwise forwarded rs1
    assign alu_b = id_ex_alu_src ? id_ex_imm : alu_b_fwd; // After forwarding

    logic [3:0]  alu_control; // ALU control signal
    logic [31:0] alu_result; // ALU result
    logic        alu_zero; // ALU zero flag

    logic [31:0] pc_branch; // Branch target address
    assign pc_branch = id_ex_pc + id_ex_imm;

    // ALU control logic
    always_comb begin
        case (id_ex_alu_op)
            2'b00: alu_control = 4'b0010; // ADD for load/store
            2'b01: begin // Branch: compare in the ALU
                case (id_ex_funct3)
                    3'b100, 3'b101: alu_control = 4'b0111; // BLT/BGE: SLT
                    3'b110, 3'b111: alu_control = 4'b0101; // BLTU/BGEU: SLTU
                    default:        alu_control = 4'b0110; // BEQ/BNE: SUB, use zero
                endcase
            end
            2'b10: begin // R-type or I-type arithmetic
                case (id_ex_funct3)
                    3'b000: alu_control = (id_ex_funct7 == 7'b0100000) && (id_ex_opcode == OPCODE_R_TYPE) ? 4'b0110 : 4'b0010; // ADD/SUB
                    3'b001: alu_control = 4'b1000; // SLL
                    3'b111: alu_control = 4'b0000; // AND
                    3'b110: alu_control = 4'b0001; // OR
                    3'b010: alu_control = 4'b0111; // SLT
                    3'b011: alu_control = 4'b0101; // SLTU
                    3'b100: alu_control = 4'b0011; // XOR
                    3'b101: alu_control = (id_ex_funct7 == 7'b0100000) ? 4'b1010 : 4'b1001; // SRL/SRA
                    default: alu_control = 4'b0000; // Unreachable: all 8 funct3 values are listed
                endcase
            end
            default: alu_control = 4'b0000; // Unreachable: the decoder never sets alu_op = 2'b11
        endcase
    end

    // Instantiate the ALU
    alu alu_inst(
        .a(alu_a),
        .b(alu_b),
        .alu_control(alu_control),
        .result(alu_result),
        .zero(alu_zero)
    );

    // EX/MEM Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset) begin
            ex_mem_pc_branch <= 32'b0;
            ex_mem_alu_result <= 32'b0;
            ex_mem_rs2_data <= 32'b0;
            ex_mem_zero <= 1'b0;
            ex_mem_rd_addr <= 5'b0;
            ex_mem_pc_plus4 <= 32'b0;
            ex_mem_instruction <= 32'b0;

            ex_mem_valid <= 1'b0;
            ex_mem_branch <= 1'b0;
            ex_mem_mem_read_enable <= 1'b0;
            ex_mem_mem_write_enable <= 1'b0;
            ex_mem_mem_to_reg <= 1'b0;
            ex_mem_opcode <= 7'b0000000;
            ex_mem_reg_write_enable <= 1'b0;
        end else if (branch_condition_met) begin
            // Taken branch in MEM: the instruction in EX is on the wrong path, insert a bubble
            ex_mem_valid <= 1'b0;
            ex_mem_branch <= 1'b0;
            ex_mem_mem_read_enable <= 1'b0;
            ex_mem_mem_write_enable <= 1'b0;
            ex_mem_reg_write_enable <= 1'b0;
        end else begin
            ex_mem_pc_branch <= pc_branch;
            ex_mem_alu_result <= alu_result;
            ex_mem_rs2_data <= alu_b_fwd; // Store data must be the forwarded rs2
            ex_mem_zero <= alu_zero;
            ex_mem_rd_addr <= id_ex_rd_addr;
            ex_mem_pc_plus4 <= id_ex_pc_plus4;
            ex_mem_instruction <= id_ex_instruction;

            ex_mem_valid <= id_ex_valid;
            ex_mem_branch <= id_ex_branch;
            ex_mem_mem_read_enable <= id_ex_mem_read_enable;
            ex_mem_mem_write_enable <= id_ex_mem_write_enable;
            ex_mem_mem_to_reg <= id_ex_mem_to_reg;
            ex_mem_opcode <= id_ex_opcode;
            ex_mem_reg_write_enable <= id_ex_reg_write_enable;
            ex_mem_funct3 <= id_ex_funct3;
        end
    end

    // -------------------------------- Forwarding Unit --------------------------------
    // Forwarding logic for ALU operand A
    always_comb begin
        if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr)) begin
            forward_a = 2'b10; // Forward from EX/MEM
        end else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs1_addr) &&
        !(ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs1_addr))) begin
            forward_a = 2'b01; // Forward from MEM/WB
        end else begin
            forward_a = 2'b00; // No forwarding
        end
    end

    // Forwarding logic for ALU operand B
    always_comb begin
        if (ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs2_addr)) begin
            forward_b = 2'b10; // Forward from EX/MEM
        end else if (mem_wb_valid && mem_wb_reg_write_enable && (mem_wb_rd_addr != 0) && (mem_wb_rd_addr == id_ex_rs2_addr) &&
        !(ex_mem_valid && ex_mem_reg_write_enable && (ex_mem_rd_addr != 0) && (ex_mem_rd_addr == id_ex_rs2_addr))) begin
            forward_b = 2'b01; // Forward from MEM/WB
        end else begin
            forward_b = 2'b00; // No forwarding
        end
    end

    // Mux for ALU operand A
    always_comb begin
        case (forward_a)
            2'b00: alu_a_fwd = id_ex_rs1_data; // No forwarding
            2'b01: alu_a_fwd = rd_data_wb; // Forward from MEM/WB
            2'b10: alu_a_fwd = ex_mem_alu_result; // Forward from EX/MEM
            default: alu_a_fwd = id_ex_rs1_data; // Default case
        endcase
    end

    // Mux for ALU operand B
    always_comb begin
        case (forward_b)
            2'b00: alu_b_fwd = id_ex_rs2_data; // No forwarding
            2'b01: alu_b_fwd = rd_data_wb; // Forward from MEM/WB
            2'b10: alu_b_fwd = ex_mem_alu_result; // Forward from EX/MEM
            default: alu_b_fwd = id_ex_rs2_data; // Default case
        endcase
    end

    // ==================================== MEM Stage ====================================
    logic [31:0] mem_rdata;   // Whole word read from memory
    logic [31:0] store_wdata; // rs2 copied onto every byte lane
    logic [3:0]  store_wstrb; // Which byte lanes the store writes
    logic [15:0] load_shifted; // Addressed byte/halfword moved down to bit 0
    logic [31:0] load_data;   // Sign/zero-extended load result

    // Store: funct3[1:0] gives the width (00 byte, 01 half, 10 word).
    // Copy the low byte/halfword onto every lane, then enable only the
    // addressed lane(s). Misaligned accesses are not supported.
    always_comb begin
        case (ex_mem_funct3[1:0])
            2'b00: begin // SB
                store_wdata = {4{ex_mem_rs2_data[7:0]}};
                store_wstrb = 4'b0001 << ex_mem_alu_result[1:0];
            end
            2'b01: begin // SH
                store_wdata = {2{ex_mem_rs2_data[15:0]}};
                store_wstrb = 4'b0011 << ex_mem_alu_result[1:0];
            end
            default: begin // SW
                store_wdata = ex_mem_rs2_data;
                store_wstrb = 4'b1111;
            end
        endcase
    end

    // Instantiate the data memory
    memory #(.ADDR_BITS(MEM_ADDR_BITS)) data_memory(
        .clk(clk),
        .mem_read(ex_mem_valid && ex_mem_mem_read_enable),
        .mem_write(ex_mem_valid && ex_mem_mem_write_enable), // wstrb only matters when this is 1
        .addr(ex_mem_alu_result),
        .wdata(store_wdata),
        .wstrb(store_wstrb),
        .rdata(mem_rdata)
    );

    // Load: shift the addressed byte/halfword down to bit 0, then extend.
    // Same as (mem_rdata >> 8*addr[1:0]), keeping only the low 16 bits LB/LH need.
    always_comb begin
        case (ex_mem_alu_result[1:0])
            2'b00:   load_shifted = mem_rdata[15:0];
            2'b01:   load_shifted = mem_rdata[23:8];
            2'b10:   load_shifted = mem_rdata[31:16];
            default: load_shifted = {8'b0, mem_rdata[31:24]}; // Only a byte fits here
        endcase
    end

    always_comb begin
        case (ex_mem_funct3)
            3'b000:  load_data = {{24{load_shifted[7]}},  load_shifted[7:0]};  // LB
            3'b000:  load_data = {{24{load_shifted[7]}},  load_shifted[7:0]};  // LB
            3'b001:  load_data = {{16{load_shifted[15]}}, load_shifted[15:0]}; // LH
            3'b100:  load_data = {24'b0, load_shifted[7:0]};                   // LBU
            3'b101:  load_data = {16'b0, load_shifted[15:0]};                  // LHU
            default: load_data = mem_rdata;                                    // LW
        endcase
    end

    // MEM/WB Pipeline Register Update
    always_ff @(posedge clk) begin
        if (reset) begin
            mem_wb_alu_result <= 32'b0;
            mem_wb_mem_rdata <= 32'b0;
            mem_wb_opcode <= 7'b0000000;
            mem_wb_mem_to_reg <= 1'b0;
            mem_wb_rd_addr <= 5'b0;
            mem_wb_reg_write_enable <= 1'b0;
            mem_wb_pc_plus4 <= 32'b0;
            mem_wb_instruction <= 32'b0;
            mem_wb_rs2_data <= 32'b0;
            mem_wb_mem_write_enable <= 1'b0;
            mem_wb_valid <= 1'b0;
        end else begin
            mem_wb_alu_result <= ex_mem_alu_result;
            mem_wb_mem_rdata <= load_data; // Already extended, so WB and MEM/WB forwarding see the final value
            mem_wb_opcode <= ex_mem_opcode;
            mem_wb_mem_to_reg <= ex_mem_mem_to_reg;
            mem_wb_rd_addr <= ex_mem_rd_addr;
            mem_wb_reg_write_enable <= ex_mem_reg_write_enable;
            mem_wb_pc_plus4 <= ex_mem_pc_plus4;
            mem_wb_instruction <= ex_mem_instruction;
            mem_wb_rs2_data <= ex_mem_rs2_data;
            mem_wb_mem_write_enable <= ex_mem_mem_write_enable;
            mem_wb_valid <= ex_mem_valid;
        end
    end

    // ==================================== WB Stage ====================================
    always_comb begin
        case (mem_wb_opcode)
            OPCODE_JAL, OPCODE_JALR: rd_data_wb = mem_wb_pc_plus4; // For JAL and JALR, write PC + 4 to rd
            default: rd_data_wb = mem_wb_mem_to_reg ? mem_wb_mem_rdata : mem_wb_alu_result;
        endcase
    end


endmodule
