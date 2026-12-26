// Assertions on the pipeline control of cpu.v, bound to every instance of the core. The RTL is not
// changed. Icarus has no concurrent assertions, so only the Verilator runs include this file (make sva).
//
// The module sees the core only through its ports, so a formal tool can use it as it is. A port has the
// name of the signal in cpu.v, and .* in the bind connects it: a new signal needs only a new port.
module cpu_sva (
    input logic        clk,
    input logic        reset,

    // Pipeline control
    input logic        stall,                   // load-use: the instruction in ID has to wait one cycle
    input logic        flush,                   // a jump or taken branch throws IF and ID away
    input logic        jump_taken_ex,           // there is a jump in EX
    input logic        branch_condition_met,    // the branch in MEM is taken

    // Pipeline registers. valid: a real instruction, not a bubble
    input logic [31:0] pc,
    input logic        if_id_valid,
    input logic [31:0] if_id_pc,
    input logic [31:0] if_id_pc_plus4,
    input logic [31:0] if_id_instruction,
    input logic        id_ex_valid,
    input logic  [4:0] id_ex_rs1_addr,          // x0 if the instruction does not read rs1 / rs2
    input logic  [4:0] id_ex_rs2_addr,
    input logic        ex_mem_valid,
    input logic        mem_wb_valid,            // the instruction in WB retires
    input logic        mem_wb_mem_write_enable, // it is a store
    input logic [31:0] mem_wb_instruction,

    // Operands in EX, after forwarding
    input logic [31:0] alu_a_fwd,               // rs1
    input logic [31:0] alu_b_fwd,               // rs2

    // Not signals of cpu.v itself, connected by hand below
    input logic        dmem_write,              // write enable at the data memory itself, after all gating
    input logic [31:0] dmem_addr
);
    // The instruction in WB, decoded here from the ISA manual and not taken from the decoder of the core.
    // wb_rs1 / wb_rs2 are x0 if the instruction does not read rs1 / rs2: those bits are then something else.
    logic [6:0] wb_opcode;
    logic [4:0] wb_rd, wb_rs1, wb_rs2;
    logic       wb_is_load;
    assign wb_opcode  = mem_wb_instruction[6:0];
    assign wb_is_load = mem_wb_valid && wb_opcode == 7'b0000011;
    assign wb_rd      = mem_wb_instruction[11:7]; // only used for loads
    assign wb_rs1     = wb_opcode inside {7'b0110011, 7'b0010011, 7'b0000011, 7'b0100011, 7'b1100011, 7'b1100111}
                        ? mem_wb_instruction[19:15] : 5'd0; // R-type, I-type, load, store, branch, JALR
    assign wb_rs2     = wb_opcode inside {7'b0110011, 7'b0100011, 7'b1100011}
                        ? mem_wb_instruction[24:20] : 5'd0; // R-type, store, branch

    // Whatever writes data memory in MEM must be a store that retires from WB in the next cycle.
    // Broken by a wrong-path store that is flushed too late: it does not retire, so the trace looks right.
    a_store_retires: assert property (@(posedge clk) disable iff (reset)
        dmem_write |=> mem_wb_valid && mem_wb_mem_write_enable)
        else $error("memory write to 0x%h, but no store retires", $past(dmem_addr));

    // The instruction in ID waits for the load in EX, so IF and ID must not move, or an instruction is
    // lost. EX gets a bubble, or the waiting instruction is in ID and EX and executes twice. A flush wins over the stall: then both are on the wrong path and must not be kept.
    a_stall_holds: assert property (@(posedge clk) disable iff (reset)
        stall && !flush |=> $stable(pc) && !id_ex_valid &&
        $stable({if_id_valid, if_id_pc, if_id_pc_plus4, if_id_instruction}))
        else $error("stall, but PC or IF/ID moved or EX got no bubble: pc 0x%h -> 0x%h, valid in EX = %b",
                    $past(pc), pc, id_ex_valid);

    // The other half of a_stall_holds: was there a stall when one was needed? An instruction that reads the
    // result of the load in front of it has to wait one cycle, so it cannot retire in the very next cycle.
    // Looks only at what retires: neither `stall` nor the values, which can be right by chance.
    a_load_use: assert property (@(posedge clk) disable iff (reset)
        wb_is_load && wb_rd != 5'd0 |=>
        !(mem_wb_valid && (wb_rs1 == $past(wb_rd) || wb_rs2 == $past(wb_rd))))
        else $error("0x%h reads x%0d right behind the load of it: no stall", mem_wb_instruction, $past(wb_rd));

    // A branch is decided in MEM, so the three instructions behind it (IF, ID, EX) are on the wrong path
    // and become bubbles. The branch itself is on the right path and retires.
    a_branch_flushes: assert property (@(posedge clk) disable iff (reset)
        branch_condition_met |=> !if_id_valid && !id_ex_valid && !ex_mem_valid && mem_wb_valid)
        else $error("taken branch, then valid in ID EX MEM WB = %b%b%b%b, not 0001",
                    if_id_valid, id_ex_valid, ex_mem_valid, mem_wb_valid);

    // A jump is decided in EX, so only the two instructions behind it (IF, ID) become bubbles; the jump goes
    // on to MEM. Not if a branch in MEM is taken: then the jump itself is on the wrong path. Nothing is said
    // about WB: the instruction in front of the jump may be a bubble or not.
    a_jump_flushes: assert property (@(posedge clk) disable iff (reset)
        jump_taken_ex && !branch_condition_met |=> !if_id_valid && !id_ex_valid && ex_mem_valid)
        else $error("jump, then valid in ID EX MEM = %b%b%b, not 001",
                    if_id_valid, id_ex_valid, ex_mem_valid);

    // x0 always reads 0, also right behind an instruction with rd = x0, whose result must not be forwarded.
    // Checked after forwarding: id_ex_rs1_data comes from the register file and is 0 even if forwarding is wrong.
    a_x0_rs1: assert property (@(posedge clk) disable iff (reset)
        id_ex_rs1_addr == 5'd0 |-> alu_a_fwd == 32'd0)
        else $error("rs1 is x0, but EX gets 0x%h", alu_a_fwd);

    a_x0_rs2: assert property (@(posedge clk) disable iff (reset)
        id_ex_rs2_addr == 5'd0 |-> alu_b_fwd == 32'd0)
        else $error("rs2 is x0, but EX gets 0x%h", alu_b_fwd);
endmodule

bind cpu cpu_sva sva (
    .*,
    .dmem_write (data_memory.mem_write),
    .dmem_addr  (data_memory.addr)
);
