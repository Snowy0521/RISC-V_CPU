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
    input logic [1:0] forward_b
);
    // What wants to change the normal flow in this cycle. When two do, one must win.
    covergroup cg_control @(posedge clk iff !reset);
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

    // Where the two operands of the instruction in EX come from. Only instructions whose result counts: a
    // bubble keeps old register numbers that can still match, and a taken branch in MEM flushes EX.
    covergroup cg_forward @(posedge clk iff !reset && id_ex_valid && !branch_condition_met);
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

    cg_control control_cov = new;
    cg_forward forward_cov = new;
endmodule

bind cpu cpu_cov cov (.*);
