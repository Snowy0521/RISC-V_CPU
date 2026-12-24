// Word-addressed memory of 2^ADDR_BITS bytes. Only addr[ADDR_BITS-1:2] is used, so the
// memory repeats every 2^ADDR_BITS bytes: an address outside it silently aliases into it.
// Range checks belong in the testbench, which knows the memory map.
module memory #(
    parameter int ADDR_BITS = 13 // 2^13 = 8 KB
)(
    input clk,
    input mem_read,  // read enable
    input mem_write, // write enable
    input [31:0] addr, // address for read/write
    input [31:0] wdata, // data to write
    input [3:0] wstrb, // write strobe (which bytes to write)
    output[31:0] rdata // data to read
);
    localparam int DEPTH = 1 << (ADDR_BITS - 2); // number of 32-bit words

    reg [31:0] mem [0:DEPTH-1];

    // addr[1:0] is the byte within the word, addr[ADDR_BITS-1:2] the word
    wire [ADDR_BITS-3:0] word = addr[ADDR_BITS-1:2];

    // Read operation
    assign rdata = (mem_read) ? mem[word] : 32'b0; // If read enabled, output the word; else output 0


    // Write operation
    // Plain always here: the initial block below also drives mem, which always_ff forbids
    always @(posedge clk) begin
        if (mem_write) begin
            for (integer i = 0; i < 4; i = i + 1) begin
                if (wstrb[i]) begin
                    mem[word][i*8 +: 8] <= wdata[i*8 +: 8]; // byte i: bits [8i+7:8i]
                end
            end
        end
    end

    // Zero the memory, then load a program image if one is given with +firmware=<file>.
    // Both instances (instruction and data memory) load it: the data memory needs the
    // constants in .rodata/.data. Without the plusarg nothing is loaded (tb_cpu writes
    // its own program), so the directed tests do not need a compiled image.
    string firmware;
    initial begin
        // Initialize all memory to zero first
        for (integer i = 0; i < DEPTH; i = i + 1) begin
            mem[i] = 32'h00000000;
        end

        // Load firmware into memory if specified via plusargs
        if ($value$plusargs("firmware=%s", firmware))
            $readmemh(firmware, mem);
    end

    // Handle unused address bits (word-aligned memory access)
    // Only addr[ADDR_BITS-1:2] selects the word; the bits above and addr[1:0] are unused
    wire _unused_ok = 1'b0 && &{1'b0,
                        addr[31:ADDR_BITS], // Upper address bits unused (memory size limit)
                        addr[1:0],    // Lower 2 bits unused (word-aligned access)
                        1'b0};
endmodule
