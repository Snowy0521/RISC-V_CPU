`timescale 1ns/1ns

module tb_memory;
    reg clk;
    reg mem_read;
    reg mem_write;
    reg [31:0] addr;
    reg [31:0] wdata;
    reg [3:0]  wstrb;
    wire [31:0] rdata;
    integer errors = 0; // Failed checks; a non-zero count fails the run


    // Instantiate the memory module
    memory uut(
        .clk(clk),
        .mem_read(mem_read),
        .mem_write(mem_write),
        .addr(addr),
        .wstrb(wstrb),
        .wdata(wdata),
        .rdata(rdata)
    );

    // Clock generation
    always #5 clk = ~clk; // 10 ns clock period

    // Testbench stimulus
    initial begin
        $display("-------------------------------");
        $display("Starting memory test...");


        // Initialize signals
        clk = 0;
        mem_read = 0;
        mem_write = 0;
        addr = 0;
        wdata = 0;
        wstrb = 4'b1111;

        // Test Case 1: Write to memory
        $display("@(T=%0t)[TEST] Writing to memory...", $time);

        // Wait for the first rising edge of the clock to start the test
        @(posedge clk);

        // Set up the write operation
        mem_write = 1;
        addr = 32'h0000_0004; // Address to write to
        wdata = 32'hDEAD_BEEF; // Data to write
        $display("@(T=%0t)    -> Asserting we = 0b%b, addr = 0x%h, wdata = 0x%h", $time, mem_write, addr, wdata);

        // Wait for the next clock edge to complete the write operation
        @(posedge clk);
        $display("@(T=%0t)    -> Write operation completed", $time);

        // Disable write enable
        mem_write = 0;

        // Test Case 2: Read from memory to verify write
        $display("@(T=%0t)[TEST] Reading from memory ro verify write ...", $time);

        #1; // wait for signal propagation
        mem_read = 1; // Enable read
        addr = 32'h0000_0004; // Address to read from
        $display("@(T=%0t)    -> Reading from addr = 0x%h", $time, addr);

        #1; // wait for signal propagation
        $display("@(T=%0t)    -> Read data = 0x%h", $time, rdata);

        if (rdata !== 32'hDEAD_BEEF) begin
            $display("Test Failed: Expected 0xDEAD_BEEF, got 0x%h", rdata);
            errors = errors + 1;
        end else begin
            $display("Test Passed: Memory read matches expected value");
        end

        // Test Case 3: partial write, only the bytes whose wstrb bit is set change
        // Inputs change on negedge so they are stable when memory samples them on posedge
        // mem[0x4] = 0xDEAD_BEEF; write 0x1122_3344 with wstrb = 0101 -> bytes 0 and 2 -> 0xDE22_BE44
        $display("@(T=%0t)[TEST] Partial write with wstrb = 0101 ...", $time);
        @(negedge clk);
        mem_read = 0;
        mem_write = 1;
        addr = 32'h0000_0004;
        wdata = 32'h1122_3344;
        wstrb = 4'b0101;
        @(posedge clk);                // the write happens on this edge
        @(negedge clk);                // change inputs away from posedge: no race with the write
        mem_write = 0;
        wstrb = 4'b1111;
        #1;
        mem_read = 1;
        #1;
        if (rdata !== 32'hDE22_BE44) begin
            $display("Test Failed: Expected 0xDE22_BE44, got 0x%h", rdata);
            errors = errors + 1;
        end else begin
            $display("Test Passed: only the enabled bytes were written");
        end

        // Test Case 4: mem_write with wstrb = 0000 writes nothing
        $display("@(T=%0t)[TEST] Write with wstrb = 0000 ...", $time);
        @(negedge clk);
        mem_read = 0;
        mem_write = 1;
        wdata = 32'hFFFF_FFFF;
        wstrb = 4'b0000;
        @(posedge clk);                // the write happens on this edge
        @(negedge clk);                // change inputs away from posedge: no race with the write
        mem_write = 0;
        wstrb = 4'b1111;
        #1;
        mem_read = 1;
        #1;
        if (rdata !== 32'hDE22_BE44) begin
            $display("Test Failed: Expected 0xDE22_BE44 (unchanged), got 0x%h", rdata);
            errors = errors + 1;
        end else begin
            $display("Test Passed: wstrb = 0000 left the word unchanged");
        end

        // End of test
        $display("@(T=%0t) [TEST] Memory test completed", $time);
        $display("Final Memory State:");
        $display("Address 0x%h: Data = 0x%h", addr, rdata);
        $display("Memory test finished successfully");
        $display("Exiting testbench...");
        $display("-------------------------------");
        if (errors != 0) $fatal(1, "Memory tests failed: %0d check(s) failed", errors);
        $finish;

    end
endmodule