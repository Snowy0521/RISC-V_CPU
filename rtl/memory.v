module memory(
    input clk,
    input mem_read,  // read enable
    input mem_write, // write enable
    input [31:0] addr, // address for read/write
    input [31:0] wdata, // data to write
    input [3:0] wstrb, // write strobe (which bytes to write)
    output[31:0] rdata // data to read
);
    reg [31:0] mem [0:2047]; // 8KB memory (2048 words of 32 bits each)

    // Read operation
    // The two least significant bits of addr indicates the byte's position within its word (byte offset)
    // The upper 11 bits [12:2] indicate which the word it belongs to (word address))
    assign rdata = (mem_read) ? mem[addr[12:2]] : 32'b0; // If read enabled, output the data at the address; else output 0


    // Write operation
    // Plain always here: the initial block below also drives mem, which always_ff forbids
    always @(posedge clk) begin
        if (mem_write) begin
            for (integer i = 0; i < 4; i = i + 1) begin
                if (wstrb[i]) begin
                    mem[addr[12:2]][i*8 +: 8] <= wdata[i*8 +: 8]; // byte i: bits [8i+7:8i]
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
        for (integer i = 0; i < 2048; i = i + 1) begin
            mem[i] = 32'h00000000;
        end

        // Load firmware into memory if specified via plusargs
        if ($value$plusargs("firmware=%s", firmware))
            $readmemh(firmware, mem);
    end

    // Handle unused address bits (word-aligned memory access)
    // We only use addr[12:2] for word addressing, bits [31:13,1:0] are unused
    wire _unused_ok = 1'b0 && &{1'b0,
                        addr[31:13],  // Upper address bits unused (8KB memory limit)
                        addr[1:0],    // Lower 2 bits unused (word-aligned access)
                        1'b0};
endmodule
