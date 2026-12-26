// Assertions on the pipeline control of cpu.v, bound to every instance of the core. The RTL is not
// changed. Icarus has no concurrent assertions, so only the Verilator runs include this file (make sva).
//
// The module sees the core only through its ports, so a formal tool can use it as it is.
module cpu_sva (
    input logic        clk,
    input logic        reset,
    input logic        dmem_write,   // write enable at the data memory itself, after all gating
    input logic [31:0] dmem_addr,
    input logic        wb_valid,     // the instruction in WB retires
    input logic        wb_store      // it is a store
);
    // Whatever writes data memory in MEM must be a store that retires from WB in the next cycle.
    // Broken by a wrong-path store that is flushed too late: it does not retire, so the trace looks right.
    a_store_retires: assert property (@(posedge clk) disable iff (reset)
        dmem_write |=> wb_valid && wb_store)
        else $error("memory write to 0x%h, but no store retires", $past(dmem_addr));
endmodule

bind cpu cpu_sva sva (
    .clk        (clk),
    .reset      (reset),
    .dmem_write (data_memory.mem_write),
    .dmem_addr  (data_memory.addr),
    .wb_valid   (mem_wb_valid),
    .wb_store   (mem_wb_mem_write_enable)
);
